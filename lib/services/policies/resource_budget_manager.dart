import 'dart:async';

import '../../models/resource_budget.dart';
import '../repositories/budget_repository.dart';
import 'budget_reservation_service.dart';

class BudgetCheck {
  const BudgetCheck({
    required this.allowed,
    this.granted = 0,
    this.stopReason,
    this.warning,
  });

  final bool allowed;

  /// 本次实际获批的数量（truncate 模式下可能小于请求量）
  final int granted;
  final String? stopReason;
  final String? warning;
}

/// 文章额度的即时可用量，供采集前检查并在达到上限时不再发起新请求。
class ArticleAvailability {
  const ArticleAvailability({
    required this.remaining,
    required this.limitLabel,
  });

  final int remaining;
  final String limitLabel;

  bool get available => remaining > 0;
}

/// 资源预算执行器：
/// - 任务开始时生成 [BudgetSnapshot]，用户后续修改预算不篡改历史任务；
/// - 每个预算在同一 isolate 内共用串行锁，配合 SQLite 事务防止并发超额；
/// - 每次消耗立即落库，任务中途失败已消耗预算不丢失；
/// - warn 只做接近上限提示，不能绕过硬性预算与安全限制。
class ResourceBudgetManager {
  ResourceBudgetManager(
    this._repo,
    ResourceBudget budget, {
    DateTime? now,
    BudgetReservationService? reservations,
  })  : snapshot = budget.snapshot(),
        _now = now ?? DateTime.now(),
        _reservations = reservations ?? BudgetReservationService(_repo.database);

  final BudgetRepository _repo;
  final BudgetSnapshot snapshot;
  final DateTime _now;
  final BudgetReservationService _reservations;

  /// 单来源请求间隔（秒），由任务启动时的预算快照决定
  Duration get interval =>
      Duration(seconds: snapshot.sourceRequestIntervalSeconds);

  /// 当前任务尚可下载的字节数（用于在发起请求前约束单次响应体上限）
  int get remainingDownloadBytes {
    final remain = snapshot.maxDownloadBytesPerJob - _jobBytes;
    return remain > 0 ? remain : 0;
  }

  static final Map<String, Future<void>> _budgetLocks = {};

  int _jobArticles = 0;
  int _jobRequests = 0;
  int _jobBytes = 0;
  int _jobInputTokens = 0;
  int _jobOutputTokens = 0;
  int _jobAiCalls = 0;
  double _jobCost = 0;
  final Map<String, int> _sourceRequests = {};
  String? _stopReason;
  final List<String> _warnings = [];

  BudgetUsage usage() => BudgetUsage(
    articles: _jobArticles,
    requests: _jobRequests,
    bytes: _jobBytes,
    inputTokens: _jobInputTokens,
    outputTokens: _jobOutputTokens,
    aiCalls: _jobAiCalls,
    cost: _jobCost,
    stopReason: _stopReason,
    warnings: List.unmodifiable(_warnings),
  );

  void recordStop(String reason) => _stopReason ??= reason;

  /// 查询当前任务剩余文章额度（单任务、每日、单来源每日、单入口每日）。
  Future<ArticleAvailability> articleAvailability({
    String? sourceId,
    String? endpointId,
  }) async {
    final row = await _repo.getDailyUsage(snapshot.budgetId, _now);
    final dailyUsed = row['articles_collected'] as int? ?? 0;
    final sourceKey = sourceId ?? '';
    final endpointKey = endpointId ?? '';
    final sourceUsed = sourceId == null
        ? 0
        : (await _repo.getDailyUsage(
                    snapshot.budgetId,
                    _now,
                    sourceId: sourceKey,
                  ))['articles_collected']
                  as int? ??
              0;
    final endpointUsed = endpointId == null
        ? 0
        : (await _repo.getDailyUsage(
                    snapshot.budgetId,
                    _now,
                    sourceId: sourceKey,
                    endpointId: endpointKey,
                  ))['articles_collected']
                  as int? ??
              0;

    final limits = <(String, int)>[
      (
        '单次任务文章上限 ${snapshot.maxArticlesPerJob}',
        snapshot.maxArticlesPerJob - _jobArticles,
      ),
      (
        '每日文章上限 ${snapshot.maxArticlesPerDay}',
        snapshot.maxArticlesPerDay - dailyUsed,
      ),
      if (sourceId != null)
        (
          '单来源每日文章上限 ${snapshot.perSourceDailyMaxArticles}',
          snapshot.perSourceDailyMaxArticles - sourceUsed,
        ),
      if (endpointId != null)
        (
          '单入口每日文章上限 ${snapshot.perEndpointDailyMaxArticles}',
          snapshot.perEndpointDailyMaxArticles - endpointUsed,
        ),
    ];
    limits.sort((a, b) => a.$2.compareTo(b.$2));
    final tightest = limits.first;
    return ArticleAvailability(
      remaining: tightest.$2 < 0 ? 0 : tightest.$2,
      limitLabel: tightest.$1,
    );
  }

  /// 申请一次请求额度（含单来源请求次数上限）
  Future<BudgetCheck> reserveRequest({String? sourceId, int count = 1}) =>
      _locked(() async {
        if (count <= 0) return const BudgetCheck(allowed: true);
        final sourceKey = sourceId ?? '';
        final sourceUsed = _sourceRequests[sourceKey] ?? 0;
        final jobRemaining = snapshot.maxRequestsPerJob - _jobRequests;
        final sourceRemaining = snapshot.maxRequestsPerSource - sourceUsed;
        final limit = jobRemaining < sourceRemaining
            ? ('单次任务请求上限 ${snapshot.maxRequestsPerJob}', jobRemaining)
            : ('单来源请求上限 ${snapshot.maxRequestsPerSource}', sourceRemaining);
        if (limit.$2 <= 0) {
          return _reject('${limit.$1} 已达上限');
        }
        final granted = count <= limit.$2
            ? count
            : (snapshot.overLimitPolicy == BudgetOverflowPolicy.truncate
                  ? limit.$2
                  : 0);
        if (granted <= 0) return _reject('${limit.$1} 已达上限');
        await _reservations.reserve(
          budgetId: snapshot.budgetId,
          now: _now,
          scope: 'requests',
          amount: granted.toDouble(),
          consumeImmediately: true,
          metadata: {'requests': granted},
        );
        _jobRequests += granted;
        _sourceRequests[sourceKey] = sourceUsed + granted;
        return _grant(
          granted,
          _nearLimitWarning(
            used: _jobRequests,
            limit: snapshot.maxRequestsPerJob,
            label: '单次任务请求',
          ),
        );
      });

  /// 申请文章采集额度：同时校验单任务、每日全局、单来源每日与单入口每日上限。
  Future<BudgetCheck> reserveArticles({
    String? sourceId,
    String? endpointId,
    int count = 1,
  }) => _locked(() async {
    if (count <= 0) return const BudgetCheck(allowed: true);
    final availability = await articleAvailability(
      sourceId: sourceId,
      endpointId: endpointId,
    );
    if (!availability.available) {
      return _reject('${availability.limitLabel} 已达上限');
    }
    final granted = count <= availability.remaining
        ? count
        : (snapshot.overLimitPolicy == BudgetOverflowPolicy.truncate
              ? availability.remaining
              : 0);
    if (granted <= 0) return _reject('${availability.limitLabel} 已达上限');

    // 事务内再次核对「已消费 + 有效预留」并原子记账，作为并发与重启后的
    // 最终一致性边界；静态 Map 锁仅是本 isolate 内的快路径。
    final day = BudgetReservationService.dayKey(_now);
    final reservation = await _reservations.reserve(
      budgetId: snapshot.budgetId,
      now: _now,
      scope: 'articles',
      amount: granted.toDouble(),
      hardLimit: snapshot.maxArticlesPerDay.toDouble(),
      consumeImmediately: true,
      metadata: {
        'articles': granted,
        'sourceId': sourceId ?? '',
        'endpointId': endpointId ?? '',
      },
      withinLimit: (txn) async {
        if (sourceId != null) {
          final rows = await txn.rawQuery(
            '''
            SELECT COALESCE(SUM(articles_collected),0) AS c FROM budget_daily_usage
            WHERE budget_id = ? AND usage_date = ? AND source_id = ?''',
            [snapshot.budgetId, day, sourceId],
          );
          final used = (rows.first['c'] as num?)?.toInt() ?? 0;
          if (used + granted > snapshot.perSourceDailyMaxArticles) return false;
        }
        if (endpointId != null) {
          final rows = await txn.rawQuery(
            '''
            SELECT COALESCE(SUM(articles_collected),0) AS c FROM budget_daily_usage
            WHERE budget_id = ? AND usage_date = ? AND source_id = ? AND endpoint_id = ?''',
            [snapshot.budgetId, day, sourceId ?? '', endpointId],
          );
          final used = (rows.first['c'] as num?)?.toInt() ?? 0;
          if (used + granted > snapshot.perEndpointDailyMaxArticles) return false;
        }
        return true;
      },
    );
    if (reservation == null) {
      final fresh = await articleAvailability(
        sourceId: sourceId,
        endpointId: endpointId,
      );
      return _reject('${fresh.limitLabel} 已达上限');
    }

    _jobArticles += granted;
    final globalRow = await _repo.getDailyUsage(snapshot.budgetId, _now);
    final used = globalRow['articles_collected'] as int? ?? granted;
    return _grant(
      granted,
      _nearLimitWarning(
        used: used,
        limit: snapshot.maxArticlesPerDay,
        label: '每日文章',
      ),
    );
  });

  /// 申请本次任务的下载字节额度（硬性上限，warn 不可绕过）
  Future<BudgetCheck> reserveBytes(int bytes) => _locked(() async {
    if (bytes <= 0) return const BudgetCheck(allowed: true);
    if (_jobBytes + bytes > snapshot.maxDownloadBytesPerJob) {
      return _reject('单次任务下载上限 ${snapshot.maxDownloadBytesPerJob} 字节已达上限');
    }
    _jobBytes += bytes;
    return _grant(
      bytes,
      _nearLimitWarning(
        used: _jobBytes,
        limit: snapshot.maxDownloadBytesPerJob,
        label: '单次任务下载量',
      ),
    );
  });

  /// 申请 AI 编译额度：输入/输出 Token、每日 Token、每日调用次数与费用分别校验。
  Future<BudgetCheck> reserveAi({
    int inputTokens = 0,
    int outputTokens = 0,
    double cost = 0,
  }) => _locked(() async {
    final row = await _repo.getDailyUsage(snapshot.budgetId, _now);
    final dailyTokens =
        (row['ai_input_tokens'] as int? ?? 0) +
        (row['ai_output_tokens'] as int? ?? 0);
    final dailyCalls = row['ai_calls'] as int? ?? 0;
    final dailyCost = (row['cost'] as num? ?? 0).toDouble();

    if (_jobInputTokens + inputTokens > snapshot.maxInputTokens) {
      return _reject('单次输入 Token 上限 ${snapshot.maxInputTokens} 已达上限');
    }
    if (_jobOutputTokens + outputTokens > snapshot.maxOutputTokens) {
      return _reject('单次输出 Token 上限 ${snapshot.maxOutputTokens} 已达上限');
    }
    if (dailyTokens + inputTokens + outputTokens > snapshot.maxDailyTokens) {
      return _reject('每日 Token 上限 ${snapshot.maxDailyTokens} 已达上限');
    }
    if (dailyCalls + 1 > snapshot.maxDailyAiCalls) {
      return _reject('每日 AI 调用上限 ${snapshot.maxDailyAiCalls} 已达上限');
    }
    if (snapshot.dailyCostBudget != null &&
        dailyCost + cost > snapshot.dailyCostBudget!) {
      return _reject('每日费用预算 ${snapshot.dailyCostBudget} 已达上限');
    }
    final day = BudgetReservationService.dayKey(_now);
    final reservation = await _reservations.reserve(
      budgetId: snapshot.budgetId,
      now: _now,
      scope: 'ai_tokens',
      amount: (inputTokens + outputTokens).toDouble(),
      hardLimit: snapshot.maxDailyTokens.toDouble(),
      consumeImmediately: true,
      metadata: {
        'inputTokens': inputTokens,
        'outputTokens': outputTokens,
        'aiCalls': 1,
        'cost': cost,
      },
      withinLimit: (txn) async {
        final rows = await txn.rawQuery(
          '''
          SELECT ai_calls, cost FROM budget_daily_usage
          WHERE budget_id = ? AND usage_date = ? AND source_id = '' AND endpoint_id = '' ''',
          [snapshot.budgetId, day],
        );
        final dailyCalls =
            rows.isEmpty ? 0 : (rows.first['ai_calls'] as num?)?.toInt() ?? 0;
        final dailyCost =
            rows.isEmpty ? 0.0 : (rows.first['cost'] as num?)?.toDouble() ?? 0;
        if (dailyCalls + 1 > snapshot.maxDailyAiCalls) return false;
        if (snapshot.dailyCostBudget != null &&
            dailyCost + cost > snapshot.dailyCostBudget!) {
          return false;
        }
        return true;
      },
    );
    if (reservation == null) {
      final fresh = await _repo.getDailyUsage(snapshot.budgetId, _now);
      final calls = fresh['ai_calls'] as int? ?? 0;
      final freshCost = (fresh['cost'] as num? ?? 0).toDouble();
      final tokens = (fresh['ai_input_tokens'] as int? ?? 0) +
          (fresh['ai_output_tokens'] as int? ?? 0);
      return _reject(
        calls + 1 > snapshot.maxDailyAiCalls
            ? '每日 AI 调用上限 ${snapshot.maxDailyAiCalls} 已达上限'
            : snapshot.dailyCostBudget != null &&
                  freshCost + cost > snapshot.dailyCostBudget!
                ? '每日费用预算 ${snapshot.dailyCostBudget} 已达上限'
                : '每日 Token 上限 ${snapshot.maxDailyTokens} 已达上限'
                    '（已用 ${tokens + inputTokens + outputTokens}）',
      );
    }
    _jobInputTokens += inputTokens;
    _jobOutputTokens += outputTokens;
    _jobAiCalls += 1;
    _jobCost += cost;
    return _grant(
      1,
      _nearLimitWarning(
        used: dailyTokens + inputTokens + outputTokens,
        limit: snapshot.maxDailyTokens,
        label: '每日 Token',
      ),
    );
  });

  BudgetCheck _grant(int granted, String? warning) {
    if (warning != null && !_warnings.contains(warning)) {
      _warnings.add(warning);
    }
    return BudgetCheck(allowed: true, granted: granted, warning: warning);
  }

  BudgetCheck _reject(String reason) {
    _stopReason ??= reason;
    return BudgetCheck(allowed: false, stopReason: reason);
  }

  String? _nearLimitWarning({
    required int used,
    required int limit,
    required String label,
  }) {
    if (snapshot.overLimitPolicy != BudgetOverflowPolicy.warn || limit <= 0) {
      return null;
    }
    return used * 5 >= limit * 4 ? '$label 已使用 $used/$limit' : null;
  }

  Future<T> _locked<T>(Future<T> Function() action) {
    final key = snapshot.budgetId;
    final previous = _budgetLocks[key] ?? Future<void>.value();
    final completer = Completer<void>();
    _budgetLocks[key] = completer.future;
    return previous.catchError((_) {}).then((_) async {
      try {
        return await action();
      } finally {
        completer.complete();
        if (identical(_budgetLocks[key], completer.future)) {
          _budgetLocks.remove(key);
        }
      }
    });
  }
}

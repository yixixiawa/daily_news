import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../../core/ids.dart';
import '../../models/resource_budget.dart';

enum ReservationStatus {
  reserved('reserved'),
  consumed('consumed'),
  released('released'),
  expired('expired');

  const ReservationStatus(this.value);
  final String value;
}

/// 一条原子预算预留记录；状态流转为 reserved → consumed / released / expired。
class BudgetReservation {
  BudgetReservation({
    required this.reservationId,
    required this.budgetId,
    required this.usageDate,
    required this.scope,
    required this.amount,
    required this.status,
    this.batchId,
    this.workerKey,
    this.metadata = const {},
    required this.createdAt,
    this.resolvedAt,
  });

  final String reservationId;
  final String budgetId;
  final String usageDate;
  final String scope;
  final double amount;
  final ReservationStatus status;
  final String? batchId;
  final String? workerKey;
  final Map<String, Object?> metadata;
  final DateTime createdAt;
  final DateTime? resolvedAt;

  factory BudgetReservation.fromMap(Map<String, Object?> m) => BudgetReservation(
    reservationId: m['reservation_id'] as String,
    budgetId: m['budget_id'] as String,
    usageDate: m['usage_date'] as String,
    scope: m['scope'] as String,
    amount: (m['amount'] as num).toDouble(),
    status: ReservationStatus.values.firstWhere(
      (s) => s.value == m['status'],
      orElse: () => ReservationStatus.reserved,
    ),
    batchId: m['batch_id'] as String?,
    workerKey: m['worker_key'] as String?,
    metadata: m['metadata_json'] is String
        ? (jsonDecode(m['metadata_json'] as String) as Map).cast<String, Object?>()
        : const {},
    createdAt: DateTime.parse(m['created_at'] as String).toUtc(),
    resolvedAt: m['resolved_at'] == null
        ? null
        : DateTime.parse(m['resolved_at'] as String).toUtc(),
  );
}

/// 数据库事务级预算预留服务（§2.5 / §11.9）。
///
/// 静态 Map 锁只是单 isolate 内的快路径；本服务以 SQLite 事务作为
/// 持久化额度的最终一致性边界，保证并发任务与多次重启均不会超硬上限。
/// 并发申请时在同一事务中读取「已消费 + 有效预留」并写入新预留，
/// 成功提交后转为消费，失败按规则释放，崩溃后过期预留由恢复服务清理。
class BudgetReservationService {
  BudgetReservationService(this._db);

  final Database _db;

  static String dayKey(DateTime date) {
    final d = date.toUtc();
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  /// 原子预留：返回 null 表示超过 [hardLimit]（或 [batchHardLimit]）。
  Future<BudgetReservation?> reserve({
    required String budgetId,
    required DateTime now,
    required String scope,
    required double amount,
    double? hardLimit,
    double? batchHardLimit,
    String? batchId,
    String? workerKey,
    Map<String, Object?> metadata = const {},
    bool consumeImmediately = false,
    Future<bool> Function(DatabaseExecutor txn)? withinLimit,
  }) async {
    if (amount <= 0) return null;
    final key = dayKey(now);
    return _db.transaction((txn) async {
      final consumed = await _consumedFor(txn, budgetId, key, scope);
      final active = await _activeReservedFor(
        txn,
        budgetId,
        key,
        scope: scope,
        batchId: batchId,
      );
      if (hardLimit != null && consumed + active + amount > hardLimit) {
        return null;
      }
      if (batchHardLimit != null) {
        final batchConsumed = batchId == null
            ? 0.0
            : await _batchConsumedFor(txn, budgetId, key, scope, batchId);
        if (active + batchConsumed + amount > batchHardLimit) return null;
      }
      if (withinLimit != null && !await withinLimit(txn)) return null;
      final nowIso = now.toUtc().toIso8601String();
      final status = consumeImmediately
          ? ReservationStatus.consumed
          : ReservationStatus.reserved;
      final reservation = BudgetReservation(
        reservationId: newLocalId('res'),
        budgetId: budgetId,
        usageDate: key,
        scope: scope,
        amount: amount,
        status: status,
        batchId: batchId,
        workerKey: workerKey,
        metadata: metadata,
        createdAt: now.toUtc(),
        resolvedAt: consumeImmediately ? now.toUtc() : null,
      );
      await txn.insert('budget_reservations', {
        'reservation_id': reservation.reservationId,
        'budget_id': budgetId,
        'usage_date': key,
        'scope': scope,
        'amount': amount,
        'status': status.value,
        'batch_id': batchId,
        'worker_key': workerKey,
        'metadata_json': jsonEncode(metadata),
        'created_at': nowIso,
        'resolved_at': consumeImmediately ? nowIso : null,
      });
      if (consumeImmediately) {
        await _applyUsage(txn, budgetId: budgetId, date: now, metadata: metadata);
      }
      return reservation;
    });
  }

  /// 将预留转为实际消费（含已发送给外部服务的失败调用）。
  Future<bool> commit(String reservationId, {DateTime? now}) async {
    return _db.transaction((txn) async {
      final rows = await txn.query(
        'budget_reservations',
        where: 'reservation_id = ? AND status = ?',
        whereArgs: [reservationId, ReservationStatus.reserved.value],
        limit: 1,
      );
      if (rows.isEmpty) return false;
      final row = rows.first;
      final meta = row['metadata_json'] is String
          ? (jsonDecode(row['metadata_json'] as String)
              as Map<String, dynamic>)
          : <String, dynamic>{};
      await txn.update(
        'budget_reservations',
        {
          'status': ReservationStatus.consumed.value,
          'resolved_at': (now ?? DateTime.now().toUtc()).toIso8601String(),
        },
        where: 'reservation_id = ?',
        whereArgs: [reservationId],
      );
      await _applyUsage(
        txn,
        budgetId: row['budget_id'] as String,
        date: DateTime.parse('${row['usage_date']}T00:00:00Z'),
        metadata: meta,
      );
      return true;
    });
  }

  /// 释放尚未实际消费的预留。
  Future<bool> release(String reservationId, {DateTime? now}) async {
    return _db.transaction((txn) async {
      final changed = await txn.update(
        'budget_reservations',
        {
          'status': ReservationStatus.released.value,
          'resolved_at': (now ?? DateTime.now().toUtc()).toIso8601String(),
        },
        where: 'reservation_id = ? AND status = ?',
        whereArgs: [reservationId, ReservationStatus.reserved.value],
      );
      return changed > 0;
    });
  }

  /// 清理崩溃后遗留的过期预留；返回清理条数。
  Future<int> expireStale({
    Duration ttl = const Duration(minutes: 15),
    DateTime? now,
  }) async {
    final cutoff = (now ?? DateTime.now().toUtc()).subtract(ttl).toIso8601String();
    return _db.update(
      'budget_reservations',
      {
        'status': ReservationStatus.expired.value,
        'resolved_at': (now ?? DateTime.now().toUtc()).toIso8601String(),
      },
      where: "status = 'reserved' AND created_at < ?",
      whereArgs: [cutoff],
    );
  }

  Future<double> reservedAmount(
    String budgetId,
    DateTime now, {
    String? scope,
    String? batchId,
  }) => _activeReservedFor(
    _db,
    budgetId,
    dayKey(now),
    scope: scope,
    batchId: batchId,
  );

  Future<double> _activeReservedFor(
    DatabaseExecutor txn,
    String budgetId,
    String usageDate, {
    String? scope,
    String? batchId,
  }) async {
    final clauses = [
      'budget_id = ?',
      'usage_date = ?',
      "status = 'reserved'",
    ];
    final args = <Object?>[budgetId, usageDate];
    if (scope != null) {
      clauses.add('scope = ?');
      args.add(scope);
    }
    if (batchId != null) {
      clauses.add('batch_id = ?');
      args.add(batchId);
    }
    final rows = await txn.rawQuery(
      'SELECT COALESCE(SUM(amount), 0) AS total FROM budget_reservations '
      'WHERE ${clauses.join(' AND ')}',
      args,
    );
    return (rows.first['total'] as num?)?.toDouble() ?? 0;
  }

  Future<double> _batchConsumedFor(
    DatabaseExecutor txn,
    String budgetId,
    String usageDate,
    String scope,
    String batchId,
  ) async {
    final rows = await txn.rawQuery(
      '''
      SELECT COALESCE(SUM(amount), 0) AS total FROM budget_reservations
      WHERE budget_id = ? AND usage_date = ? AND scope = ?
        AND batch_id = ? AND status = 'consumed' ''',
      [budgetId, usageDate, scope, batchId],
    );
    return (rows.first['total'] as num?)?.toDouble() ?? 0;
  }

  Future<double> _consumedFor(
    DatabaseExecutor txn,
    String budgetId,
    String usageDate,
    String scope,
  ) async {
    final column = switch (scope) {
      'requests' => 'requests_made',
      'articles' => 'articles_collected',
      'ai_calls' => 'ai_calls',
      'ai_tokens' => 'ai_input_tokens + ai_output_tokens',
      'cost' => 'cost',
      _ => 'requests_made',
    };
    // 只统计全局汇总行；按来源/入口细分的明细行用于单来源限额，不重复计入总额。
    final rows = await txn.rawQuery(
      'SELECT COALESCE(SUM($column), 0) AS total FROM budget_daily_usage '
      "WHERE budget_id = ? AND usage_date = ? AND source_id = '' AND endpoint_id = ''",
      [budgetId, usageDate],
    );
    return (rows.first['total'] as num?)?.toDouble() ?? 0;
  }

  Future<void> _applyUsage(
    DatabaseExecutor txn, {
    required String budgetId,
    required DateTime date,
    required Map<String, dynamic> metadata,
  }) async {
    final articles = (metadata['articles'] as num?)?.toInt() ?? 0;
    final requests = (metadata['requests'] as num?)?.toInt() ?? 0;
    final inputTokens = (metadata['inputTokens'] as num?)?.toInt() ?? 0;
    final outputTokens = (metadata['outputTokens'] as num?)?.toInt() ?? 0;
    final aiCalls = (metadata['aiCalls'] as num?)?.toInt() ?? 0;
    final cost = (metadata['cost'] as num?)?.toDouble() ?? 0;
    final sourceId = (metadata['sourceId'] as String?) ?? '';
    final endpointId = (metadata['endpointId'] as String?) ?? '';
    final key = dayKey(date);

    // 始终维护全局汇总行（source_id='' 且 endpoint_id=''），
    // 并按来源/入口追加明细行，与既有 BudgetRepository.addDailyUsage 语义一致。
    await _addRow(
      txn,
      budgetId: budgetId,
      key: key,
      sourceId: '',
      endpointId: '',
      articles: articles,
      requests: requests,
      inputTokens: inputTokens,
      outputTokens: outputTokens,
      aiCalls: aiCalls,
      cost: cost,
    );
    if (sourceId.isNotEmpty || endpointId.isNotEmpty) {
      await _addRow(
        txn,
        budgetId: budgetId,
        key: key,
        sourceId: sourceId,
        endpointId: endpointId,
        articles: articles,
        requests: requests,
        inputTokens: inputTokens,
        outputTokens: outputTokens,
        aiCalls: aiCalls,
        cost: cost,
      );
    }
  }

  Future<void> _addRow(
    DatabaseExecutor txn, {
    required String budgetId,
    required String key,
    required String sourceId,
    required String endpointId,
    required int articles,
    required int requests,
    required int inputTokens,
    required int outputTokens,
    required int aiCalls,
    required double cost,
  }) async {
    final rows = await txn.query(
      'budget_daily_usage',
      where: 'budget_id = ? AND usage_date = ? AND source_id = ? AND endpoint_id = ?',
      whereArgs: [budgetId, key, sourceId, endpointId],
      limit: 1,
    );
    if (rows.isEmpty) {
      await txn.insert('budget_daily_usage', {
        'budget_id': budgetId,
        'usage_date': key,
        'source_id': sourceId,
        'endpoint_id': endpointId,
        'articles_collected': articles,
        'requests_made': requests,
        'ai_input_tokens': inputTokens,
        'ai_output_tokens': outputTokens,
        'ai_calls': aiCalls,
        'cost': cost,
      });
    } else {
      final row = rows.first;
      await txn.update(
        'budget_daily_usage',
        {
          'articles_collected': ((row['articles_collected'] as num?)?.toInt() ?? 0) + articles,
          'requests_made': ((row['requests_made'] as num?)?.toInt() ?? 0) + requests,
          'ai_input_tokens': ((row['ai_input_tokens'] as num?)?.toInt() ?? 0) + inputTokens,
          'ai_output_tokens': ((row['ai_output_tokens'] as num?)?.toInt() ?? 0) + outputTokens,
          'ai_calls': ((row['ai_calls'] as num?)?.toInt() ?? 0) + aiCalls,
          'cost': ((row['cost'] as num?)?.toDouble() ?? 0) + cost,
        },
        where: 'budget_id = ? AND usage_date = ? AND source_id = ? AND endpoint_id = ?',
        whereArgs: [budgetId, key, sourceId, endpointId],
      );
    }
  }
}

/// 批次级共享预算句柄（§5.6）：Worker 只拿到软配额，总硬上限由批次统一控制。
class SharedBudgetHandle {
  SharedBudgetHandle({
    required this.service,
    required this.budgetId,
    required this.batchId,
    required this.snapshot,
    this.now,
    double? batchHardLimit,
  }) : batchHardLimit = batchHardLimit ?? snapshot.maxDailyTokens.toDouble();

  final BudgetReservationService service;
  final String budgetId;
  final String batchId;
  final BudgetSnapshot snapshot;
  final DateTime? now;
  final double batchHardLimit;

  final Map<String, double> _workerSpent = {};
  final List<BudgetReservation> _active = [];

  double spentBy(String workerKey) => _workerSpent[workerKey] ?? 0;

  /// 申请一个 Worker 的软配额；超出 Worker 软配额或批次硬上限均拒绝。
  Future<BudgetReservation?> reserveWorkerRequest(
    String workerKey, {
    double amount = 1,
    double? workerSoftQuota,
    Map<String, Object?> metadata = const {},
  }) async {
    final quota = workerSoftQuota ?? 5;
    if (spentBy(workerKey) + amount > quota) return null;
    final reservation = await service.reserve(
      budgetId: budgetId,
      now: now ?? DateTime.now().toUtc(),
      scope: 'ai_calls',
      amount: amount,
      batchHardLimit: batchHardLimit,
      batchId: batchId,
      workerKey: workerKey,
      metadata: metadata,
    );
    if (reservation != null) _active.add(reservation);
    return reservation;
  }

  Future<void> commit(BudgetReservation reservation) async {
    if (await service.commit(reservation.reservationId, now: now)) {
      _active.removeWhere((r) => r.reservationId == reservation.reservationId);
      final key = reservation.workerKey ?? '';
      _workerSpent[key] = ( _workerSpent[key] ?? 0) + reservation.amount;
    }
  }

  Future<void> release(BudgetReservation reservation) async {
    if (await service.release(reservation.reservationId, now: now)) {
      _active.removeWhere((r) => r.reservationId == reservation.reservationId);
    }
  }

  Future<void> releaseAll() async {
    for (final r in List<BudgetReservation>.from(_active)) {
      await release(r);
    }
  }
}

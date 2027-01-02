import 'dart:async';
import 'dart:math';

import '../../core/log.dart';
import '../../core/task/task_cancellation.dart';
import '../../models/raw_article.dart';
import '../../models/resource_budget.dart';
import '../../models/source_endpoint.dart';
import '../discovery/source_detector.dart';
import '../policies/collection_policy_engine.dart';
import '../policies/content_filter.dart';
import '../policies/resource_budget_manager.dart';
import '../repositories/article_repository.dart';
import '../repositories/source_repository.dart';
import 'collector_interface.dart';
import 'rss_collector.dart';
import 'sitemap_collector.dart';
import 'webpage_collector.dart';

/// 统一采集任务状态（对应整改方案第六节）
enum CollectionJobStatus {
  pending,
  running,
  completed,
  partialSuccess,
  failed,
  cancelled,
  budgetExceeded;

  String get value => switch (this) {
    CollectionJobStatus.partialSuccess => 'partial_success',
    CollectionJobStatus.budgetExceeded => 'budget_exceeded',
    _ => name,
  };

  static CollectionJobStatus from(String value) => switch (value) {
    'pending' => CollectionJobStatus.pending,
    'running' => CollectionJobStatus.running,
    'completed' => CollectionJobStatus.completed,
    'partial_success' => CollectionJobStatus.partialSuccess,
    'failed' => CollectionJobStatus.failed,
    'cancelled' => CollectionJobStatus.cancelled,
    'budget_exceeded' => CollectionJobStatus.budgetExceeded,
    _ => CollectionJobStatus.failed,
  };
}

/// 一次入口采集的真实结果统计
class CollectionRunResult {
  const CollectionRunResult({
    required this.status,
    required this.sourceId,
    required this.endpointId,
    required this.startedAt,
    required this.finishedAt,
    this.discovered = 0,
    this.inserted = 0,
    this.updated = 0,
    this.linked = 0,
    this.failedArticles = 0,
    this.filtered = 0,
    this.requestsMade = 0,
    this.bytesDownloaded = 0,
    this.error,
    this.budgetStopReason,
    this.budgetSnapshot,
    this.budgetUsage,
  });

  final CollectionJobStatus status;
  final String sourceId;
  final String endpointId;
  final DateTime startedAt;
  final DateTime finishedAt;
  final int discovered;
  final int inserted;
  final int updated;
  final int linked;
  final int failedArticles;

  /// 被采集规则筛除的文章数
  final int filtered;
  final int requestsMade;
  final int bytesDownloaded;
  final String? error;
  final String? budgetStopReason;
  final BudgetSnapshot? budgetSnapshot;
  final BudgetUsage? budgetUsage;

  bool get isSuccess => status == CollectionJobStatus.completed;
}

/// 采集调度服务：按入口类型选择 Collector，执行规则筛选与资源预算，
/// 汇总结果后一次性写入原始文章库并更新入口健康状态。
/// 未注入 [policyEngine] / [budgetManager] 时沿用 P1 的固定默认上限。
class CollectionService {
  CollectionService({
    required this.sources,
    required this.articles,
    ContentFetcher? fetcher,
    this.maxItemsPerEndpoint = 20,
    this.maxBodyBytes = SafeContentFetcher.defaultMaxBytes,
    this.timeout = SafeContentFetcher.defaultTimeout,
    this.policyEngine,
    this.budgetManager,
    this.subscriptionId,
  }) : _fetcher = fetcher ?? SafeContentFetcher();

  final SourceRepository sources;
  final ArticleRepository articles;
  final ContentFetcher _fetcher;

  /// P1 默认业务层上限；P2 预算存在时与预算快照取较小值。
  final int maxItemsPerEndpoint;
  final int maxBodyBytes;
  final Duration timeout;
  final CollectionPolicyEngine? policyEngine;
  final ResourceBudgetManager? budgetManager;
  final String? subscriptionId;

  final RssCollector _rss = const RssCollector();
  final WebpageCollector _webpage = const WebpageCollector();
  final SitemapCollector _sitemap = const SitemapCollector();

  Future<CollectionRunResult> collectEndpoint(
    SourceEndpoint endpoint, {
    String? sourceId,
    String? subscriptionId,
    int? maxItems,
  }) async {
    final startedAt = DateTime.now().toUtc();
    final resolvedSourceId = sourceId ?? endpoint.sourceId;
    final resolvedSubscriptionId = subscriptionId ?? this.subscriptionId;
    final checkedAt = DateTime.now().toUtc();
    final budget = budgetManager;
    final defaultCap = budget == null
        ? (maxItems ?? maxItemsPerEndpoint)
        : (maxItems == null
              ? min(maxItemsPerEndpoint, budget.snapshot.perEndpointMaxArticles)
              : min(maxItems, budget.snapshot.perEndpointMaxArticles));
    var effectiveMax = defaultCap.clamp(1, 100);
    final effectiveMaxBytes = budget == null
        ? maxBodyBytes
        : min(maxBodyBytes, budget.snapshot.maxArticleBytes);

    // 额度已在之前任务中耗尽时，本次任务不再发起任何请求。
    if (budget != null) {
      final availability = await budget.articleAvailability(
        sourceId: resolvedSourceId,
        endpointId: endpoint.endpointId,
      );
      if (!availability.available) {
        final reason = '${availability.limitLabel} 已达上限';
        budget.recordStop(reason);
        await _recordHealth(
          endpoint,
          checkedAt: checkedAt,
          succeeded: false,
          error: reason,
        );
        final used = budget.usage();
        return CollectionRunResult(
          status: CollectionJobStatus.budgetExceeded,
          sourceId: resolvedSourceId,
          endpointId: endpoint.endpointId,
          startedAt: startedAt,
          finishedAt: DateTime.now().toUtc(),
          error: reason,
          budgetStopReason: reason,
          budgetSnapshot: budget.snapshot,
          budgetUsage: used,
        );
      }
    }
    final fetcher = budget == null
        ? _fetcher
        : _BudgetedFetcher(
            _fetcher,
            budget,
            sourceId: resolvedSourceId,
            endpointId: endpoint.endpointId,
            interval: budget.interval,
          );
    String? budgetStopReason;
    AppLog.enter(
      Layers.collector,
      'CollectionService.collectEndpoint',
      '${endpoint.endpointType} · ${endpoint.endpointUrl} · max=$effectiveMax',
    );

    try {
      final request = CollectorRequest(
        endpoint: endpoint,
        sourceId: resolvedSourceId,
        subscriptionId: resolvedSubscriptionId,
        fetcher: fetcher,
        maxItems: effectiveMax,
        maxBodyBytes: effectiveMaxBytes,
        timeout: timeout,
      );
      final collector = _collectorFor(endpoint.endpointType);
      if (collector == null) {
        throw UnsupportedError('不支持的入口类型：${endpoint.endpointType}');
      }
      final primary = await collector.collect(request);
      final outcomes = <CollectionOutcome>[primary];
      var discovered = primary.discoveredPages.length + primary.articles.length;

      // Sitemap 只负责发现页面；正文提取由独立的 WebpageCollector 受控执行。
      if (primary.discoveredPages.isNotEmpty) {
        var extracted = 0;
        for (final page in primary.discoveredPages.take(effectiveMax)) {
          // 预算耗尽时 _BudgetedFetcher 会抛出 BudgetStopException 终止循环
          final pageEndpoint = SourceEndpoint(
            endpointId: endpoint.endpointId,
            sourceId: resolvedSourceId,
            endpointUrl: page.url,
            endpointType: 'webpage',
          );
          final pageOutcome = await _webpage.collect(
            CollectorRequest(
              endpoint: pageEndpoint,
              sourceId: resolvedSourceId,
              subscriptionId: resolvedSubscriptionId,
              fetcher: fetcher,
              maxItems: 1,
              maxBodyBytes: effectiveMaxBytes,
              timeout: timeout,
            ),
          );
          outcomes.add(pageOutcome);
          extracted++;
        }
        AppLog.info(
          Layers.collector,
          'Sitemap 发现 ${primary.discoveredPages.length} 个页面，已提取 $extracted 个',
        );
      }

      final collected = [for (final outcome in outcomes) ...outcome.articles];
      final requestsMade = outcomes.fold<int>(
        0,
        (sum, o) => sum + o.requestsMade,
      );
      final bytesDownloaded = outcomes.fold<int>(
        0,
        (sum, o) => sum + o.bytesDownloaded,
      );
      // 同一任务内重复发现同一文章时只提交一次；并推断内容类型供规则筛选。
      final distinct = <String, CollectedArticle>{
        for (final article in collected)
          article.contentHash: article.contentType == 'article'
              ? article.copyWith(
                  contentType: ContentFilter.classifyContentType(
                    article.canonicalUrl,
                    article.title,
                  ),
                )
              : article,
      }.values.toList();

      var accepted = distinct;
      var filtered = 0;
      final engine = policyEngine;
      if (resolvedSubscriptionId != null && engine != null) {
        final evaluation = await engine.filter(
          distinct,
          subscriptionId: resolvedSubscriptionId,
          sourceId: resolvedSourceId,
          endpointId: endpoint.endpointId,
        );
        accepted = evaluation.accepted;
        filtered = evaluation.rejected.length;
      }
      if (budget != null && accepted.isNotEmpty) {
        final reservation = await budget.reserveArticles(
          sourceId: resolvedSourceId,
          endpointId: endpoint.endpointId,
          count: accepted.length,
        );
        if (!reservation.allowed) {
          budgetStopReason = reservation.stopReason;
          budget.recordStop(budgetStopReason ?? '文章预算已用尽');
          accepted = const [];
        } else if (reservation.granted < accepted.length) {
          final ranked = [...accepted]
            ..sort((a, b) {
              final byPriority = b.priority.compareTo(a.priority);
              if (byPriority != 0) return byPriority;
              final byTime = (b.publishedAt ?? b.fetchedAt).compareTo(
                a.publishedAt ?? a.fetchedAt,
              );
              if (byTime != 0) return byTime;
              return a.canonicalUrl.compareTo(b.canonicalUrl);
            });
          accepted = ranked.take(reservation.granted).toList();
          budgetStopReason =
              '文章采集已按预算截断（${reservation.granted}/${ranked.length}）';
          budget.recordStop(budgetStopReason);
        }
      }

      final upsert = await articles.upsertCollected(
        accepted,
        sourceId: resolvedSourceId,
        endpointId: endpoint.endpointId,
      );
      final failedArticles = accepted
          .where((a) => a.extractionStatus == ExtractionStatus.failed)
          .length;
      final anySuccess = outcomes.any(
        (o) => o.status != CollectorStatus.failed,
      );
      final allSuccess = outcomes.every(
        (o) => o.status == CollectorStatus.success,
      );
      final status = budgetStopReason != null
          ? CollectionJobStatus.budgetExceeded
          : !anySuccess
          ? CollectionJobStatus.failed
          : allSuccess && failedArticles == 0
          ? CollectionJobStatus.completed
          : CollectionJobStatus.partialSuccess;
      final errors = [
        for (final o in outcomes)
          if (o.error != null) o.error!,
        for (final a in accepted)
          if (a.extractionError != null) '${a.title}：${a.extractionError}',
        ?budgetStopReason,
      ];
      await _recordHealth(
        endpoint,
        checkedAt: checkedAt,
        succeeded: anySuccess,
        error: status == CollectionJobStatus.failed
            ? (errors.isEmpty ? '采集失败' : errors.join('；'))
            : null,
      );

      final result = CollectionRunResult(
        status: status,
        sourceId: resolvedSourceId,
        endpointId: endpoint.endpointId,
        startedAt: startedAt,
        finishedAt: DateTime.now().toUtc(),
        discovered: discovered,
        inserted: upsert.inserted,
        updated: upsert.updated,
        linked: upsert.linked,
        failedArticles: failedArticles,
        filtered: filtered,
        requestsMade: budget?.usage().requests ?? requestsMade,
        bytesDownloaded: budget?.usage().bytes ?? bytesDownloaded,
        error: errors.isEmpty ? null : errors.join('；'),
        budgetStopReason: budgetStopReason,
        budgetSnapshot: budget?.snapshot,
        budgetUsage: budget?.usage(),
      );
      AppLog.exit(
        Layers.collector,
        'CollectionService.collectEndpoint',
        '${result.status.value} · 新增 ${result.inserted} · 筛除 ${result.filtered}',
      );
      return result;
    } on BudgetStopException catch (e) {
      budget?.recordStop(e.message);
      await _recordHealth(
        endpoint,
        checkedAt: checkedAt,
        succeeded: false,
        error: e.message,
      );
      final used = budget?.usage();
      return CollectionRunResult(
        status: CollectionJobStatus.budgetExceeded,
        sourceId: resolvedSourceId,
        endpointId: endpoint.endpointId,
        startedAt: startedAt,
        finishedAt: DateTime.now().toUtc(),
        requestsMade: used?.requests ?? 0,
        bytesDownloaded: used?.bytes ?? 0,
        error: e.message,
        budgetStopReason: e.message,
        budgetSnapshot: budget?.snapshot,
        budgetUsage: used,
      );
    } catch (e, st) {
      AppLog.fail(Layers.collector, 'CollectionService.collectEndpoint', e, st);
      await _recordHealth(
        endpoint,
        checkedAt: checkedAt,
        succeeded: false,
        error: e.toString(),
      );
      return CollectionRunResult(
        status: CollectionJobStatus.failed,
        sourceId: resolvedSourceId,
        endpointId: endpoint.endpointId,
        startedAt: startedAt,
        finishedAt: DateTime.now().toUtc(),
        error: '$e',
        budgetSnapshot: budget?.snapshot,
        budgetUsage: budget?.usage(),
      );
    }
  }

  Collector? _collectorFor(String endpointType) => switch (endpointType) {
    'rss' || 'atom' => _rss,
    'webpage' => _webpage,
    'sitemap' => _sitemap,
    _ => null,
  };

  Future<void> _recordHealth(
    SourceEndpoint endpoint, {
    required DateTime checkedAt,
    required bool succeeded,
    String? error,
  }) async {
    try {
      // 入口可能已被用户删除，健康更新失败不应影响本次采集结果。
      await sources.updateEndpoint(
        endpoint.copyWith(
          lastCheckedAt: checkedAt,
          lastSuccessAt: succeeded ? checkedAt : endpoint.lastSuccessAt,
          lastError: error,
          clearError: succeeded,
        ),
      );
    } catch (e, st) {
      AppLog.fail(Layers.db, '记录入口采集健康状态', e, st);
    }
  }
}

/// 把预算执行器包在取数器外层：每个请求与下载字节都实时受控，
/// 包括 RSS 补抓原文与 Sitemap 页面提取。
class _BudgetedFetcher implements ContentFetcher {
  _BudgetedFetcher(
    this._inner,
    this._manager, {
    required this.sourceId,
    required this.endpointId,
    required this.interval,
  });

  final ContentFetcher _inner;
  final ResourceBudgetManager _manager;
  final String sourceId;
  final String endpointId;
  final Duration interval;
  DateTime? _lastRequest;

  @override
  Future<HttpPayload> fetch(
    Uri uri, {
    int maxBytes = SafeContentFetcher.defaultMaxBytes,
    Duration timeout = SafeContentFetcher.defaultTimeout,
    TaskCancellationToken? token,
  }) async {
    token?.throwIfCancelled();
    final remainingBytes = _manager.remainingDownloadBytes;
    if (remainingBytes <= 0) {
      throw BudgetStopException(
        '单次任务下载上限 ${_manager.snapshot.maxDownloadBytesPerJob} 字节已达上限',
      );
    }
    final check = await _manager.reserveRequest(sourceId: sourceId);
    if (!check.allowed) {
      throw BudgetStopException(check.stopReason ?? '请求预算已用尽');
    }
    if (interval > Duration.zero && _lastRequest != null) {
      final wait = interval - DateTime.now().difference(_lastRequest!);
      if (wait > Duration.zero) {
        if (token == null) {
          await Future<void>.delayed(wait);
        } else {
          await token.delay(wait);
        }
      }
    }
    _lastRequest = DateTime.now();
    final payload = await _inner.fetch(
      uri,
      maxBytes: min(
        min(maxBytes, _manager.snapshot.maxArticleBytes),
        remainingBytes,
      ),
      timeout: timeout,
      token: token,
    );
    final bytesCheck = await _manager.reserveBytes(payload.bytes.length);
    if (!bytesCheck.allowed) {
      throw BudgetStopException(bytesCheck.stopReason ?? '下载预算已用尽');
    }
    return payload;
  }
}

/// 判断 URL 是否可作为采集入口（复用 P0 的安全结构校验）
bool isValidCollectionUrl(String url) {
  try {
    SourceDetector.requireSafeUrl(url);
    return true;
  } catch (_) {
    return false;
  }
}

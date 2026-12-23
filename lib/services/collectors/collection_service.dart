import '../../core/log.dart';
import '../../models/raw_article.dart';
import '../../models/source_endpoint.dart';
import '../discovery/source_detector.dart';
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
    this.requestsMade = 0,
    this.bytesDownloaded = 0,
    this.error,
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
  final int requestsMade;
  final int bytesDownloaded;
  final String? error;

  bool get isSuccess => status == CollectionJobStatus.completed;
}

/// 采集调度服务：按入口类型选择 Collector，执行数量与体积上限，
/// 汇总结果后一次性写入原始文章库并更新入口健康状态。
class CollectionService {
  CollectionService({
    required this.sources,
    required this.articles,
    ContentFetcher? fetcher,
    this.maxItemsPerEndpoint = 20,
    this.maxBodyBytes = SafeContentFetcher.defaultMaxBytes,
    this.timeout = SafeContentFetcher.defaultTimeout,
  }) : _fetcher = fetcher ?? SafeContentFetcher();

  final SourceRepository sources;
  final ArticleRepository articles;
  final ContentFetcher _fetcher;

  /// P1 默认业务层硬上限；P2 将由 ResourceBudgetManager 按用户预算替换。
  final int maxItemsPerEndpoint;
  final int maxBodyBytes;
  final Duration timeout;

  final RssCollector _rss = const RssCollector();
  final WebpageCollector _webpage = const WebpageCollector();
  final SitemapCollector _sitemap = const SitemapCollector();

  Future<CollectionRunResult> collectEndpoint(
    SourceEndpoint endpoint, {
    String? sourceId,
    int? maxItems,
  }) async {
    final startedAt = DateTime.now().toUtc();
    final resolvedSourceId = sourceId ?? endpoint.sourceId;
    final checkedAt = DateTime.now().toUtc();
    final effectiveMax = (maxItems ?? maxItemsPerEndpoint).clamp(1, 100);
    AppLog.enter(
      Layers.collector,
      'CollectionService.collectEndpoint',
      '${endpoint.endpointType} · ${endpoint.endpointUrl} · max=$effectiveMax',
    );

    try {
      final request = CollectorRequest(
        endpoint: endpoint,
        sourceId: resolvedSourceId,
        fetcher: _fetcher,
        maxItems: effectiveMax,
        maxBodyBytes: maxBodyBytes,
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
              fetcher: _fetcher,
              maxItems: 1,
              maxBodyBytes: maxBodyBytes,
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
      // 同一任务内多个来源重复发现同一文章时，只向 Repository 提交一次去重后的集合。
      final distinct = <String, CollectedArticle>{
        for (final article in collected) article.contentHash: article,
      }.values.toList();
      final upsert = await articles.upsertCollected(
        distinct,
        sourceId: resolvedSourceId,
        endpointId: endpoint.endpointId,
      );
      final failedArticles = distinct
          .where((a) => a.extractionStatus == ExtractionStatus.failed)
          .length;
      final anySuccess = outcomes.any(
        (o) => o.status != CollectorStatus.failed,
      );
      final allSuccess = outcomes.every(
        (o) => o.status == CollectorStatus.success,
      );
      final status = !anySuccess
          ? CollectionJobStatus.failed
          : allSuccess && failedArticles == 0
          ? CollectionJobStatus.completed
          : CollectionJobStatus.partialSuccess;
      final errors = [
        for (final o in outcomes)
          if (o.error != null) o.error!,
        for (final a in distinct)
          if (a.extractionError != null) '${a.title}：${a.extractionError}',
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
        requestsMade: requestsMade,
        bytesDownloaded: bytesDownloaded,
        error: errors.isEmpty ? null : errors.join('；'),
      );
      AppLog.exit(
        Layers.collector,
        'CollectionService.collectEndpoint',
        '${result.status.value} · 新增 ${result.inserted} · 复用 ${result.linked - result.inserted}',
      );
      return result;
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

/// 判断 URL 是否可作为采集入口（复用 P0 的安全结构校验）
bool isValidCollectionUrl(String url) {
  try {
    SourceDetector.requireSafeUrl(url);
    return true;
  } catch (_) {
    return false;
  }
}

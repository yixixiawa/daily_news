import 'package:sqflite/sqflite.dart';

import '../../core/errors/error_classification.dart';
import '../../core/log.dart';
import '../../core/task/task_cancellation.dart';
import '../../models/agent/agent_models.dart';
import '../../models/raw_article.dart';
import '../../models/source_endpoint.dart';
import '../collectors/collector_interface.dart';
import '../collectors/webpage_collector.dart';
import '../repositories/agent_repository.dart';
import '../repositories/article_repository.dart';
import '../search/candidate_validator.dart';

/// P6-C：已验证候选 → 受控正文采集 → 原始文章事实层。
///
/// Agent 绝不直接写 `raw_articles`；所有正文下载都走 [SafeContentFetcher] 与
/// [WebpageCollector]，采集失败的结果保持 `failed`，不得冒充已采集文章。
class ResultIngestionService {
  ResultIngestionService({
    required this.db,
    ContentFetcher? fetcher,
    this.maxConcurrentFetches = 3,
  }) : _fetcher = fetcher ?? SafeContentFetcher();

  final Database db;
  final ContentFetcher _fetcher;
  final int maxConcurrentFetches;

  static const String discoverySourceId = 'src_agent_search';
  static const String discoveryEndpointId = 'ep_agent_search';

  /// 幂等确保系统内置的「Agent 搜索发现」来源与入口存在，满足外键约束。
  Future<void> ensureDiscoverySource() async {
    final now = DateTime.now().toUtc().toIso8601String();
    await db.transaction((txn) async {
      final existing = await txn.query(
        'source_registry',
        columns: ['source_id'],
        where: 'source_id = ?',
        whereArgs: [discoverySourceId],
        limit: 1,
      );
      if (existing.isEmpty) {
        await txn.insert('source_registry', {
          'source_id': discoverySourceId,
          'name': '多 Agent 搜索发现',
          'base_domain': 'search.local',
          'description': '由多 Agent 搜索发现并经安全正文采集的文章',
          'source_type': 'webpage',
          'enabled': 1,
          'created_at': now,
          'updated_at': now,
        });
      }
      final ep = await txn.query(
        'source_endpoints',
        columns: ['endpoint_id'],
        where: 'endpoint_id = ?',
        whereArgs: [discoveryEndpointId],
        limit: 1,
      );
      if (ep.isEmpty) {
        await txn.insert('source_endpoints', {
          'endpoint_id': discoveryEndpointId,
          'source_id': discoverySourceId,
          'endpoint_url': 'https://news.google.com/',
          'endpoint_type': 'webpage',
          'enabled': 1,
        });
      }
    });
  }

  Future<List<String>> ingest({
    required String batchId,
    required AgentRepository agentRepo,
    required List<ValidatedCandidate> candidates,
    TaskCancellationToken? token,
    int maxArticles = 30,
  }) async {
    if (candidates.isEmpty) return const [];
    await ensureDiscoverySource();
    final articles = ArticleRepository(db);
    const collector = WebpageCollector();
    final collectedIds = <String>[];
    var cursor = 0;
    final workers = List.generate(
      maxConcurrentFetches < candidates.length
          ? maxConcurrentFetches
          : candidates.length,
      (_) async {
        while (true) {
          token?.throwIfCancelled();
          final idx = cursor++;
          if (idx >= candidates.length || collectedIds.length >= maxArticles) {
            return;
          }
          final item = candidates[idx];
          final resultId = await _findResultId(
            agentRepo,
            batchId,
            item.candidate.providerId,
            item.canonicalUrl,
          );
          final endpoint = SourceEndpoint(
            endpointId: discoveryEndpointId,
            sourceId: discoverySourceId,
            endpointUrl: item.candidate.url,
            endpointType: 'webpage',
          );
          try {
            final outcome = await collector.collect(
              CollectorRequest(
                endpoint: endpoint,
                sourceId: discoverySourceId,
                fetcher: token == null
                    ? _fetcher
                    : _CancellableFetcher(_fetcher, token),
                maxItems: 1,
              ),
            );
            token?.throwIfCancelled();
            final validArticles = [
              for (final a in outcome.articles)
                if (a.extractionStatus != ExtractionStatus.failed) a,
            ];
            if (validArticles.isEmpty) {
              if (resultId != null) {
                await agentRepo.markCandidateStatus(
                  resultId,
                  CandidateValidationStatus.failed,
                );
              }
              continue;
            }
            final upsert = await articles.upsertCollected(
              validArticles,
              sourceId: discoverySourceId,
              endpointId: discoveryEndpointId,
            );
            final articleId = (await db.query(
              'raw_articles',
              columns: ['article_id'],
              where: 'canonical_url = ?',
              whereArgs: [validArticles.first.canonicalUrl],
              limit: 1,
            )).firstOrNull?['article_id'] as String?;
            if (resultId != null && articleId != null) {
              await agentRepo.markCandidateStatus(
                resultId,
                CandidateValidationStatus.collected,
                articleId: articleId,
              );
            }
            if (articleId != null) {
              collectedIds.add(articleId);
            }
            AppLog.info(
              Layers.collector,
              'Agent 正文采集 ${upsert.inserted} 新增 / ${upsert.updated} 更新',
            );
          } on TaskCancelledSignal {
            rethrow;
          } catch (e, st) {
            AppLog.fail(Layers.collector, 'ResultIngestion.ingest', e, st);
            if (resultId != null) {
              await agentRepo.markCandidateStatus(
                resultId,
                CandidateValidationStatus.failed,
              );
            }
          }
        }
      },
    );
    try {
      await Future.wait(workers);
    } on TaskCancelledSignal {
      rethrow;
    }
    token?.throwIfCancelled();
    return collectedIds;
  }

  Future<String?> _findResultId(
    AgentRepository repo,
    String batchId,
    String providerId,
    String canonicalUrl,
  ) async {
    final rows = await repo.listCandidates(batchId);
    for (final row in rows) {
      if (row['provider_id'] == providerId &&
          row['canonical_url'] == canonicalUrl) {
        return row['result_id'] as String;
      }
    }
    return null;
  }
}

class _CancellableFetcher implements ContentFetcher {
  _CancellableFetcher(this._inner, this._token);

  final ContentFetcher _inner;
  final TaskCancellationToken _token;

  @override
  Future<HttpPayload> fetch(
    Uri uri, {
    int maxBytes = SafeContentFetcher.defaultMaxBytes,
    Duration timeout = SafeContentFetcher.defaultTimeout,
  }) async {
    _token.throwIfCancelled();
    final payload = await _inner.fetch(uri, maxBytes: maxBytes, timeout: timeout);
    _token.throwIfCancelled();
    return payload;
  }
}

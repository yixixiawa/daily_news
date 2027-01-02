import 'package:daily_news/core/errors/error_classification.dart';
import 'package:daily_news/core/task/task_cancellation.dart';
import 'package:daily_news/models/agent/agent_models.dart';
import 'package:daily_news/models/resource_budget.dart';
import 'package:daily_news/models/search/search_candidate.dart';
import 'package:daily_news/services/agents/agent_factory.dart';
import 'package:daily_news/services/agents/agent_plan_builder.dart';
import 'package:daily_news/services/collectors/collector_interface.dart';
import 'package:daily_news/services/policies/budget_reservation_service.dart';
import 'package:daily_news/services/repositories/agent_repository.dart';
import 'package:daily_news/services/repositories/budget_repository.dart';
import 'package:daily_news/services/search/adapters/mock_search_provider.dart';
import 'package:daily_news/services/search/adapters/rss_search_provider.dart';
import 'package:daily_news/services/search/search_provider.dart' show SearchQuery;
import 'package:daily_news/services/search/candidate_validator.dart';
import 'package:daily_news/services/search/search_provider_registry.dart';
import 'package:daily_news/services/security/url_security_policy.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/migration_test_db.dart';

const _fakeDns = ['93.184.216.34']; // example.com 公网地址

SearchCandidate candidate(
  String url,
  String title, {
  String providerId = 'mock_provider',
  String query = '',
}) =>
    SearchCandidate(
      title: title,
      url: url,
      snippet: '真实正文摘要',
      publishedAt: DateTime.utc(2026, 12, 25, 7),
      providerId: providerId,
      query: query,
    );

class _FakeHtmlFetcher implements ContentFetcher {
  const _FakeHtmlFetcher();

  @override
  Future<HttpPayload> fetch(
    Uri uri, {
    int maxBytes = SafeContentFetcher.defaultMaxBytes,
    Duration timeout = SafeContentFetcher.defaultTimeout,
    TaskCancellationToken? token,
  }) async {
    final html = '''
    <html><head><title>${uri.host} 报道</title></head>
    <body><article><h1>真实报道标题</h1>
    <p>这是一篇通过安全采集得到的完整新闻正文内容，包含足够长的文字用于验证正文提取状态为成功，并且不会出现编造的新闻事实。</p>
    <p>第二段补充背景信息，确保正文长度超过提取阈值，便于测试真实文章持久化与来源追溯链路。</p>
    </article></body></html>''';
    return HttpPayload(
      uri: uri,
      bytes: html.codeUnits,
      contentType: 'text/html; charset=utf-8',
      statusCode: 200,
    );
  }
}

void main() {
  setUpAll(initTestFfi);

  final policy = UrlSecurityPolicy(dnsResolver: (_) async => _fakeDns);

  test('搜索计划拆分受硬上限约束并覆盖差异化角度', () {
    const builder = AgentPlanBuilder();
    final plans = builder.build(
      'AI',
      scope: const SearchScope(maxResults: 30, maxWorkers: 5, categories: ['人工智能']),
    );
    expect(plans.length, lessThanOrEqualTo(5));
    expect(plans.map((p) => p.query).toSet().length, plans.length);
    expect(plans.fold<int>(0, (s, p) => s + p.resultLimit), lessThanOrEqualTo(30));
    for (final p in plans) {
      expect(p.resultLimit, lessThanOrEqualTo(10));
    }
    expect(builder.build('   '), isEmpty);
  });

  test('CandidateValidator 规范化 URL、拒绝私网/恶意时间并按 URL 去重', () async {
    const validator = CandidateValidator();
    final summary = await validator.validate(
      [
        candidate('https://EXAMPLE.com/a/?utm_source=x&b=2#frag', '标题一'),
        candidate('https://example.com/a/?b=2', '重复标题'),
        candidate('http://127.0.0.1/admin', '内网'),
        candidate('http://169.254.169.254/latest/meta-data', '元数据'),
        candidate('https://example.com/future', '未来时间')
            .copyWith(publishedAt: DateTime.utc(2099)),
      ],
      now: DateTime.utc(2026, 12, 25, 12),
    );
    expect(summary.valid, hasLength(1));
    expect(summary.valid.single.canonicalUrl, 'https://example.com/a?b=2');
    expect(summary.duplicates, 1);
    expect(summary.rejected, 3);
  });

  test('真实 RSS 适配器能解析标准化候选（无 API Key）', () {
    final adapter = GoogleNewsRssSearchProvider();
    expect(adapter.requiresApiKey, isFalse);
    expect(adapter.buildUri(const SearchQuery(query: 'AI')).queryParameters['q'], 'AI');
    const xmlText = '''
      <rss version="2.0"><channel><title>News</title>
      <item><title>大模型发布</title><link>https://example.com/ai</link>
      <description>摘要</description><pubDate>Thu, 24 Dec 2026 08:00:00 GMT</pubDate></item>
      </channel></rss>''';
    final parsed = adapter.parseRss(
      xmlText,
      query: 'AI',
      requestId: 'req_1',
      searchedAt: DateTime.utc(2026, 12, 24),
    );
    expect(parsed, hasLength(1));
    expect(parsed.single.title, '大模型发布');
    expect(parsed.single.url, 'https://example.com/ai');
    expect(parsed.single.providerId, 'google_news_rss');
  });

  test('Worker 失败不影响成功 Worker，批次部分成功并落库真实文章', () async {
    final db = await openMigratedTestDb();
    addTearDown(db.close);
    final registry = SearchProviderRegistry();
    registry.register(
      MockSearchProvider(
        providerId: 'good',
        results: [
          candidate('https://example.com/news/1', '真实报道一', providerId: 'good'),
          candidate('https://example.com/news/2', '真实报道二', providerId: 'good'),
        ],
      ),
    );
    registry.register(
      MockSearchProvider(
        providerId: 'bad',
        failWith: 'HTTP 503 Service Unavailable',
      ),
    );
    final orchestrator = createAgentOrchestrator(
      db,
      registry: registry,
      policy: policy,
      fetcher: _FakeHtmlFetcher(),
    );

    final result = await orchestrator.run(
      query: '人工智能',
      scope: const SearchScope(maxResults: 10, maxWorkers: 2),
    );
    expect(result.status, AgentBatchStatus.partialSuccess);
    expect(result.successfulWorkers, greaterThan(0));
    expect(result.failedWorkers, greaterThan(0));
    expect(result.collectedArticleIds, isNotEmpty);
    expect(result.runs.map((r) => r.status).toSet(),
        containsAll([AgentRunStatus.completed, AgentRunStatus.failed]));

    final repo = AgentRepository(db);
    final rows = await repo.listCandidates(result.batchId);
    expect(rows, isNotEmpty);
    expect(
      rows.map((r) => r['validation_status']),
      containsAll(['collected']),
    );
    // 未验证/采集失败候选不得标记 collected
    for (final row in rows) {
      if (row['validation_status'] == 'collected') {
        expect(row['article_id'], isNotNull);
      }
    }
    final articles = await db.rawQuery('SELECT COUNT(*) AS c FROM raw_articles');
    expect(articles.first['c'], greaterThan(0));
  });

  test('候选 URL 未通过安全验证时绝不触发正文下载', () async {
    final db = await openMigratedTestDb();
    addTearDown(db.close);
    var fetchCount = 0;
    final registry = SearchProviderRegistry();
    registry.register(
      MockSearchProvider(
        providerId: 'unsafe',
        results: [
          candidate('http://127.0.0.1/admin', '内网'),
          candidate('http://169.254.169.254/', '元数据'),
        ],
      ),
    );
    final orchestrator = createAgentOrchestrator(
      db,
      registry: registry,
      policy: policy,
      fetcher: _CountingFetcher(() => fetchCount++),
    );
    final result = await orchestrator.run(
      query: '测试',
      scope: const SearchScope(maxResults: 10, maxWorkers: 1),
    );
    expect(result.validCandidates, 0);
    expect(fetchCount, 0);
    expect(result.collectedArticleIds, isEmpty);
  });

  test('取消 Batch 传播到 Worker，重启可识别 interrupted 批次', () async {
    final db = await openMigratedTestDb();
    addTearDown(db.close);
    final registry = SearchProviderRegistry();
    registry.register(
      MockSearchProvider(
        providerId: 'slow',
        latency: const Duration(seconds: 5),
        results: [candidate('https://example.com/slow', '慢结果')],
      ),
    );
    final orchestrator = createAgentOrchestrator(
      db,
      registry: registry,
      policy: policy,
      fetcher: _FakeHtmlFetcher(),
    );
    final token = TaskCancellationToken();
    String? createdBatchId;
    final future = orchestrator.run(
      query: '取消测试',
      scope: const SearchScope(maxResults: 5, maxWorkers: 1),
      externalToken: token,
      onBatchCreated: (id) => createdBatchId = id,
    );
    for (var i = 0; i < 50 && createdBatchId == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(createdBatchId, isNotNull);
    expect(orchestrator.cancel(createdBatchId!), isTrue);
    final result = await future;
    expect(result.status, AgentBatchStatus.cancelled);

    final repo = AgentRepository(db);
    final staleId = await repo.createBatch(
      query: '中断批次',
      scope: const SearchScope(),
    );
    await repo.updateBatchStatus(staleId, AgentBatchStatus.searching);
    final recovered = await orchestrator.recoverInterrupted();
    expect(recovered, greaterThanOrEqualTo(1));
  });

  test('批次预算限制会阻止后续请求且错误分类包含 429 与 5xx', () async {
    final db = await openMigratedTestDb();
    addTearDown(db.close);
    final budget = ResourceBudget(name: 'Agent 预算');
    await BudgetRepository(db).save(budget);
    final service = BudgetReservationService(db);
    final batch = await service.reserve(
      budgetId: budget.budgetId,
      now: DateTime.utc(2026, 12, 25),
      scope: 'ai_calls',
      amount: 2,
      hardLimit: 2,
      batchId: 'b1',
    );
    expect(batch, isNotNull);
    expect(
      await service.reserve(
        budgetId: budget.budgetId,
        now: DateTime.utc(2026, 12, 25),
        scope: 'ai_calls',
        amount: 1,
        hardLimit: 2,
        batchId: 'b1',
      ),
      isNull,
    );
    expect(classifyTaskError('HTTP 429'), TaskErrorKind.rateLimited);
    expect(classifyTaskError('HTTP 503'), TaskErrorKind.providerUnavailable);
  });
}

class _CountingFetcher implements ContentFetcher {
  _CountingFetcher(this._increment);
  final void Function() _increment;

  @override
  Future<HttpPayload> fetch(
    Uri uri, {
    int maxBytes = SafeContentFetcher.defaultMaxBytes,
    Duration timeout = SafeContentFetcher.defaultTimeout,
    TaskCancellationToken? token,
  }) async {
    _increment();
    return HttpPayload(
      uri: uri,
      bytes: const [],
      contentType: 'text/html',
      statusCode: 200,
    );
  }
}

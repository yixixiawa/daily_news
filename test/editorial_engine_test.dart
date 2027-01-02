import 'dart:convert';

import 'package:daily_news/models/collection_policy.dart';
import 'package:daily_news/models/daily_report.dart';
import 'package:daily_news/models/editorial_run.dart';
import 'package:daily_news/models/editorial_template.dart';
import 'package:daily_news/models/resource_budget.dart';
import 'package:daily_news/models/source_endpoint.dart';
import 'package:daily_news/services/ai_service.dart';
import 'package:daily_news/services/collectors/collector_interface.dart';
import 'package:daily_news/services/editorial/editorial_engine.dart';
import 'package:daily_news/services/repositories/article_repository.dart';
import 'package:daily_news/services/repositories/budget_repository.dart';
import 'package:daily_news/services/repositories/editorial_repository.dart';
import 'package:daily_news/services/repositories/policy_repository.dart';
import 'package:daily_news/services/repositories/source_repository.dart';
import 'package:daily_news/services/repositories/subscription_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'helpers/migration_test_db.dart';

class TestEnv {
  TestEnv({
    required this.db,
    required this.subscriptions,
    required this.editorials,
    required this.budgets,
    required this.policies,
    required this.budgetId,
  });

  final Database db;
  final SubscriptionRepository subscriptions;
  final EditorialRepository editorials;
  final BudgetRepository budgets;
  final PolicyRepository policies;
  final String budgetId;
}

Future<TestEnv> seedEnv({
  bool sourceEnabled = true,
  bool withArticles = true,
  bool withSecondSource = false,
  ResourceBudget? budget,
  List<CollectionPolicy> policies = const [],
  List<CollectionPolicy> createdPolicies = const [],
}) async {
  final db = await openMigratedTestDb();
  await db.insert('subscription_profiles', {
    'subscription_id': 'sub1',
    'name': 'AI 技术日报',
    'description': '',
    'enabled': 1,
    'schedule': 'manual',
    'config_version': 1,
    'created_at': '2026-12-24T00:00:00Z',
    'updated_at': '2026-12-24T00:00:00Z',
  });
  await db.insert('source_registry', {
    'source_id': 'src1',
    'name': '示例新闻',
    'base_domain': 'news.example.com',
    'description': '',
    'source_type': 'rss',
    'enabled': sourceEnabled ? 1 : 0,
    'created_at': '2026-12-24T00:00:00Z',
    'updated_at': '2026-12-24T00:00:00Z',
  });
  await db.insert(
    'source_endpoints',
    SourceEndpoint(
      endpointId: 'ep1',
      sourceId: 'src1',
      endpointUrl: 'https://news.example.com/feed.xml',
      endpointType: 'rss',
    ).toMap(),
  );
  await db.insert('subscription_sources', {
    'subscription_id': 'sub1',
    'source_id': 'src1',
    'created_at': '2026-12-24T00:00:00Z',
  });
  if (withSecondSource) {
    await db.insert('source_registry', {
      'source_id': 'src2',
      'name': '另一家媒体',
      'base_domain': 'other.example.org',
      'description': '',
      'source_type': 'rss',
      'enabled': 1,
      'created_at': '2026-12-24T00:00:00Z',
      'updated_at': '2026-12-24T00:00:00Z',
    });
    await db.insert(
      'source_endpoints',
      SourceEndpoint(
        endpointId: 'ep2',
        sourceId: 'src2',
        endpointUrl: 'https://other.example.org/feed.xml',
        endpointType: 'rss',
      ).toMap(),
    );
    await db.insert('subscription_sources', {
      'subscription_id': 'sub1',
      'source_id': 'src2',
      'created_at': '2026-12-24T00:00:00Z',
    });
  }
  final sourceRepo = SourceRepository(db);
  final articles = ArticleRepository(db);
  final subs = SubscriptionRepository(db, sourceRepo);
  final editorials = EditorialRepository(db);
  final budgets = BudgetRepository(db);
  final policyRepo = PolicyRepository(db);

  if (withArticles) {
    await articles.upsertCollected(
      [
        CollectedArticle(
          originalUrl: 'https://news.example.com/a/1?utm_source=rss',
          canonicalUrl: 'https://news.example.com/a/1',
          title: 'OpenAI 发布 GPT-5 模型',
          content: 'OpenAI 今天正式发布 GPT-5 模型，重点提升推理能力并降低调用价格，开发者可通过 API 立即使用。',
          summary: 'OpenAI 发布 GPT-5，推理能力提升、价格下降。',
          publishedAt: DateTime.utc(2026, 12, 24, 8),
          fetchedAt: DateTime.utc(2026, 12, 24, 9),
        ),
      ],
      sourceId: 'src1',
      endpointId: 'ep1',
    );
    if (withSecondSource) {
      await articles.upsertCollected(
        [
          CollectedArticle(
            originalUrl: 'https://other.example.org/a/2',
            canonicalUrl: 'https://other.example.org/a/2',
            title: 'OpenAI 发布 GPT-5 模型（更新）',
            content: 'OpenAI 今天正式发布 GPT-5 模型，重点提升推理能力并降低调用价格，开发者可通过 API 立即使用。另一家媒体补充：安全评测结果同步公开。',
            summary: 'OpenAI 发布 GPT-5，安全评测同步公开。',
            publishedAt: DateTime.utc(2026, 12, 24, 8, 30),
            fetchedAt: DateTime.utc(2026, 12, 24, 9, 30),
          ),
        ],
        sourceId: 'src2',
        endpointId: 'ep2',
      );
    }
  }

  final effectiveBudget =
      budget ??
      ResourceBudget(
        name: '测试预算',
        subscriptionId: 'sub1',
        maxInputTokens: 4000,
        maxOutputTokens: 600,
        maxDailyTokens: 20000,
        maxDailyAiCalls: 5,
        maxOutputItems: 5,
        maxItemsPerCategory: 3,
        maxItemsPerSource: 3,
        mergeDuplicateEvents: true,
      );
  await budgets.save(effectiveBudget);
  // 与 App 启动流程一致：确保内置模板已写入，便于测试模板启停与切换
  await editorials.ensureDefaults();
  for (final p in createdPolicies) {
    await policyRepo.create(p);
  }
  return TestEnv(
    db: db,
    subscriptions: subs,
    editorials: editorials,
    budgets: budgets,
    policies: policyRepo,
    budgetId: effectiveBudget.budgetId,
  );
}

Future<String> articleIdByTitle(Database db, String fragment) async {
  final rows = await db.query('raw_articles');
  for (final row in rows) {
    final title = row['title'] as String? ?? '';
    if (title.contains(fragment)) return row['article_id'] as String;
  }
  throw StateError('未找到文章：$fragment');
}

String reportJson({
  required List<Map<String, Object?>> items,
  String title = 'AI 技术日报',
  String summary = '今日重点：OpenAI 发布 GPT-5。',
}) => jsonEncode({
  'title': title,
  'summary': summary,
  'keywords': ['AI', 'GPT-5'],
  'items': items,
});

void main() {
  setUpAll(initTestFfi);

  test('基于真实原始文章编译：来源追溯完整、Token 记录、缓存命中与失效', () async {
    final env = await seedEnv();
    addTearDown(env.db.close);
    final id1 = await articleIdByTitle(env.db, 'OpenAI 发布 GPT-5');
    final calls = <Map<String, Object?>>[];
    final engine = EditorialEngine(
      db: env.db,
      modelCall:
          ({
            required String systemPrompt,
            required String userPrompt,
            required int maxOutputTokens,
          }) async {
            calls.add({
              'system': systemPrompt,
              'user': userPrompt,
              'maxTokens': maxOutputTokens,
            });
            return EditorialModelResponse(
              text: reportJson(
                items: [
                  {
                    'title': 'GPT-5 正式发布',
                    'summary': 'OpenAI 发布 GPT-5，推理能力提升且价格下降。',
                    'detail': '新模型已通过 API 开放，开发者可立即使用。',
                    'category': 'AI',
                    'article_ids': [id1],
                    'source_urls': ['https://news.example.com/a/1'],
                    'published_at': '2026-12-24T08:00:00Z',
                    'claim_type': 'fact',
                    'confidence': 'high',
                  },
                ],
              ),
              inputTokens: 123,
              outputTokens: 45,
            );
          },
    );
    final request = const EditorialRequest(
      date: '2026-12-24',
      subscriptionId: 'sub1',
      templateId: EditorialTemplate.newsBriefTemplateId,
      keywords: ['AI'],
      model: 'deepseek-chat',
    );

    final first = await engine.compile(request);
    expect(first.fromCache, isFalse);
    expect(calls, hasLength(1));
    expect(calls.single['maxTokens'], 600); // min(模板 2000, 预算 600)
    expect(calls.single['system'].toString(), contains('不可信'));
    expect(calls.single['user'].toString(), contains(id1));
    expect(
      calls.single['user'].toString(),
      contains('https://news.example.com/a/1'),
    );
    expect(first.report.content, contains('## AI'));
    expect(first.report.content, contains('GPT-5 正式发布'));
    expect(first.report.content, contains('https://news.example.com/a/1'));
    expect(first.report.sources, ['https://news.example.com/a/1']);
    expect(first.report.keywords, contains('AI'));
    expect(first.report.editorialRunId, first.run.runId);
    expect(first.report.subscriptionId, 'sub1');
    expect(first.report.templateId, 'news_brief');
    expect(first.validation!.items, hasLength(1));

    final run = (await env.editorials.getRun(first.run.runId))!;
    expect(run.status, EditorialRunStatus.completed);
    expect(run.model, 'deepseek-chat');
    expect(run.inputTokens, 123);
    expect(run.outputTokens, 45);
    expect(run.articleCount, 1);
    expect(run.outputCount, 1);
    expect(run.rejectedCount, 0);
    expect(run.cacheKey, isNotEmpty);
    expect(run.articleFingerprint, isNotEmpty);
    expect(run.promptVersion, isNotEmpty);
    expect(run.itemTrace, hasLength(1));
    expect(run.itemTrace.single['article_ids'], [id1]);
    expect(run.itemTrace.single['source_urls'], [
      'https://news.example.com/a/1',
    ]);
    expect(run.itemTrace.single['claim_type'], 'fact');

    // 预算台账：一次 AI 调用已落库（输出按本次请求上限预留）
    final usage = await env.budgets.getDailyUsage(
      env.budgetId,
      DateTime.now().toUtc(),
    );
    expect(usage['ai_calls'], 1);
    expect(usage['ai_output_tokens'], 600);
    expect((usage['ai_input_tokens'] as int), greaterThan(0));

    // 相同输入命中缓存：不再调用模型，不新增运行记录
    final second = await engine.compile(request);
    expect(second.fromCache, isTrue);
    expect(calls, hasLength(1));
    expect(second.report.content, first.report.content);
    expect(await env.editorials.listRuns(), hasLength(1));

    // forceRefresh 强制重新编译
    final third = await engine.compile(
      const EditorialRequest(
        date: '2026-12-24',
        subscriptionId: 'sub1',
        templateId: EditorialTemplate.newsBriefTemplateId,
        keywords: ['AI'],
        model: 'deepseek-chat',
        forceRefresh: true,
      ),
    );
    expect(third.fromCache, isFalse);
    expect(calls, hasLength(2));
    expect(await env.editorials.listRuns(), hasLength(2));

    // 模板变化使缓存键失效
    await engine.compile(
      const EditorialRequest(
        date: '2026-12-24',
        subscriptionId: 'sub1',
        templateId: EditorialTemplate.timelineTemplateId,
        keywords: ['AI'],
        model: 'deepseek-chat',
      ),
    );
    expect(calls, hasLength(3));
    expect(calls.last['system'].toString(), contains('时间线'));

    // 文章集合变化使缓存键失效
    final articles = ArticleRepository(env.db);
    await articles.upsertCollected(
      [
        CollectedArticle(
          originalUrl: 'https://news.example.com/a/2',
          canonicalUrl: 'https://news.example.com/a/2',
          title: '另一条 AI 行业动态',
          content: '某公司发布新的 AI 开发工具。',
          summary: 'AI 开发工具更新',
          publishedAt: DateTime.utc(2026, 12, 24, 10),
          fetchedAt: DateTime.utc(2026, 12, 24, 10),
        ),
      ],
      sourceId: 'src1',
      endpointId: 'ep1',
    );
    final afterNewArticle = await engine.compile(request);
    expect(afterNewArticle.fromCache, isFalse);
    expect(calls, hasLength(4));
  });

  test('没有任何原始文章时不调用模型、不编造实时日报，并记录失败运行', () async {
    final env = await seedEnv(withArticles: false);
    addTearDown(env.db.close);
    var calls = 0;
    final engine = EditorialEngine(
      db: env.db,
      modelCall:
          ({
            required String systemPrompt,
            required String userPrompt,
            required int maxOutputTokens,
          }) async {
            calls++;
            return const EditorialModelResponse(text: '{}');
          },
    );
    await expectLater(
      engine.compile(
        const EditorialRequest(
          date: '2026-12-24',
          subscriptionId: 'sub1',
          keywords: ['AI'],
          model: 'deepseek-chat',
        ),
      ),
      throwsA(
        isA<EditorialFailure>().having(
          (e) => e.message,
          'message',
          contains('无法生成实时日报'),
        ),
      ),
    );
    expect(calls, 0);
    final runs = await env.editorials.listRuns();
    expect(runs, hasLength(1));
    expect(runs.single.status, EditorialRunStatus.failed);
    expect(runs.single.error, contains('原始文章'));
    expect(await env.db.query('report_response_cache'), isEmpty);
  });

  test('全部信息源暂停时不调用模型，提示没有启用入口', () async {
    final env = await seedEnv(sourceEnabled: false);
    addTearDown(env.db.close);
    var calls = 0;
    final engine = EditorialEngine(
      db: env.db,
      modelCall:
          ({
            required String systemPrompt,
            required String userPrompt,
            required int maxOutputTokens,
          }) async {
            calls++;
            return const EditorialModelResponse(text: '{}');
          },
    );
    await expectLater(
      engine.compile(
        const EditorialRequest(
          date: '2026-12-24',
          subscriptionId: 'sub1',
          model: 'deepseek-chat',
        ),
      ),
      throwsA(
        isA<EditorialFailure>().having(
          (e) => e.message,
          'message',
          contains('没有启用的信息源入口'),
        ),
      ),
    );
    expect(calls, 0);
    expect(
      (await env.editorials.listRuns()).single.status,
      EditorialRunStatus.failed,
    );
  });

  test('模型编造来源 URL 时拒绝入库并记录 rejected 运行', () async {
    final env = await seedEnv();
    addTearDown(env.db.close);
    final id1 = await articleIdByTitle(env.db, 'OpenAI 发布 GPT-5');
    var calls = 0;
    final engine = EditorialEngine(
      db: env.db,
      modelCall:
          ({
            required String systemPrompt,
            required String userPrompt,
            required int maxOutputTokens,
          }) async {
            calls++;
            return EditorialModelResponse(
              text: reportJson(
                items: [
                  {
                    'title': '编造来源的条目',
                    'summary': '摘要',
                    'article_ids': [id1],
                    'source_urls': ['https://fake.example/never-collected'],
                    'claim_type': 'fact',
                  },
                ],
              ),
            );
          },
    );
    await expectLater(
      engine.compile(
        const EditorialRequest(
          date: '2026-12-24',
          subscriptionId: 'sub1',
          model: 'deepseek-chat',
          forceRefresh: true,
        ),
      ),
      throwsA(
        isA<EditorialFailure>()
            .having((e) => e.status, 'status', EditorialRunStatus.rejected)
            .having((e) => e.message, 'message', contains('模型输出被拒绝')),
      ),
    );
    expect(calls, 1);
    final run = (await env.editorials.listRuns()).single;
    expect(run.status, EditorialRunStatus.rejected);
    expect(run.rejectedCount, 1);
    expect(run.error, contains('来源 URL'));
    expect(run.inputTokens, greaterThan(0));
    expect(await env.db.query('report_response_cache'), isEmpty);
  });

  test('部分条目编造时保留有效条目并记录被拒绝原因', () async {
    final env = await seedEnv();
    addTearDown(env.db.close);
    final id1 = await articleIdByTitle(env.db, 'OpenAI 发布 GPT-5');
    final engine = EditorialEngine(
      db: env.db,
      modelCall:
          ({
            required String systemPrompt,
            required String userPrompt,
            required int maxOutputTokens,
          }) async {
            return EditorialModelResponse(
              text: reportJson(
                items: [
                  {
                    'title': '有效条目',
                    'summary': 'OpenAI 发布 GPT-5',
                    'article_ids': [id1],
                    'claim_type': 'fact',
                  },
                  {
                    'title': '编造条目',
                    'summary': '摘要',
                    'article_ids': [id1],
                    'source_urls': ['https://fake.example/x'],
                    'claim_type': 'fact',
                  },
                ],
              ),
            );
          },
    );
    final outcome = await engine.compile(
      const EditorialRequest(
        date: '2026-12-24',
        subscriptionId: 'sub1',
        templateId: 'news_brief',
        model: 'deepseek-chat',
        forceRefresh: true,
      ),
    );
    expect(outcome.validation!.items, hasLength(1));
    expect(outcome.report.content, contains('有效条目'));
    expect(outcome.report.content, isNot(contains('fake.example')));
    final run = (await env.editorials.getRun(outcome.run.runId))!;
    expect(run.status, EditorialRunStatus.completed);
    expect(run.outputCount, 1);
    expect(run.rejectedCount, 1);
    expect(run.warnings.join(), contains('拒绝：'));
  });

  test('模型返回非 JSON 或空输出时拒绝入库并记录 rejected', () async {
    final env = await seedEnv();
    addTearDown(env.db.close);
    final engine = EditorialEngine(
      db: env.db,
      modelCall: ({
        required String systemPrompt,
        required String userPrompt,
        required int maxOutputTokens,
      }) async => const EditorialModelResponse(text: '抱歉，我无法输出 JSON'),
    );
    await expectLater(
      engine.compile(
        const EditorialRequest(
          date: '2026-12-24',
          subscriptionId: 'sub1',
          model: 'deepseek-chat',
          forceRefresh: true,
        ),
      ),
      throwsA(
        isA<EditorialFailure>().having(
          (e) => e.status,
          'status',
          EditorialRunStatus.rejected,
        ),
      ),
    );
    final run = (await env.editorials.listRuns()).single;
    expect(run.status, EditorialRunStatus.rejected);
    expect(run.error, contains('模型输出被拒绝'));
    expect(await env.db.query('report_response_cache'), isEmpty);
  });

  test('Token 预算在提交模型请求前校验：每日 Token 不足时不调用模型', () async {
    final env = await seedEnv(
      budget: ResourceBudget(
        name: '极小预算',
        subscriptionId: 'sub1',
        maxInputTokens: 4000,
        maxOutputTokens: 600,
        maxDailyTokens: 10,
        maxDailyAiCalls: 5,
      ),
    );
    addTearDown(env.db.close);
    var calls = 0;
    final engine = EditorialEngine(
      db: env.db,
      modelCall:
          ({
            required String systemPrompt,
            required String userPrompt,
            required int maxOutputTokens,
          }) async {
            calls++;
            return const EditorialModelResponse(text: '{}');
          },
    );
    await expectLater(
      engine.compile(
        const EditorialRequest(
          date: '2026-12-24',
          subscriptionId: 'sub1',
          model: 'deepseek-chat',
          forceRefresh: true,
        ),
      ),
      throwsA(
        isA<EditorialFailure>()
            .having(
              (e) => e.status,
              'status',
              EditorialRunStatus.budgetExceeded,
            )
            .having((e) => e.message, 'message', contains('每日 Token')),
      ),
    );
    expect(calls, 0);
    final run = (await env.editorials.listRuns()).single;
    expect(run.status, EditorialRunStatus.budgetExceeded);
    expect(run.error, contains('每日 Token'));
    final usage = await env.budgets.getDailyUsage(
      env.budgetId,
      DateTime.now().toUtc(),
    );
    expect(usage['ai_calls'], 0);
  });

  test('每日 AI 调用次数上限生效：第二次强制刷新被预算拦截', () async {
    final env = await seedEnv(
      budget: ResourceBudget(
        name: '调用次数预算',
        subscriptionId: 'sub1',
        maxInputTokens: 4000,
        maxOutputTokens: 600,
        maxDailyTokens: 200000,
        maxDailyAiCalls: 1,
      ),
    );
    addTearDown(env.db.close);
    final id1 = await articleIdByTitle(env.db, 'OpenAI 发布 GPT-5');
    var calls = 0;
    final engine = EditorialEngine(
      db: env.db,
      modelCall:
          ({
            required String systemPrompt,
            required String userPrompt,
            required int maxOutputTokens,
          }) async {
            calls++;
            return EditorialModelResponse(
              text: reportJson(
                items: [
                  {
                    'title': '条目',
                    'summary': '摘要',
                    'article_ids': [id1],
                    'claim_type': 'fact',
                  },
                ],
              ),
            );
          },
    );
    const request = EditorialRequest(
      date: '2026-12-24',
      subscriptionId: 'sub1',
      model: 'deepseek-chat',
      forceRefresh: true,
    );
    await engine.compile(request);
    expect(calls, 1);
    await expectLater(
      engine.compile(request),
      throwsA(
        isA<EditorialFailure>().having(
          (e) => e.message,
          'message',
          contains('每日 AI 调用上限'),
        ),
      ),
    );
    expect(calls, 1);
    final runs = await env.editorials.listRuns();
    expect(
      runs.any((r) => r.status == EditorialRunStatus.budgetExceeded),
      isTrue,
    );
    expect(
      runs.where((r) => r.status == EditorialRunStatus.completed),
      hasLength(1),
    );
  });

  test('最终输出条数受预算限制，超出条目被拒绝并记录', () async {
    final env = await seedEnv(
      budget: ResourceBudget(
        name: '输出上限预算',
        subscriptionId: 'sub1',
        maxInputTokens: 8000,
        maxOutputTokens: 1000,
        maxDailyTokens: 200000,
        maxDailyAiCalls: 5,
        maxOutputItems: 2,
        maxItemsPerCategory: 10,
        maxItemsPerSource: 10,
        mergeDuplicateEvents: false,
      ),
    );
    addTearDown(env.db.close);
    final id1 = await articleIdByTitle(env.db, 'OpenAI 发布 GPT-5');
    final items = <Map<String, Object?>>[];
    for (var i = 0; i < 4; i++) {
      items.add({
        'title': '条目 $i',
        'summary': '摘要 $i',
        'category': '分类 $i',
        'article_ids': [id1],
        'claim_type': 'fact',
      });
    }
    final engine = EditorialEngine(
      db: env.db,
      modelCall: ({
        required String systemPrompt,
        required String userPrompt,
        required int maxOutputTokens,
      }) async => EditorialModelResponse(text: reportJson(items: items)),
    );
    final outcome = await engine.compile(
      const EditorialRequest(
        date: '2026-12-24',
        subscriptionId: 'sub1',
        model: 'deepseek-chat',
        forceRefresh: true,
      ),
    );
    expect(outcome.validation!.items, hasLength(2));
    expect(outcome.validation!.rejected, hasLength(2));
    final run = (await env.editorials.getRun(outcome.run.runId))!;
    expect(run.outputCount, 2);
    expect(run.rejectedCount, 2);
    expect(run.warnings.join(), contains('超出最终输出上限'));
  });

  test('多来源事件合并：提示词保留全部文章与来源，重复条目合并后不丢失细节', () async {
    final env = await seedEnv(withSecondSource: true);
    addTearDown(env.db.close);
    final id1 = await articleIdByTitle(env.db, 'OpenAI 发布 GPT-5 模型');
    final id2 = await articleIdByTitle(env.db, '（更新）');
    final calls = <String>[];
    final engine = EditorialEngine(
      db: env.db,
      modelCall:
          ({
            required String systemPrompt,
            required String userPrompt,
            required int maxOutputTokens,
          }) async {
            calls.add(userPrompt);
            return EditorialModelResponse(
              text: reportJson(
                items: [
                  {
                    'title': 'GPT-5 发布',
                    'summary': 'OpenAI 发布 GPT-5',
                    'detail': '推理能力提升，价格下降。',
                    'category': 'AI',
                    'article_ids': [id1],
                    'source_urls': ['https://news.example.com/a/1'],
                    'claim_type': 'fact',
                    'confidence': 'high',
                  },
                  {
                    'title': 'GPT-5 发布（安全评测）',
                    'summary': '安全评测同步公开',
                    'detail': '安全评测结果同步公开。',
                    'category': 'AI',
                    'article_ids': [id2],
                    'source_urls': ['https://other.example.org/a/2'],
                    'claim_type': 'inference',
                    'confidence': 'low',
                  },
                ],
              ),
            );
          },
    );
    final outcome = await engine.compile(
      const EditorialRequest(
        date: '2026-12-24',
        subscriptionId: 'sub1',
        model: 'deepseek-chat',
        forceRefresh: true,
      ),
    );
    expect(calls, hasLength(1));
    // 去重后同一个事件只出现一次，但保留了两篇文章 ID 与两个 URL
    expect('### 事件'.allMatches(calls.single).length, 1);
    expect(calls.single, contains(id1));
    expect(calls.single, contains(id2));
    expect(calls.single, contains('https://news.example.com/a/1'));
    expect(calls.single, contains('https://other.example.org/a/2'));

    expect(outcome.validation!.items, hasLength(1));
    expect(outcome.validation!.mergedCount, 1);
    final item = outcome.validation!.items.single;
    expect(item.articleIds, containsAll([id1, id2]));
    expect(
      item.sourceUrls,
      containsAll([
        'https://news.example.com/a/1',
        'https://other.example.org/a/2',
      ]),
    );
    expect(item.detail, contains('推理能力提升'));
    expect(item.detail, contains('安全评测结果同步公开'));
    expect(item.claimType.value, 'inference');
    expect(
      outcome.report.sources,
      containsAll([
        'https://news.example.com/a/1',
        'https://other.example.org/a/2',
      ]),
    );
    final run = (await env.editorials.getRun(outcome.run.runId))!;
    expect(run.articleCount, 2);
    expect(run.outputCount, 1);
    expect(run.warnings.join(), contains('合并重复报道'));
  });

  test('采集规则筛除全部文章时不生成日报并记录失败', () async {
    final env = await seedEnv(
      createdPolicies: [
        CollectionPolicy(subscriptionId: 'sub1', excludeKeywords: ['OpenAI']),
      ],
    );
    addTearDown(env.db.close);
    var calls = 0;
    final engine = EditorialEngine(
      db: env.db,
      modelCall:
          ({
            required String systemPrompt,
            required String userPrompt,
            required int maxOutputTokens,
          }) async {
            calls++;
            return const EditorialModelResponse(text: '{}');
          },
    );
    await expectLater(
      engine.compile(
        const EditorialRequest(
          date: '2026-12-24',
          subscriptionId: 'sub1',
          model: 'deepseek-chat',
          forceRefresh: true,
        ),
      ),
      throwsA(
        isA<EditorialFailure>().having(
          (e) => e.message,
          'message',
          contains('均被采集规则筛除'),
        ),
      ),
    );
    expect(calls, 0);
    expect(
      (await env.editorials.listRuns()).single.status,
      EditorialRunStatus.failed,
    );
  });

  test('订阅暂停或模板停用时明确拒绝，不调用模型', () async {
    final env = await seedEnv();
    addTearDown(env.db.close);
    var calls = 0;
    final engine = EditorialEngine(
      db: env.db,
      modelCall:
          ({
            required String systemPrompt,
            required String userPrompt,
            required int maxOutputTokens,
          }) async {
            calls++;
            return const EditorialModelResponse(text: '{}');
          },
    );
    await env.subscriptions.setEnabled('sub1', false);
    await expectLater(
      engine.compile(
        const EditorialRequest(
          date: '2026-12-24',
          subscriptionId: 'sub1',
          model: 'deepseek-chat',
        ),
      ),
      throwsA(
        isA<EditorialFailure>().having(
          (e) => e.message,
          'message',
          contains('已暂停'),
        ),
      ),
    );
    await env.subscriptions.setEnabled('sub1', true);
    await env.editorials.setEnabled(
      EditorialTemplate.timelineTemplateId,
      false,
    );
    await expectLater(
      engine.compile(
        const EditorialRequest(
          date: '2026-12-24',
          subscriptionId: 'sub1',
          templateId: EditorialTemplate.timelineTemplateId,
          model: 'deepseek-chat',
        ),
      ),
      throwsA(
        isA<EditorialFailure>().having(
          (e) => e.message,
          'message',
          contains('已停用'),
        ),
      ),
    );
    expect(calls, 0);
  });

  test('离线兜底日报明确标记为历史回顾，不冒充实时新闻', () {
    final empty = AiService.buildOfflineReview(
      today: '2026-12-24',
      recent: const [],
    );
    expect(empty.title, contains('历史回顾'));
    expect(empty.summary, contains('不是实时新闻'));
    expect(empty.content, contains('非实时'));

    final recent = AiService.buildOfflineReview(
      today: '2026-12-24',
      recent: [
        DailyReport(
          reportDate: '2026-12-23',
          title: '昨日日报',
          content: '## 昨日\n- 旧内容',
          summary: '昨日的摘要内容',
          sources: const ['https://news.example.com/a/1'],
          keywords: const ['AI'],
        ),
      ],
    );
    expect(recent.title, contains('历史回顾'));
    expect(recent.title, isNot(contains('今日要闻')));
    expect(recent.summary, contains('不是本次实时采集结果'));
    expect(recent.content, contains('昨日'));
    expect(recent.content, contains('2026-12-23'));
    expect(recent.content, contains('非实时'));
    expect(recent.content, contains('不代表今日新闻'));
  });
}

import 'package:daily_news/models/collection_policy.dart';
import 'package:daily_news/models/resource_budget.dart';
import 'package:daily_news/models/source_endpoint.dart';
import 'package:daily_news/services/collectors/collection_service.dart';
import 'package:daily_news/services/policies/collection_policy_engine.dart';
import 'package:daily_news/services/policies/resource_budget_manager.dart';
import 'package:daily_news/services/repositories/article_repository.dart';
import 'package:daily_news/services/repositories/budget_repository.dart';
import 'package:daily_news/services/repositories/policy_repository.dart';
import 'package:daily_news/services/repositories/source_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'collector_test.dart' as fixtures;
import 'helpers/migration_test_db.dart';

Future<SourceEndpoint> seed(Database db) async {
  await db.insert('subscription_profiles', {
    'subscription_id': 'sub1',
    'name': '订阅一',
    'created_at': '2026-12-23T00:00:00Z',
    'updated_at': '2026-12-23T00:00:00Z',
  });
  await db.insert('source_registry', {
    'source_id': 'src1',
    'name': '来源一',
    'base_domain': 'news.example.com',
    'source_type': 'rss',
    'created_at': '2026-12-23T00:00:00Z',
    'updated_at': '2026-12-23T00:00:00Z',
  });
  final endpoint = SourceEndpoint(
    endpointId: 'ep1',
    sourceId: 'src1',
    endpointUrl: 'https://news.example.com/feed.xml',
    endpointType: 'rss',
  );
  await db.insert('source_endpoints', endpoint.toMap());
  return endpoint;
}

void main() {
  setUpAll(initTestFfi);

  test('采集规则筛除不相关文章，预算按单入口上限停止并记录消耗', () async {
    final db = await openMigratedTestDb();
    final endpoint = await seed(db);
    final policies = PolicyRepository(db);
    await policies.create(
      CollectionPolicy(
        subscriptionId: 'sub1',
        includeKeywords: ['网页正文'],
        excludeKeywords: ['首条真实报道'],
      ),
    );
    final budgetRepo = BudgetRepository(db);
    final budget = ResourceBudget(
      name: '测试预算',
      subscriptionId: 'sub1',
      perEndpointMaxArticles: 10,
      maxArticlesPerJob: 1,
      sourceRequestIntervalSeconds: 0,
    );
    await budgetRepo.save(budget);
    final fetcher = fixtures.FixtureFetcher({
      'https://news.example.com/feed.xml': fixtures.rssSample,
      'https://news.example.com/a/2': fixtures.articleHtml,
    });
    final manager = ResourceBudgetManager(budgetRepo, budget);
    final service = CollectionService(
      sources: SourceRepository(db),
      articles: ArticleRepository(db),
      fetcher: fetcher,
      policyEngine: CollectionPolicyEngine(policies),
      budgetManager: manager,
      subscriptionId: 'sub1',
    );
    final result = await service.collectEndpoint(endpoint);
    // 单入口上限与预算均为 1，采集恰好在预算内完成，未超额请求
    expect(result.status, CollectionJobStatus.completed);
    expect(result.filtered, 1); // 首条被排除关键词筛除
    expect(result.inserted, 1); // 仅保留通过规则且在预算内的 1 篇
    expect(result.budgetSnapshot?.maxArticlesPerJob, 1);
    expect(result.budgetUsage?.articles, 1);
    final daily = await budgetRepo.getDailyUsage(
      budget.budgetId,
      DateTime.now().toUtc(),
    );
    expect(daily['articles_collected'], 1);
    await db.close();
  });

  test('无匹配规则时文章仍受预算上限约束且不超额请求', () async {
    final db = await openMigratedTestDb();
    final endpoint = await seed(db);
    final budgetRepo = BudgetRepository(db);
    final budget = ResourceBudget(
      name: '请求上限',
      subscriptionId: 'sub1',
      maxRequestsPerJob: 1,
      maxArticlesPerJob: 10,
      sourceRequestIntervalSeconds: 0,
    );
    await budgetRepo.save(budget);
    final fetcher = fixtures.FixtureFetcher({
      'https://news.example.com/feed.xml': fixtures.rssSample,
      'https://news.example.com/a/2': fixtures.articleHtml,
    });
    final service = CollectionService(
      sources: SourceRepository(db),
      articles: ArticleRepository(db),
      fetcher: fetcher,
      policyEngine: CollectionPolicyEngine(PolicyRepository(db)),
      budgetManager: ResourceBudgetManager(budgetRepo, budget),
      subscriptionId: 'sub1',
    );
    final result = await service.collectEndpoint(endpoint);
    expect(result.status, CollectionJobStatus.budgetExceeded);
    expect(result.requestsMade, 1); // feed 之后不再补抓原文
    expect(result.budgetStopReason, contains('请求'));
    await db.close();
  });
}

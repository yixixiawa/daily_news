import 'dart:convert';

import 'package:daily_news/models/agent/agent_config.dart';
import 'package:daily_news/models/agent/agent_models.dart';
import 'package:daily_news/models/subscription/subscription_filters.dart';
import 'package:daily_news/services/agents/agent_factory.dart';
import 'package:daily_news/services/db_migrations.dart';
import 'package:daily_news/services/maintenance/data_maintenance_service.dart';
import 'package:daily_news/services/observability/task_observability_service.dart';
import 'package:daily_news/services/repositories/subscription_upgrade_repository.dart';
import 'package:daily_news/services/search/adapters/mock_search_provider.dart';
import 'package:daily_news/services/search/search_provider_registry.dart';
import 'package:daily_news/services/security/url_security_policy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'helpers/migration_test_db.dart';

const _now = '2026-12-25T12:00:00.000Z';

Future<void> _seedBase(Database db) async {
  await db.insert('source_registry', {
    'source_id': 'src_p8',
    'name': 'P8 来源',
    'base_domain': 'p8.example.com',
    'source_type': 'rss',
    'created_at': _now,
    'updated_at': _now,
  });
  await db.insert('source_endpoints', {
    'endpoint_id': 'ep_src_p8',
    'source_id': 'src_p8',
    'endpoint_url': 'https://p8.example.com/feed.xml',
    'endpoint_type': 'rss',
  });
  await db.insert('subscription_profiles', {
    'subscription_id': 'sub_p8',
    'name': '测试订阅',
    'created_at': _now,
    'updated_at': _now,
  });
  await db.insert('subscription_sources', {
    'subscription_id': 'sub_p8',
    'source_id': 'src_p8',
    'created_at': _now,
  });
  await db.insert('news_categories', {
    'category_id': 'cat_p8_ai',
    'slug': 'p8-ai',
    'name': '人工智能',
    'origin': 'system',
    'is_active': 1,
    'created_at': _now,
    'updated_at': _now,
  });
  await db.insert('raw_articles', {
    'article_id': 'art_p8',
    'canonical_url': 'https://p8.example.com/ai',
    'title': 'AI 模型发布',
    'content': '这是一段用于产品化测试的较长正文内容，包含人工智能模型与产业合作信息。' * 4,
    'summary': '摘要',
    'published_at': _now,
    'fetched_at': _now,
    'content_hash': 'hash_p8',
    'extraction_status': 'success',
  });
  await db.insert('article_sources', {
    'article_id': 'art_p8',
    'source_id': 'src_p8',
    'endpoint_id': 'ep_src_p8',
    'original_url': 'https://p8.example.com/ai',
    'first_seen_at': _now,
    'last_seen_at': _now,
  });
}

void main() {
  setUpAll(initTestFfi);

  test('v13 → v14 迁移新增订阅升级与指标表，外键完整', () async {
    final path = await freshTempDbPath('p8_v14_upgrade.db');
    final db = await openMigratedTestDb(version: 13, path: path);
    await _seedBase(db);
    await db.close();

    final upgraded = await openMigratedTestDb(version: kDbVersion, path: path);
    addTearDown(upgraded.close);
    expect(await upgraded.getVersion(), kDbVersion);
    final cols = await upgraded.rawQuery('PRAGMA table_info(subscription_profiles)');
    expect(cols.map((c) => c['name']),
        containsAll(['min_quality_score', 'since_hours', 'keywords_json', 'events_json']));
    final tables = await upgraded.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name IN "
        "('subscription_categories','subscription_entities','task_metrics')");
    expect(tables, hasLength(3));
    expect(await upgraded.rawQuery('PRAGMA foreign_key_check'), isEmpty);
  });

  test('AgentConfig 硬上限生效并约束真实编排请求', () async {
    final extreme = AgentConfig(
      enabledAngleIndices: const [-1, 0, 0, 99, 2],
      maxRequestsPerWorker: 99,
      maxConcurrentWorkers: 99,
      maxWorkers: 99,
      maxCostUnits: 999,
      retryMaxAttempts: 9,
      workerTimeoutMs: 999999,
      batchTimeoutSeconds: 99999,
    ).normalize();
    expect(extreme.enabledAngleIndices, [0, 2]);
    expect(extreme.maxRequestsPerWorker, AgentConfig.hardMaxRequestsPerWorker);
    expect(extreme.maxConcurrentWorkers, AgentConfig.hardMaxConcurrentWorkers);
    expect(extreme.maxWorkers, AgentConfig.hardMaxWorkers);
    expect(extreme.maxCostUnits, AgentConfig.hardMaxCostUnits);
    expect(extreme.retryMaxAttempts, AgentConfig.hardMaxRetryAttempts);
    expect(AgentConfig.fromJson(extreme.toJson()).enabledAngleIndices, [0, 2]);

    final db = await openMigratedTestDb();
    addTearDown(db.close);
    final registry = SearchProviderRegistry();
    registry.register(MockSearchProvider(providerId: 'mock_p8'));
    final orchestrator = createAgentOrchestrator(
      db,
      registry: registry,
      policy: const UrlSecurityPolicy(),
      config: const AgentConfig(
        enabledAngleIndices: [0, 1],
        maxCostUnits: 2,
        maxRequestsPerWorker: 1,
        maxWorkers: 2,
      ),
    );
    final result = await orchestrator.run(
      query: 'AI',
      scope: const SearchScope(maxResults: 10, maxWorkers: 2),
    );
    // 批次成本上限为 2 个请求单位，因此不会无限发起调用。
    final runs = await orchestrator.repository.listRuns(result.batchId);
    expect(runs.length, lessThanOrEqualTo(2));
    expect(result.status, isA<AgentBatchStatus>());
  });

  test('分类订阅与关注规则持久化，删除订阅不伤共享来源与文章', () async {
    final db = await openMigratedTestDb();
    addTearDown(db.close);
    await _seedBase(db);
    final repo = SubscriptionUpgradeRepository(db);

    await repo.setCategories('sub_p8', ['cat_p8_ai']);
    await repo.addEntity('sub_p8', 'OpenAI', type: 'entity');
    await repo.updateFilters('sub_p8', const SubscriptionFilters(
      minQualityScore: 0.5,
      sinceHours: 48,
      maxPushPerDay: 500,
      keywords: ['大模型'],
      events: ['发布会'],
    ));
    final filters = await repo.getFilters('sub_p8');
    expect(filters.categoryIds, ['cat_p8_ai']);
    expect(filters.entities.single.$1, 'OpenAI');
    expect(filters.minQualityScore, 0.5);
    expect(filters.maxPushPerDay, SubscriptionFilters.hardMaxPushPerDay);

    final now = DateTime.utc(2026, 12, 25, 12);
    expect(filters.matches(
      now: now,
      publishedAt: now.subtract(const Duration(hours: 2)),
      qualityScore: 0.7,
      categoryIds: ['cat_p8_ai'],
    ), isTrue);
    expect(filters.matches(
      now: now,
      publishedAt: now.subtract(const Duration(hours: 2)),
      qualityScore: 0.4,
      categoryIds: ['cat_p8_ai'],
    ), isFalse);
    expect(filters.matches(
      now: now,
      publishedAt: now.subtract(const Duration(hours: 100)),
      qualityScore: 0.9,
      title: '大模型发布',
    ), isFalse);

    await db.delete('subscription_profiles',
        where: 'subscription_id = ?', whereArgs: ['sub_p8']);
    expect(await db.rawQuery('SELECT COUNT(*) AS c FROM subscription_categories'),
        [
          {'c': 0}
        ]);
    expect(await db.rawQuery('SELECT COUNT(*) AS c FROM source_registry'),
        [
          {'c': 1}
        ]);
    expect(await db.rawQuery('SELECT COUNT(*) AS c FROM raw_articles'),
        [
          {'c': 1}
        ]);
  });

  test('可观测性汇总阶段指标与可重试错误', () async {
    final db = await openMigratedTestDb();
    addTearDown(db.close);
    await _seedBase(db);
    final obs = TaskObservabilityService(db);
    await obs.recordStage(
      stage: 'collection',
      durationMs: 120,
      downloadBytes: 4096,
      dedupeCount: 3,
      classificationFailures: 1,
    );
    await db.insert('resource_budgets', {
      'budget_id': 'bud_p8',
      'name': 'P8 预算',
      'created_at': _now,
      'updated_at': _now,
    });
    await db.insert('budget_daily_usage', {
      'budget_id': 'bud_p8',
      'usage_date': '2026-12-25',
      'articles_collected': 1,
      'requests_made': 2,
      'ai_calls': 1,
      'ai_input_tokens': 100,
      'ai_output_tokens': 50,
      'cost': 0.25,
    });
    final snapshot = await obs.collect();
    expect(snapshot.downloadBytes, 4096);
    expect(snapshot.dedupeCount, 3);
    expect(snapshot.classificationFailures, 1);
    expect(snapshot.aiInputTokens, 100);
    expect(snapshot.cost, 0.25);
    expect(snapshot.collectedArticles, 1);
  });

  test('数据管理预览、确认清理、导出与备份恢复', () async {
    final db = await openMigratedTestDb();
    addTearDown(db.close);
    await _seedBase(db);
    await db.insert('agent_task_batches', {
      'batch_id': 'batch_p8_old',
      'query': 'AI',
      'status': 'completed',
      'created_at': '2020-01-01T00:00:00.000Z',
    });
    await db.insert('agent_task_runs', {
      'run_id': 'run_p8_old',
      'batch_id': 'batch_p8_old',
      'worker_key': 'w1',
      'query': 'AI',
      'status': 'completed',
      'created_at': '2020-01-01T00:00:00.000Z',
    });
    await db.insert('agent_search_results', {
      'result_id': 'res_old',
      'batch_id': 'batch_p8_old',
      'run_id': 'run_p8_old',
      'provider_id': 'rss',
      'query': 'AI',
      'title': '旧候选',
      'url': 'https://p8.example.com/old',
      'validation_status': 'collected',
      'article_id': 'art_p8',
      'created_at': '2020-01-01T00:00:00.000Z',
    });
    final service = DataMaintenanceService(db);
    final cutoff = DateTime.utc(2026, 12, 26);
    final preview = await service.preview(cutoff: cutoff);
    expect(preview.expiredCandidates, 1);

    await expectLater(
      service.cleanup(confirm: false, cutoff: cutoff),
      throwsA(isA<StateError>()),
    );

    final backup = await service.exportBackupJson();
    final decoded = jsonDecode(backup) as Map<String, dynamic>;
    expect(decoded['format'], 'daily_news_backup');
    expect(decoded['formatVersion'], 2);
    expect(decoded['checksum'], isA<String>());
    expect((decoded['tables'] as Map)['raw_articles'], hasLength(1));

    final news = await service.exportNewsJson();
    expect(news, contains('AI 模型发布'));

    final removed = await service.cleanup(
      confirm: true,
      cutoff: cutoff,
      clearOldReports: true,
      clearOldArticles: true,
    );
    expect(removed.expiredCandidates, 1);
    expect(await db.rawQuery('SELECT COUNT(*) AS c FROM raw_articles'),
        [
          {'c': 0}
        ]);
    // 共享来源与订阅仍在
    expect(await db.rawQuery('SELECT COUNT(*) AS c FROM source_registry'),
        [
          {'c': 1}
        ]);
    expect(await db.rawQuery('SELECT COUNT(*) AS c FROM subscription_sources'),
        [
          {'c': 1}
        ]);

    await service.importBackupJson(backup);
    expect(await db.rawQuery('SELECT COUNT(*) AS c FROM raw_articles'),
        [
          {'c': 1}
        ]);
    expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
  });
}

import 'package:daily_news/models/resource_budget.dart';
import 'package:daily_news/services/policies/resource_budget_manager.dart';
import 'package:daily_news/services/repositories/budget_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/migration_test_db.dart';

void main() {
  setUpAll(initTestFfi);

  test('单任务、每日全局与单来源每日文章上限分别生效', () async {
    final db = await openMigratedTestDb();
    final repo = BudgetRepository(db);
    await db.insert('subscription_profiles', {
      'subscription_id': 'sub1',
      'name': '订阅',
      'created_at': '2026-12-23T00:00:00Z',
      'updated_at': '2026-12-23T00:00:00Z',
    });
    final budget = await repo.getOrCreate('sub1');
    final now = DateTime.utc(2026, 12, 23, 10);
    final manager = ResourceBudgetManager(
      repo,
      budget.copyWith(
        maxArticlesPerJob: 10,
        maxArticlesPerDay: 4,
        perSourceDailyMaxArticles: 2,
        sourceRequestIntervalSeconds: 0,
      ),
      now: now,
    );
    expect(
      (await manager.reserveArticles(sourceId: 's1', count: 2)).granted,
      2,
    );
    final sourceLimit = await manager.reserveArticles(sourceId: 's1');
    expect(sourceLimit.allowed, isFalse);
    expect(sourceLimit.stopReason, contains('单来源每日文章上限'));

    expect((await manager.reserveArticles(sourceId: 's2')).allowed, isTrue);
    expect((await manager.reserveArticles(sourceId: 's2')).allowed, isTrue);
    final dailyLimit = await manager.reserveArticles(sourceId: 's2');
    expect(dailyLimit.allowed, isFalse);
    expect(dailyLimit.stopReason, contains('每日文章上限'));

    // 同一天换成新任务，每日已消耗 4/4，不能再采集
    final second = ResourceBudgetManager(
      repo,
      budget.copyWith(maxArticlesPerJob: 10, maxArticlesPerDay: 4),
      now: now,
    );
    expect((await second.reserveArticles(count: 1)).allowed, isFalse);
    expect(
      (await repo.getDailyUsage(budget.budgetId, now))['articles_collected'],
      4,
    );
    await db.close();
  });

  test('AI 输入/输出 Token、每日 Token、调用次数与费用预算分别校验', () async {
    final db = await openMigratedTestDb();
    final repo = BudgetRepository(db);
    final now = DateTime.utc(2026, 12, 23);
    final budget = ResourceBudget(
      name: 'AI 预算',
      maxInputTokens: 100,
      maxOutputTokens: 50,
      maxDailyTokens: 200,
      maxDailyAiCalls: 2,
      dailyCostBudget: 0.5,
    );
    await repo.save(budget);
    final manager = ResourceBudgetManager(repo, budget, now: now);
    expect(
      (await manager.reserveAi(
        inputTokens: 60,
        outputTokens: 30,
        cost: 0.2,
      )).allowed,
      isTrue,
    );
    expect(
      (await manager.reserveAi(inputTokens: 50, outputTokens: 10)).stopReason,
      contains('单次输入 Token'),
    );
    expect(
      (await manager.reserveAi(inputTokens: 40, outputTokens: 60)).stopReason,
      contains('单次输出 Token'),
    );
    final second = await manager.reserveAi(
      inputTokens: 20,
      outputTokens: 10,
      cost: 0.2,
    );
    expect(second.allowed, isTrue);
    expect(
      (await manager.reserveAi(inputTokens: 1, outputTokens: 1)).stopReason,
      contains('每日 AI 调用'),
    );
    expect(manager.usage().inputTokens, 80);
    expect(manager.usage().outputTokens, 40);
    expect(manager.usage().aiCalls, 2);
    await db.close();
  });

  test('stop / truncate / warn 策略行为不同，warn 不绕过硬上限', () async {
    final db = await openMigratedTestDb();
    final repo = BudgetRepository(db);
    final now = DateTime.utc(2026, 12, 23);
    final stopBudget = ResourceBudget(name: 'stop', maxArticlesPerJob: 2);
    await repo.save(stopBudget);
    final stop = ResourceBudgetManager(repo, stopBudget, now: now);
    expect((await stop.reserveArticles(count: 3)).allowed, isFalse);

    final truncateBudget = ResourceBudget(
      name: 'truncate',
      maxArticlesPerJob: 2,
      overLimitPolicy: BudgetOverflowPolicy.truncate,
    );
    await repo.save(truncateBudget);
    final truncate = ResourceBudgetManager(repo, truncateBudget, now: now);
    final granted = await truncate.reserveArticles(count: 3);
    expect(granted.allowed, isTrue);
    expect(granted.granted, 2);

    final warnBudget = ResourceBudget(
      name: 'warn',
      maxArticlesPerJob: 2,
      maxDownloadBytesPerJob: 100,
      overLimitPolicy: BudgetOverflowPolicy.warn,
    );
    await repo.save(warnBudget);
    final warn = ResourceBudgetManager(repo, warnBudget, now: now);
    expect((await warn.reserveBytes(80)).warning, contains('已使用 80/100'));
    expect((await warn.reserveBytes(50)).allowed, isFalse);
    await db.close();
  });

  test('并发任务共享预算不超额，失败后已消耗记录不丢失，快照不被篡改', () async {
    final db = await openMigratedTestDb();
    final repo = BudgetRepository(db);
    final now = DateTime.utc(2026, 12, 23);
    final budget = ResourceBudget(
      name: '并发预算',
      maxArticlesPerJob: 5,
      maxArticlesPerDay: 5,
      maxRequestsPerJob: 4,
    );
    await repo.save(budget);
    final snapshot = budget.snapshot();

    final a = ResourceBudgetManager(repo, budget, now: now);
    final b = ResourceBudgetManager(repo, budget, now: now);
    final results = await Future.wait([
      a.reserveArticles(count: 3),
      b.reserveArticles(count: 2),
      ResourceBudgetManager(repo, budget, now: now).reserveArticles(count: 1),
    ]);
    expect(results[0].granted + results[1].granted, 5);
    expect(results[2].allowed, isFalse);
    expect(
      (await repo.getDailyUsage(budget.budgetId, now))['articles_collected'],
      5,
    );

    // 用户修改预算只影响后续任务，已有快照不变
    final edited = budget.copyWith(maxArticlesPerDay: 100);
    await repo.save(edited);
    expect(snapshot.maxArticlesPerDay, 5);
    expect(a.snapshot.maxArticlesPerDay, 5);
    expect(
      (await repo.getDailyUsage(budget.budgetId, now))['articles_collected'],
      5,
    );
    await db.close();
  });
}

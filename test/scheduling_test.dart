import 'package:daily_news/models/collection_policy.dart';
import 'package:daily_news/models/scheduled_task_run.dart';
import 'package:daily_news/models/source_endpoint.dart';
import 'package:daily_news/models/source_registry.dart';
import 'package:daily_news/models/subscription_schedule.dart';
import 'package:daily_news/services/repositories/article_repository.dart';
import 'package:daily_news/services/repositories/budget_repository.dart';
import 'package:daily_news/services/repositories/policy_repository.dart';
import 'package:daily_news/services/repositories/schedule_repository.dart';
import 'package:daily_news/services/repositories/source_repository.dart';
import 'package:daily_news/services/repositories/subscription_repository.dart';
import 'package:daily_news/services/scheduling/scheduled_collection_runner.dart';
import 'package:daily_news/services/scheduling/subscription_scheduler.dart';
import 'package:flutter_test/flutter_test.dart';

import 'collector_test.dart' as fixtures;
import 'helpers/migration_test_db.dart';

Future<SourceWithEndpoints> seedSource(
  SourceRepository repo, {
  required String name,
  required String domain,
  required String feedUrl,
}) => repo.create(
  name: name,
  baseDomain: domain,
  sourceType: 'rss',
  endpoints: [
    SourceEndpoint(
      endpointId: 'ep_${domain}_${DateTime.now().microsecondsSinceEpoch}',
      sourceId: '',
      endpointUrl: feedUrl,
      endpointType: 'rss',
      parserType: 'feed',
    ),
  ],
);

void main() {
  setUpAll(initTestFfi);

  test('订阅扩展字段独立保存，每套方案拥有独立预算与规则引用', () async {
    final db = await openMigratedTestDb();
    final sourceRepo = SourceRepository(db);
    final subRepo = SubscriptionRepository(db, sourceRepo);
    final source = await seedSource(
      sourceRepo,
      name: '共享来源',
      domain: 'shared.example.com',
      feedUrl: 'https://shared.example.com/feed.xml',
    );
    final a = await subRepo.create(
      name: 'AI 日报',
      sourceIds: [source.source.sourceId],
      collectionPolicyIds: ['pol_a'],
      editorialTemplateId: 'tpl_tech',
      schedule: 'daily',
    );
    final b = await subRepo.create(
      name: '安全情报',
      sourceIds: [source.source.sourceId],
    );
    expect(a.profile.collectionPolicyIds, ['pol_a']);
    expect(a.profile.editorialTemplateId, 'tpl_tech');
    expect(a.profile.schedule, 'daily');
    expect(b.profile.collectionPolicyIds, isEmpty);

    final budgetRepo = BudgetRepository(db);
    final budgetA = await budgetRepo.getOrCreate(a.profile.subscriptionId);
    final budgetB = await budgetRepo.getOrCreate(b.profile.subscriptionId);
    expect(budgetA.budgetId, isNot(budgetB.budgetId));
    expect(
      (await subRepo.getById(a.profile.subscriptionId))!
          .profile
          .resourceBudgetId,
      budgetA.budgetId,
    );
    expect(
      (await subRepo.getById(b.profile.subscriptionId))!
          .profile
          .resourceBudgetId,
      budgetB.budgetId,
    );

    // 创建/删除规则会同步方案引用字段；删除预算会清空引用。
    final policyRepo = PolicyRepository(db);
    final policy = await policyRepo.create(
      CollectionPolicy(
        subscriptionId: b.profile.subscriptionId,
        includeKeywords: ['安全'],
      ),
    );
    expect(
      (await subRepo.getById(b.profile.subscriptionId))!
          .profile
          .collectionPolicyIds,
      [policy.policyId],
    );
    final beforeVersion = (await subRepo.getById(b.profile.subscriptionId))!
        .profile
        .configVersion;
    await policyRepo.delete(policy.policyId);
    final afterDelete = (await subRepo.getById(b.profile.subscriptionId))!
        .profile;
    expect(afterDelete.collectionPolicyIds, isEmpty);
    expect(afterDelete.configVersion, greaterThan(beforeVersion));
    await budgetRepo.delete(budgetB.budgetId);
    expect(
      (await subRepo.getById(b.profile.subscriptionId))!
          .profile
          .resourceBudgetId,
      isNull,
    );
    await db.close();
  });

  test('单来源独立调度与暂停隔离：到点才执行，同槽不重复，暂停不影响其他订阅', () async {
    final db = await openMigratedTestDb();
    final sourceRepo = SourceRepository(db);
    final subRepo = SubscriptionRepository(db, sourceRepo);
    final scheduleRepo = ScheduleRepository(db);
    final src1 = await seedSource(
      sourceRepo,
      name: '来源一',
      domain: 'a.example.com',
      feedUrl: 'https://a.example.com/feed.xml',
    );
    final src2 = await seedSource(
      sourceRepo,
      name: '来源二',
      domain: 'b.example.com',
      feedUrl: 'https://b.example.com/feed.xml',
    );
    final subA = await subRepo.create(
      name: '订阅A',
      sourceIds: [src1.source.sourceId, src2.source.sourceId],
    );
    final subB = await subRepo.create(
      name: '订阅B',
      sourceIds: [src2.source.sourceId],
    );
    await scheduleRepo.upsert(
      SubscriptionSchedule(
        subscriptionId: subA.profile.subscriptionId,
        frequency: ScheduleFrequency.daily,
        minuteOfDay: 9 * 60,
      ),
    );
    final source1Schedule = await scheduleRepo.upsert(
      SubscriptionSchedule(
        subscriptionId: subA.profile.subscriptionId,
        sourceId: src1.source.sourceId,
        frequency: ScheduleFrequency.daily,
        minuteOfDay: 9 * 60,
        enabled: false,
      ),
    );
    // 2026-12-21 为周一
    await scheduleRepo.upsert(
      SubscriptionSchedule(
        subscriptionId: subB.profile.subscriptionId,
        sourceId: src2.source.sourceId,
        frequency: ScheduleFrequency.weekly,
        weekday: 1,
        minuteOfDay: 9 * 60,
      ),
    );
    final contexts = <ScheduleExecutionContext>[];
    final scheduler = SubscriptionScheduler(
      schedules: scheduleRepo,
      subscriptions: subRepo,
      runner: (ctx) async {
        contexts.add(ctx);
        return const ScheduleExecutionResult(status: TaskRunStatus.completed);
      },
    );

    expect(await scheduler.runDue(DateTime(2026, 12, 21, 8, 59)), isEmpty);
    final monday = await scheduler.runDue(DateTime(2026, 12, 21, 9, 0));
    expect(monday, hasLength(2));
    expect(contexts.map((c) => (c.subscriptionId, c.sourceId)).toSet(), {
      (subA.profile.subscriptionId, null),
      (subB.profile.subscriptionId, src2.source.sourceId),
    });
    // 同一时间槽重复检查不会再次执行
    expect(await scheduler.runDue(DateTime(2026, 12, 21, 9, 5)), isEmpty);

    // 启用 A 的单来源调度；暂停订阅 B 后，次日只有 A 执行
    await scheduleRepo.setEnabled(source1Schedule.scheduleId, true);
    await subRepo.setEnabled(subB.profile.subscriptionId, false);
    contexts.clear();
    final tuesday = await scheduler.runDue(DateTime(2026, 12, 22, 9, 0));
    expect(tuesday, hasLength(2));
    expect(
      contexts.every((c) => c.subscriptionId == subA.profile.subscriptionId),
      isTrue,
    );
    expect(contexts.map((c) => c.sourceId).toSet(), {
      null,
      src1.source.sourceId,
    });

    // 恢复 B 后再到下周一时间才执行（每周时间槽不同）
    await subRepo.setEnabled(subB.profile.subscriptionId, true);
    expect(await scheduler.runDue(DateTime(2026, 12, 22, 9, 10)), isEmpty);
    final nextMonday = await scheduler.runDue(DateTime(2026, 12, 28, 9, 0));
    expect(
      nextMonday.any((r) => r.subscriptionId == subB.profile.subscriptionId),
      isTrue,
    );
    await db.close();
  });

  test('仅 WiFi 调度在移动网络下跳过且不占用时间槽，切换 WiFi 后补执行一次', () async {
    final db = await openMigratedTestDb();
    final sourceRepo = SourceRepository(db);
    final subRepo = SubscriptionRepository(db, sourceRepo);
    final scheduleRepo = ScheduleRepository(db);
    final source = await seedSource(
      sourceRepo,
      name: '来源',
      domain: 'wifi.example.com',
      feedUrl: 'https://wifi.example.com/feed.xml',
    );
    final sub = await subRepo.create(
      name: 'WiFi订阅',
      sourceIds: [source.source.sourceId],
    );
    await scheduleRepo.upsert(
      SubscriptionSchedule(
        subscriptionId: sub.profile.subscriptionId,
        frequency: ScheduleFrequency.daily,
        minuteOfDay: 9 * 60,
        networkRequirement: NetworkRequirement.wifi,
      ),
    );
    final contexts = <ScheduleExecutionContext>[];
    final scheduler = SubscriptionScheduler(
      schedules: scheduleRepo,
      subscriptions: subRepo,
      runner: (ctx) async {
        contexts.add(ctx);
        return const ScheduleExecutionResult(status: TaskRunStatus.completed);
      },
    );
    expect(
      await scheduler.runDue(
        DateTime(2026, 12, 21, 9, 0),
        network: NetworkCondition.mobile,
      ),
      isEmpty,
    );
    expect(contexts, isEmpty);
    final ran = await scheduler.runDue(
      DateTime(2026, 12, 21, 10, 0),
      network: NetworkCondition.wifi,
    );
    expect(ran, hasLength(1));
    expect(contexts, hasLength(1));
    // 手动执行不受网络限制与调度时间限制
    final manual = await scheduler.runNow(
      sub.profile.subscriptionId,
      now: DateTime(2026, 12, 22, 3, 0),
    );
    expect(manual.trigger, TaskRunTrigger.manual);
    expect(contexts, hasLength(2));
    await db.close();
  });

  test('手动执行覆盖当前时间槽的自动调度，且与定时任务串行不竞争', () async {
    final db = await openMigratedTestDb();
    final sourceRepo = SourceRepository(db);
    final subRepo = SubscriptionRepository(db, sourceRepo);
    final scheduleRepo = ScheduleRepository(db);
    final source = await seedSource(
      sourceRepo,
      name: '来源',
      domain: 'manual.example.com',
      feedUrl: 'https://manual.example.com/feed.xml',
    );
    final sub = await subRepo.create(
      name: '手动订阅',
      sourceIds: [source.source.sourceId],
    );
    await scheduleRepo.upsert(
      SubscriptionSchedule(
        subscriptionId: sub.profile.subscriptionId,
        frequency: ScheduleFrequency.daily,
        minuteOfDay: 9 * 60,
      ),
    );
    final contexts = <ScheduleExecutionContext>[];
    final scheduler = SubscriptionScheduler(
      schedules: scheduleRepo,
      subscriptions: subRepo,
      runner: (ctx) async {
        contexts.add(ctx);
        return const ScheduleExecutionResult(status: TaskRunStatus.completed);
      },
    );
    final manual = await scheduler.runNow(
      sub.profile.subscriptionId,
      now: DateTime(2026, 12, 21, 8, 0),
    );
    expect(manual.status, TaskRunStatus.completed);
    expect(manual.trigger, TaskRunTrigger.manual);
    expect(manual.scheduledSlot, isEmpty);
    // 同一天 09:00 的自动调度被手动执行覆盖
    expect(await scheduler.runDue(DateTime(2026, 12, 21, 9, 0)), isEmpty);
    // 次日自动调度照常执行
    final nextDay = await scheduler.runDue(DateTime(2026, 12, 22, 9, 0));
    expect(nextDay, hasLength(1));
    expect(contexts.map((c) => c.trigger).toList(), [
      TaskRunTrigger.manual,
      TaskRunTrigger.scheduled,
    ]);

    // 同一订阅上同时触发的定时与手动任务串行执行，不产生并发重叠
    var active = 0;
    var maxActive = 0;
    await subRepo.setEnabled(sub.profile.subscriptionId, false);
    final sub2 = await subRepo.create(
      name: '并发订阅',
      sourceIds: [source.source.sourceId],
    );
    await scheduleRepo.upsert(
      SubscriptionSchedule(
        subscriptionId: sub2.profile.subscriptionId,
        frequency: ScheduleFrequency.daily,
        minuteOfDay: 9 * 60,
      ),
    );
    final concurrentScheduler = SubscriptionScheduler(
      schedules: scheduleRepo,
      subscriptions: subRepo,
      runner: (ctx) async {
        active++;
        if (active > maxActive) maxActive = active;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        active--;
        return const ScheduleExecutionResult(status: TaskRunStatus.completed);
      },
    );
    final at = DateTime(2026, 12, 23, 9, 0);
    await Future.wait([
      concurrentScheduler.runDue(at),
      concurrentScheduler.runNow(sub2.profile.subscriptionId, now: at),
    ]);
    expect(maxActive, 1);
    await db.close();
  });

  test('单来源手动执行只覆盖该来源调度，不阻止整个订阅的自动调度', () async {
    final db = await openMigratedTestDb();
    final sourceRepo = SourceRepository(db);
    final subRepo = SubscriptionRepository(db, sourceRepo);
    final scheduleRepo = ScheduleRepository(db);
    final src1 = await seedSource(
      sourceRepo,
      name: '来源一',
      domain: 'scope1.example.com',
      feedUrl: 'https://scope1.example.com/feed.xml',
    );
    final src2 = await seedSource(
      sourceRepo,
      name: '来源二',
      domain: 'scope2.example.com',
      feedUrl: 'https://scope2.example.com/feed.xml',
    );
    final sub = await subRepo.create(
      name: '范围订阅',
      sourceIds: [src1.source.sourceId, src2.source.sourceId],
    );
    await scheduleRepo.upsert(
      SubscriptionSchedule(
        subscriptionId: sub.profile.subscriptionId,
        frequency: ScheduleFrequency.daily,
        minuteOfDay: 9 * 60,
      ),
    );
    await scheduleRepo.upsert(
      SubscriptionSchedule(
        subscriptionId: sub.profile.subscriptionId,
        sourceId: src1.source.sourceId,
        frequency: ScheduleFrequency.daily,
        minuteOfDay: 9 * 60,
      ),
    );
    final contexts = <ScheduleExecutionContext>[];
    final scheduler = SubscriptionScheduler(
      schedules: scheduleRepo,
      subscriptions: subRepo,
      runner: (ctx) async {
        contexts.add(ctx);
        return const ScheduleExecutionResult(status: TaskRunStatus.completed);
      },
    );
    final manual = await scheduler.runNow(
      sub.profile.subscriptionId,
      sourceId: src1.source.sourceId,
      now: DateTime(2026, 12, 21, 8, 0),
    );
    expect(manual.status, TaskRunStatus.completed);
    expect(contexts.single.sourceId, src1.source.sourceId);
    contexts.clear();

    // 只覆盖“来源一”独立调度；“全部来源”的订阅级调度仍然自动执行一次。
    final due = await scheduler.runDue(DateTime(2026, 12, 21, 9, 0));
    expect(due, hasLength(1));
    expect(due.single.sourceId, isNull);
    expect(contexts.single.sourceId, isNull);
    expect(await scheduler.runDue(DateTime(2026, 12, 21, 9, 5)), isEmpty);
    await db.close();
  });

  test('手动执行取消同调度的待重试任务，之后不再自动重试', () async {
    final db = await openMigratedTestDb();
    final sourceRepo = SourceRepository(db);
    final subRepo = SubscriptionRepository(db, sourceRepo);
    final scheduleRepo = ScheduleRepository(db);
    final source = await seedSource(
      sourceRepo,
      name: '来源',
      domain: 'cancelretry.example.com',
      feedUrl: 'https://cancelretry.example.com/feed.xml',
    );
    final sub = await subRepo.create(
      name: '取消重试订阅',
      sourceIds: [source.source.sourceId],
    );
    await scheduleRepo.upsert(
      SubscriptionSchedule(
        subscriptionId: sub.profile.subscriptionId,
        frequency: ScheduleFrequency.daily,
        minuteOfDay: 9 * 60,
      ),
    );
    var attempts = 0;
    final scheduler = SubscriptionScheduler(
      schedules: scheduleRepo,
      subscriptions: subRepo,
      retryDelay: const Duration(minutes: 10),
      maxAttempts: 2,
      runner: (ctx) async {
        attempts++;
        if (attempts == 1) {
          return const ScheduleExecutionResult(
            status: TaskRunStatus.failed,
            error: '临时失败',
          );
        }
        return const ScheduleExecutionResult(status: TaskRunStatus.completed);
      },
    );
    final first = await scheduler.runDue(DateTime(2026, 12, 21, 9, 0));
    expect(first.single.status, TaskRunStatus.retryPending);

    final manual = await scheduler.runNow(
      sub.profile.subscriptionId,
      now: DateTime(2026, 12, 21, 9, 5),
    );
    expect(manual.status, TaskRunStatus.completed);
    final runs = await scheduleRepo.getRunsForSubscription(
      sub.profile.subscriptionId,
    );
    expect(runs.any((r) => r.status == TaskRunStatus.cancelled), isTrue);
    expect(await scheduler.runDue(DateTime(2026, 12, 21, 9, 10)), isEmpty);

    final nextDay = await scheduler.runDue(DateTime(2026, 12, 22, 9, 0));
    expect(nextDay.single.status, TaskRunStatus.completed);
    expect(attempts, 3);
    await db.close();
  });

  test('失败任务按延迟重试，成功后结束；超过最大次数标记失败', () async {
    final db = await openMigratedTestDb();
    final sourceRepo = SourceRepository(db);
    final subRepo = SubscriptionRepository(db, sourceRepo);
    final scheduleRepo = ScheduleRepository(db);
    final source = await seedSource(
      sourceRepo,
      name: '来源',
      domain: 'retry.example.com',
      feedUrl: 'https://retry.example.com/feed.xml',
    );
    final sub = await subRepo.create(
      name: '重试订阅',
      sourceIds: [source.source.sourceId],
    );
    await scheduleRepo.upsert(
      SubscriptionSchedule(
        subscriptionId: sub.profile.subscriptionId,
        frequency: ScheduleFrequency.daily,
        minuteOfDay: 9 * 60,
      ),
    );
    var attempts = 0;
    final scheduler = SubscriptionScheduler(
      schedules: scheduleRepo,
      subscriptions: subRepo,
      retryDelay: const Duration(minutes: 10),
      maxAttempts: 2,
      runner: (ctx) async {
        attempts++;
        if (attempts == 1) {
          return const ScheduleExecutionResult(
            status: TaskRunStatus.failed,
            error: '网络超时',
          );
        }
        return const ScheduleExecutionResult(
          status: TaskRunStatus.completed,
          inserted: 3,
        );
      },
    );
    final first = await scheduler.runDue(DateTime(2026, 12, 21, 9, 0));
    expect(first.single.status, TaskRunStatus.retryPending);
    expect(first.single.attempts, 1);
    expect(first.single.nextRetryAt, DateTime(2026, 12, 21, 9, 10));
    expect(await scheduler.runDue(DateTime(2026, 12, 21, 9, 5)), isEmpty);
    final second = await scheduler.runDue(DateTime(2026, 12, 21, 9, 10));
    expect(second.single.status, TaskRunStatus.completed);
    expect(second.single.attempts, 2);
    expect(second.single.articlesInserted, 3);
    expect(attempts, 2);
    expect(await scheduler.runDue(DateTime(2026, 12, 21, 9, 30)), isEmpty);

    // 一直失败：达到最大次数后不再重试
    await subRepo.setEnabled(sub.profile.subscriptionId, false);
    final sub2 = await subRepo.create(
      name: '总失败订阅',
      sourceIds: [source.source.sourceId],
    );
    await scheduleRepo.upsert(
      SubscriptionSchedule(
        subscriptionId: sub2.profile.subscriptionId,
        frequency: ScheduleFrequency.daily,
        minuteOfDay: 9 * 60,
      ),
    );
    final failing = SubscriptionScheduler(
      schedules: scheduleRepo,
      subscriptions: subRepo,
      retryDelay: const Duration(minutes: 10),
      maxAttempts: 2,
      runner: (ctx) async => const ScheduleExecutionResult(
        status: TaskRunStatus.failed,
        error: '持续失败',
      ),
    );
    final fail1 = await failing.runDue(DateTime(2026, 12, 22, 9, 0));
    expect(fail1.single.status, TaskRunStatus.retryPending);
    final fail2 = await failing.runDue(DateTime(2026, 12, 22, 9, 10));
    expect(fail2.single.status, TaskRunStatus.failed);
    expect(fail2.single.attempts, 2);
    expect(await failing.runDue(DateTime(2026, 12, 22, 9, 20)), isEmpty);
    await db.close();
  });

  test('共享信息源跨订阅复用同一原始文章，筛选规则与预算按订阅独立生效', () async {
    final db = await openMigratedTestDb();
    final sourceRepo = SourceRepository(db);
    final subRepo = SubscriptionRepository(db, sourceRepo);
    final policyRepo = PolicyRepository(db);
    final budgetRepo = BudgetRepository(db);
    final source = await seedSource(
      sourceRepo,
      name: '共享新闻',
      domain: 'news.example.com',
      feedUrl: 'https://news.example.com/feed.xml',
    );
    final subA = await subRepo.create(
      name: '只看网页正文',
      sourceIds: [source.source.sourceId],
    );
    final subB = await subRepo.create(
      name: '排除网页正文',
      sourceIds: [source.source.sourceId],
    );
    final subC = await subRepo.create(
      name: '与A相同规则',
      sourceIds: [source.source.sourceId],
    );
    await policyRepo.create(
      CollectionPolicy(
        subscriptionId: subA.profile.subscriptionId,
        includeKeywords: ['网页正文'],
      ),
    );
    await policyRepo.create(
      CollectionPolicy(
        subscriptionId: subB.profile.subscriptionId,
        excludeKeywords: ['网页正文'],
      ),
    );
    await policyRepo.create(
      CollectionPolicy(
        subscriptionId: subC.profile.subscriptionId,
        includeKeywords: ['网页正文'],
      ),
    );
    final fetcher = fixtures.FixtureFetcher({
      'https://news.example.com/feed.xml': fixtures.rssSample,
      'https://news.example.com/a/2': fixtures.articleHtml,
    });
    final scheduler = createSubscriptionScheduler(db, fetcher: fetcher);
    final now = DateTime.now();

    final runA = await scheduler.runNow(subA.profile.subscriptionId, now: now);
    final runB = await scheduler.runNow(subB.profile.subscriptionId, now: now);
    final runC = await scheduler.runNow(subC.profile.subscriptionId, now: now);
    expect(runA.articlesInserted, 1);
    expect(runB.articlesInserted, 1);
    expect(runC.articlesInserted, 0); // 与 A 命中同一文章，复用已有原始文章
    expect(await ArticleRepository(db).query(), hasLength(2));

    // 同一来源的同一文章关联不重复；共享来源删除前由两个订阅复用
    final links = await db.query('article_sources');
    expect(links, hasLength(2));
    final budgets = await budgetRepo.getAll();
    expect(budgets, hasLength(3));
    for (final sub in [subA, subB, subC]) {
      final budget = await budgetRepo.getOrCreate(sub.profile.subscriptionId);
      final usage = await budgetRepo.getDailyUsage(budget.budgetId, now);
      expect(usage['articles_collected'], 1, reason: sub.profile.name);
    }

    // 删除 C 不影响 A/B 的来源与预算
    await subRepo.delete(subC.profile.subscriptionId);
    expect(await sourceRepo.getById(source.source.sourceId), isNotNull);
    expect(
      (await subRepo.getById(subA.profile.subscriptionId))!.sources,
      hasLength(1),
    );
    await db.close();
  });
}

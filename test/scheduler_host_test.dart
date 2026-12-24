import 'package:daily_news/models/scheduled_task_run.dart';
import 'package:daily_news/models/source_endpoint.dart';
import 'package:daily_news/models/subscription_schedule.dart';
import 'package:daily_news/services/repositories/schedule_repository.dart';
import 'package:daily_news/services/repositories/source_repository.dart';
import 'package:daily_news/services/repositories/subscription_repository.dart';
import 'package:daily_news/services/scheduling/subscription_scheduler.dart';
import 'package:daily_news/widgets/scheduler_host.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/migration_test_db.dart';
import 'source_ui_test.dart' as p0 show pumpUi;

void main() {
  setUpAll(initTestFfi);

  testWidgets('SchedulerHost 自动触发到期任务，同一时间槽不会重复执行，销毁后停止', (tester) async {
    final fixed = DateTime(2026, 12, 24, 9, 0);
    final setup = await tester.runAsync(() async {
      final db = await openMigratedTestDb();
      final sourceRepo = SourceRepository(db);
      final subRepo = SubscriptionRepository(db, sourceRepo);
      final scheduleRepo = ScheduleRepository(db);
      final source = await sourceRepo.create(
        name: '定时来源',
        baseDomain: 'host.example.com',
        sourceType: 'rss',
        endpoints: [
          SourceEndpoint(
            endpointId: 'ep_host_scheduler',
            sourceId: '',
            endpointUrl: 'https://host.example.com/feed.xml',
            endpointType: 'rss',
            parserType: 'feed',
          ),
        ],
      );
      final sub = await subRepo.create(
        name: '自动调度订阅',
        sourceIds: [source.source.sourceId],
      );
      await scheduleRepo.upsert(
        SubscriptionSchedule(
          subscriptionId: sub.profile.subscriptionId,
          frequency: ScheduleFrequency.daily,
          minuteOfDay: 9 * 60,
        ),
      );
      return (db, subRepo, scheduleRepo);
    });
    final (db, subRepo, scheduleRepo) = setup!;
    addTearDown(() => tester.runAsync(db.close));

    var checks = 0;
    final scheduler = SubscriptionScheduler(
      schedules: scheduleRepo,
      subscriptions: subRepo,
      clock: () => fixed,
      runner: (ctx) async {
        checks++;
        return const ScheduleExecutionResult(
          status: TaskRunStatus.completed,
          inserted: 1,
        );
      },
    );

    await tester.pumpWidget(
      SchedulerHost(
        interval: const Duration(milliseconds: 20),
        clock: () => fixed,
        schedulerFactory: () async => scheduler,
        networkProvider: () async => NetworkCondition.wifi,
        child: const MaterialApp(home: Scaffold(body: Text('宿主'))),
      ),
    );
    await p0.pumpUi(tester);
    expect(checks, 1);

    // 持续多轮检查后同一时间槽仍只执行一次。
    await p0.pumpUi(tester);
    expect(checks, 1);

    // 卸载宿主后定时器取消，不再触发。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(checks, 1);
  });

  testWidgets('无网络时 SchedulerHost 跳过检查，不占用调度时间槽', (tester) async {
    final fixed = DateTime(2026, 12, 24, 9, 0);
    final setup = await tester.runAsync(() async {
      final db = await openMigratedTestDb();
      final sourceRepo = SourceRepository(db);
      final subRepo = SubscriptionRepository(db, sourceRepo);
      final scheduleRepo = ScheduleRepository(db);
      final source = await sourceRepo.create(
        name: '离线来源',
        baseDomain: 'offline.example.com',
        sourceType: 'rss',
        endpoints: [
          SourceEndpoint(
            endpointId: 'ep_offline_scheduler',
            sourceId: '',
            endpointUrl: 'https://offline.example.com/feed.xml',
            endpointType: 'rss',
            parserType: 'feed',
          ),
        ],
      );
      final sub = await subRepo.create(
        name: '离线订阅',
        sourceIds: [source.source.sourceId],
      );
      await scheduleRepo.upsert(
        SubscriptionSchedule(
          subscriptionId: sub.profile.subscriptionId,
          frequency: ScheduleFrequency.daily,
          minuteOfDay: 9 * 60,
        ),
      );
      return (db, subRepo, scheduleRepo);
    });
    final (db, subRepo, scheduleRepo) = setup!;
    addTearDown(() => tester.runAsync(db.close));

    var checks = 0;
    var online = false;
    final scheduler = SubscriptionScheduler(
      schedules: scheduleRepo,
      subscriptions: subRepo,
      clock: () => fixed,
      runner: (ctx) async {
        checks++;
        return const ScheduleExecutionResult(status: TaskRunStatus.completed);
      },
    );

    await tester.pumpWidget(
      SchedulerHost(
        interval: const Duration(milliseconds: 20),
        clock: () => fixed,
        schedulerFactory: () async => scheduler,
        networkProvider: () async =>
            online ? NetworkCondition.wifi : NetworkCondition.none,
        child: const SizedBox.shrink(),
      ),
    );
    await p0.pumpUi(tester);
    expect(checks, 0);

    online = true;
    await p0.pumpUi(tester);
    expect(checks, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

import 'package:daily_news/models/scheduled_task_run.dart';
import 'package:daily_news/models/source_endpoint.dart';
import 'package:daily_news/providers/source_state.dart';
import 'package:daily_news/providers/subscription_state.dart';
import 'package:daily_news/screens/subscription_management_screen.dart';
import 'package:daily_news/services/repositories/schedule_repository.dart';
import 'package:daily_news/services/repositories/source_repository.dart';
import 'package:daily_news/services/repositories/subscription_repository.dart';
import 'package:daily_news/services/scheduling/subscription_scheduler.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'helpers/migration_test_db.dart';
import 'source_ui_test.dart' as p0 show pumpUi;

void main() {
  setUpAll(initTestFfi);

  testWidgets('订阅支持手动立即执行，并可配置/暂停定时调度', (tester) async {
    final setup = await tester.runAsync(() async {
      final db = await openMigratedTestDb();
      final sourceRepo = SourceRepository(db);
      final subRepo = SubscriptionRepository(db, sourceRepo);
      final scheduleRepo = ScheduleRepository(db);
      final source = await sourceRepo.create(
        name: '测试来源',
        baseDomain: 'sched.example',
        sourceType: 'rss',
        endpoints: [
          SourceEndpoint(
            endpointId: 'ep_sched_ui',
            sourceId: '',
            endpointUrl: 'https://sched.example/feed.xml',
            endpointType: 'rss',
            parserType: 'feed',
          ),
        ],
      );
      await subRepo.create(name: '测试订阅', sourceIds: [source.source.sourceId]);
      return (db, sourceRepo, subRepo, scheduleRepo);
    });
    final (db, sourceRepo, subRepo, scheduleRepo) = setup!;
    addTearDown(() => tester.runAsync(db.close));

    final scheduler = SubscriptionScheduler(
      schedules: scheduleRepo,
      subscriptions: subRepo,
      runner: (ctx) async => const ScheduleExecutionResult(
        status: TaskRunStatus.completed,
        inserted: 2,
      ),
    );

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) => SourceState(repository: sourceRepo),
          ),
          ChangeNotifierProvider(
            create: (_) => SubscriptionState(repository: subRepo),
          ),
        ],
        child: MaterialApp(
          home: SubscriptionManagementScreen(
            scheduleRepository: scheduleRepo,
            scheduler: scheduler,
          ),
        ),
      ),
    );
    await p0.pumpUi(tester);

    // 手动立即执行
    await tester.tap(find.byTooltip('订阅操作'));
    await p0.pumpUi(tester);
    await tester.tap(find.text('立即执行'));
    await p0.pumpUi(tester);
    expect(find.textContaining('手动执行：已完成'), findsOneWidget);
    expect(find.textContaining('新增 2 篇'), findsOneWidget);

    // 打开定时调度配置页
    await tester.tap(find.byTooltip('订阅操作'));
    await p0.pumpUi(tester);
    await tester.tap(find.text('定时调度'));
    await p0.pumpUi(tester);
    expect(find.textContaining('定时调度 · 测试订阅'), findsOneWidget);
    expect(find.text('调度范围'), findsOneWidget);

    // 编辑“全部来源”的调度时间为 09:30 并保存
    await tester.tap(find.byTooltip('编辑调度').first);
    await p0.pumpUi(tester);
    await tester.enterText(find.widgetWithText(TextField, '08:00'), '09:30');
    await tester.tap(find.text('保存'));
    await p0.pumpUi(tester);
    expect(find.textContaining('每日 09:30'), findsOneWidget);

    // 暂停该调度
    await tester.tap(find.byType(Switch).first);
    await p0.pumpUi(tester);
    expect(find.textContaining('已暂停'), findsOneWidget);

    // 最近执行列表应包含刚才手动触发的记录
    expect(find.textContaining('手动 · 已完成'), findsOneWidget);
  });
}

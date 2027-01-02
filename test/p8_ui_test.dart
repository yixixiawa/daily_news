import 'package:daily_news/providers/agent_task_state.dart';
import 'package:daily_news/providers/data_management_state.dart';
import 'package:daily_news/providers/observability_state.dart';
import 'package:daily_news/providers/subscription_state.dart';
import 'package:daily_news/providers/subscription_upgrade_state.dart';
import 'package:daily_news/screens/diagnostics/observability_screen.dart';
import 'package:daily_news/screens/settings/agent_config_screen.dart';
import 'package:daily_news/screens/settings/data_management_screen.dart';
import 'package:daily_news/screens/settings/subscription_upgrade_screen.dart';
import 'package:daily_news/services/maintenance/data_maintenance_service.dart';
import 'package:daily_news/services/observability/task_observability_service.dart';
import 'package:daily_news/services/repositories/source_repository.dart';
import 'package:daily_news/services/repositories/subscription_repository.dart';
import 'package:daily_news/services/repositories/subscription_upgrade_repository.dart';
import 'package:daily_news/services/task/task_orchestrator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import 'helpers/migration_test_db.dart';

Future<void> pumpUi(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUpAll(initTestFfi);

  late Database db;
  late SubscriptionUpgradeState upgrade;
  late SubscriptionState subscriptionState;

  setUp(() async {
    db = await openMigratedTestDb();
    const ts = '2026-12-25T12:00:00.000Z';
    await db.insert('subscription_profiles', {
      'subscription_id': 'sub_ui',
      'name': 'UI 订阅',
      'created_at': ts,
      'updated_at': ts,
    });
    await db.insert('news_categories', {
      'category_id': 'cat_ui',
      'slug': 'ui-cat',
      'name': 'UI 分类',
      'origin': 'system',
      'is_active': 1,
      'created_at': ts,
      'updated_at': ts,
    });
    // sqflite_common_ffi 的查询必须在 testWidgets 之外 await，避免 fake async 死锁。
    upgrade = SubscriptionUpgradeState(
      repository: SubscriptionUpgradeRepository(db),
      database: Future.value(db),
    );
    await upgrade.load('sub_ui');
    subscriptionState = SubscriptionState(
      repository: SubscriptionRepository(db, SourceRepository(db)),
    );
    await subscriptionState.load();
  });

  tearDown(() async {
    await db.close();
  });

  testWidgets('Agent 配置页展示硬上限并支持保存', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final state = AgentTaskState(
      orchestrator: createTaskOrchestrator(handlers: const {}),
      database: Future.value(db),
    );
    await tester.pumpWidget(
      ChangeNotifierProvider<AgentTaskState>.value(
        value: state,
        child: const MaterialApp(home: AgentConfigScreen()),
      ),
    );
    await pumpUi(tester);
    expect(find.text('Agent 配置'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.textContaining('批次成本上限'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.textContaining('批次成本上限'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('保存配置'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('保存配置'), findsOneWidget);
    await tester.tap(find.text('保存配置'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await pumpUi(tester);
    expect(find.textContaining('Agent 配置已保存'), findsOneWidget);
  });

  testWidgets('运行诊断与数据管理页可展示指标和清理预览', (tester) async {
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<ObservabilityState>.value(
            value: ObservabilityState(
                service: TaskObservabilityService(db)),
          ),
          ChangeNotifierProvider<DataManagementState>.value(
            value: DataManagementState(
                service: DataMaintenanceService(db)),
          ),
        ],
        child: const MaterialApp(home: ObservabilityScreen()),
      ),
    );
    await pumpUi(tester);
    expect(find.text('运行诊断'), findsOneWidget);
    expect(find.textContaining('搜索 API 调用'), findsOneWidget);

    await tester.pumpWidget(
      ChangeNotifierProvider<DataManagementState>.value(
        value: DataManagementState(service: DataMaintenanceService(db)),
        child: const MaterialApp(home: DataManagementScreen()),
      ),
    );
    await pumpUi(tester);
    expect(find.text('数据管理'), findsOneWidget);
    expect(find.textContaining('合计可清理'), findsOneWidget);
    expect(find.text('执行清理'), findsOneWidget);
  });

  testWidgets('分类订阅页展示订阅与分类选项', (tester) async {
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<SubscriptionState>.value(
              value: subscriptionState),
          ChangeNotifierProvider<SubscriptionUpgradeState>.value(value: upgrade),
        ],
        child: MaterialApp(
          home: SubscriptionUpgradeScreen(autoLoadSubscriptions: false),
        ),
      ),
    );
    await pumpUi(tester);
    expect(find.text('分类订阅与关注规则'), findsOneWidget);
    expect(find.text('关注分类'), findsOneWidget);
    expect(find.text('UI 分类'), findsOneWidget);
  });
}

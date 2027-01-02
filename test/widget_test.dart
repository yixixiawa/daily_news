//  smoke 测试：验证 App 能正常构建并渲染引导页/主界面
import 'package:daily_news/app/app_dependencies.dart';
import 'package:daily_news/main.dart';
import 'package:daily_news/models/agent/agent_config.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import 'helpers/migration_test_db.dart';

void main() {
  setUpAll(initTestFfi);

  late Database db;
  late AppDependencies deps;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = await openMigratedTestDb();
    deps = await AppDependencies.initialize(
      database: db,
      agentConfig: AgentConfig.defaults,
      recoverOnStart: false,
    );
  });

  tearDown(() async {
    deps.dispose();
    await db.close();
  });

  testWidgets('App 启动冒烟测试', (tester) async {
    await tester.pumpWidget(DailyNewsApp(dependencies: deps));
    // 引导页或主界面至少渲染出一个 Scaffold
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(Scaffold), findsWidgets);
  });
}

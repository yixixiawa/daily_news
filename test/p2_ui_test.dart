import 'package:daily_news/providers/source_state.dart';
import 'package:daily_news/providers/subscription_state.dart';
import 'package:daily_news/screens/subscription_management_screen.dart';
import 'package:daily_news/services/repositories/budget_repository.dart';
import 'package:daily_news/services/repositories/policy_repository.dart';
import 'package:daily_news/services/repositories/source_repository.dart';
import 'package:daily_news/services/repositories/subscription_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'helpers/migration_test_db.dart';
import 'source_ui_test.dart' as p0 show pumpUi;

void main() {
  setUpAll(initTestFfi);

  testWidgets('可从订阅菜单打开采集规则与资源预算并保存', (tester) async {
    late SourceRepository sources;
    late SubscriptionRepository subs;
    final setup = await tester.runAsync(() async {
      final db = await openMigratedTestDb();
      final sourceRepo = SourceRepository(db);
      final subRepo = SubscriptionRepository(db, sourceRepo);
      await sourceRepo.create(
        name: '测试来源',
        baseDomain: 'a.example',
        sourceType: 'rss',
      );
      await subRepo.create(name: '测试订阅', sourceIds: []);
      return (
        db,
        sourceRepo,
        subRepo,
        PolicyRepository(db),
        BudgetRepository(db),
      );
    });
    final (db, sourceRepo, subRepo, policyRepo, budgetRepo) = setup!;
    addTearDown(() => tester.runAsync(db.close));
    sources = sourceRepo;
    subs = subRepo;

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(
            create: (_) => SourceState(repository: sources),
          ),
          ChangeNotifierProvider(
            create: (_) => SubscriptionState(repository: subs),
          ),
        ],
        child: MaterialApp(
          home: SubscriptionManagementScreen(
            policyRepository: policyRepo,
            budgetRepository: budgetRepo,
          ),
        ),
      ),
    );
    await p0.pumpUi(tester);

    await tester.tap(find.byTooltip('订阅操作'));
    await p0.pumpUi(tester);
    await tester.tap(find.text('采集规则'));
    await p0.pumpUi(tester);
    expect(find.textContaining('采集规则'), findsWidgets);

    await tester.tap(find.byType(FloatingActionButton));
    await p0.pumpUi(tester);
    await tester.enterText(
      tester.byHintText('例：获取最近24小时内有关Agent开发的内容'),
      '获取最近24小时内有关Agent开发的内容。排除营销软文。',
    );
    await tester.tap(find.text('解析为规则草稿'));
    await p0.pumpUi(tester);
    expect(find.textContaining('时间窗口：最近 24 小时'), findsOneWidget);
    await tester.tap(find.text('保存规则'));
    await p0.pumpUi(tester);
    expect(find.textContaining('排除：营销软文'), findsOneWidget);

    await tester.pageBack();
    await p0.pumpUi(tester);
    await tester.tap(find.byTooltip('订阅操作'));
    await p0.pumpUi(tester);
    await tester.tap(find.text('资源预算'));
    await p0.pumpUi(tester);
    expect(find.text('A · 单来源限制'), findsOneWidget);
    final scrollable = find.byWidgetPredicate(
      (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
    );
    await tester.scrollUntilVisible(
      find.text('C · AI 编译限制'),
      300,
      scrollable: scrollable,
    );
    await p0.pumpUi(tester);
    expect(find.text('C · AI 编译限制'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('保存预算'),
      300,
      scrollable: scrollable,
    );
    await p0.pumpUi(tester);
    await tester.tap(find.text('保存预算'));
    await p0.pumpUi(tester);
    expect(find.textContaining('预算已保存'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('今日预算执行（计划量 / 实际量 / 剩余量）'),
      -300,
      scrollable: scrollable,
    );
    await p0.pumpUi(tester);
    expect(find.textContaining('每日文章（篇）：计划 300 · 实际'), findsOneWidget);
    expect(find.textContaining('剩余'), findsWidgets);
  });
}

extension _HintFinder on WidgetTester {
  Finder byHintText(String hint) => find.byWidgetPredicate(
    (w) =>
        w is TextField && (w.decoration?.hintText?.startsWith(hint) ?? false),
  );
}

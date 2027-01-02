import 'package:daily_news/models/daily_report.dart';
import 'package:daily_news/providers/app_state.dart';
import 'package:daily_news/screens/home_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

void main() {
  testWidgets('宽屏首页双栏布局不触发 intrinsic viewport 异常', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 600);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final state = AppState();
    state.todayReport = DailyReport(
      reportDate: '2026-12-23',
      title: '测试日报',
      summary: '用于验证宽屏双栏布局。',
      content: '## 科技\n\n- **测试条目**：这是一条测试内容。',
      keywords: const ['测试'],
    );
    state.todayItems = [];

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: state,
        child: const MaterialApp(home: HomeScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    // 新版首页首屏为 Hero + 我的订阅 + 最新资讯，日报卡片位于下方
    expect(find.text('我的订阅'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('测试日报'),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('测试日报'), findsOneWidget);
    // 宽屏下完整正文与卡片区同时存在。
    expect(find.byType(SingleChildScrollView), findsWidgets);
  });

  testWidgets('窄屏首页保持单栏且无布局异常', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final state = AppState();
    state.todayReport = DailyReport(
      reportDate: '2026-12-23',
      title: '测试日报',
      summary: '用于验证窄屏单栏布局。',
      content: '## 科技\n\n- **测试条目**：这是一条测试内容。',
    );

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: state,
        child: const MaterialApp(home: HomeScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('我的订阅'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('测试日报'),
      400,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('测试日报'), findsOneWidget);
  });
}

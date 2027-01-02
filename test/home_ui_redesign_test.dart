import 'package:daily_news/core/app_style.dart';
import 'package:daily_news/models/daily_report.dart';
import 'package:daily_news/models/news_item.dart';
import 'package:daily_news/models/user_keyword.dart';
import 'package:daily_news/providers/app_state.dart';
import 'package:daily_news/screens/home_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

DailyReport _report() => DailyReport(
      reportDate: '2027-01-02',
      title: '今日测试日报',
      summary: '用于验证首页新版 UI。',
      content: '## 科技\n\n- **测试条目**：内容。',
      keywords: const ['科技'],
    );

NewsItem _item(String title, int index) => NewsItem(
      id: 'item_$index',
      category: '科技',
      title: title,
      summary: '摘要 $index',
      body: '正文 $index',
      index: index,
    );

void main() {
  testWidgets('新版首页首屏包含纯色 Banner、订阅条、资讯与底部 4 Tab',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final state = AppState()
      ..todayReport = _report()
      ..todayItems = [_item('国产操作系统持续完善', 0), _item('全球经济增长展望', 1)]
      ..keywords = [UserKeyword(keyword: '科技')];

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: state,
        child: const MaterialApp(home: HomeScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Daily News'), findsOneWidget);
    expect(find.text('在信息的海洋中\n找到你关心的世界'), findsOneWidget);
    expect(find.text('我的订阅'), findsOneWidget);
    expect(find.text('最新资讯'), findsOneWidget);
    expect(find.text('科技'), findsWidgets);

    // 底部 4 Tab
    for (final label in ['首页', '订阅', '发现', '我的']) {
      expect(find.text(label), findsOneWidget);
    }

    // Banner 使用纯色背景，无图片资源
    final banner = tester.widget<Container>(
      find.ancestor(
        of: find.text('在信息的海洋中\n找到你关心的世界'),
        matching: find.byType(Container),
      ),
    );
    final decoration = banner.decoration as BoxDecoration;
    expect(decoration.image, isNull);
    expect(decoration.color, AppStyle.bannerLight);
    expect(find.byType(Image), findsNothing);

    // 搜索过滤：输入「操作系统」后只保留匹配条目
    await tester.tap(find.byTooltip('搜索'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '操作系统');
    await tester.pumpAndSettle();
    expect(find.text('国产操作系统持续完善'), findsOneWidget);
    expect(find.text('全球经济增长展望'), findsNothing);
  });

  testWidgets('底部「我的」Tab 展示本地状态概览', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final state = AppState()
      ..todayReport = _report()
      ..todayItems = [_item('测试条目', 0)]
      ..keywords = [UserKeyword(keyword: '科技')];

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: state,
        child: const MaterialApp(home: HomeScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('我的').last);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('本地数据 · 离线可用'), findsOneWidget);
    expect(find.text('今日条目'), findsOneWidget);
    expect(find.text('关注关键词'), findsOneWidget);
  });
}

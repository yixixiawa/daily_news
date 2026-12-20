//  smoke 测试：验证 App 能正常构建并渲染引导页/主界面
import 'package:daily_news/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('App 启动冒烟测试', (WidgetTester tester) async {
    await tester.pumpWidget(const DailyNewsApp());
    // 引导页或主界面至少渲染出一个 Scaffold
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(Scaffold), findsWidgets);
  });
}

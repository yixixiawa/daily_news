import 'package:daily_news/models/editorial_run.dart';
import 'package:daily_news/models/editorial_template.dart';
import 'package:daily_news/providers/editorial_state.dart';
import 'package:daily_news/screens/editorial_template_screen.dart';
import 'package:daily_news/services/repositories/editorial_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/migration_test_db.dart';
import 'source_ui_test.dart' as p0 show pumpUi;

void main() {
  setUpAll(initTestFfi);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('编译模板页：展示默认模板、切换当前模板、新建自定义模板', (tester) async {
    // 模板卡片 + 运行记录较长，放大测试视口让整页一次性构建
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final setup = await tester.runAsync(() async {
      final db = await openMigratedTestDb();
      final repo = EditorialRepository(db);
      await repo.ensureDefaults();
      await repo.insertRun(
        EditorialRun(
          runId: 'run_ui',
          templateId: EditorialTemplate.newsBriefTemplateId,
          model: 'deepseek-chat',
          status: EditorialRunStatus.completed,
          articleCount: 1,
          outputCount: 1,
          inputTokens: 120,
          outputTokens: 40,
          itemTrace: const [
            {
              'title': 'GPT-5 发布',
              'article_ids': ['art_ui_1'],
              'source_urls': ['https://news.example.com/a/1'],
              'claim_type': 'fact',
              'confidence': 'high',
            },
          ],
          warnings: const ['命中本地编译缓存，未调用模型'],
          reportDate: '2026-12-24',
        ),
      );
      final state = EditorialState(repository: repo);
      return (db, state);
    });
    final (db, state) = setup!;
    addTearDown(() => tester.runAsync(db.close));

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: state,
        child: const MaterialApp(home: EditorialTemplateScreen()),
      ),
    );
    await p0.pumpUi(tester);

    expect(find.text('新闻简报'), findsOneWidget);
    expect(find.text('时间线'), findsOneWidget);
    expect(find.text('安全情报'), findsOneWidget);
    expect(find.text('自定义模板'), findsOneWidget);
    expect(find.text('最近编译记录'), findsOneWidget);
    expect(find.textContaining('输出 1 条'), findsOneWidget);

    // 切换当前模板：选择「时间线」
    await tester.tap(find.byTooltip('模板操作').at(1));
    await p0.pumpUi(tester);
    await tester.tap(find.text('设为当前模板'));
    await p0.pumpUi(tester);
    expect(state.activeTemplateId, EditorialTemplate.timelineTemplateId);

    // 查看编译记录与来源追溯
    await tester.tap(find.textContaining('输出 1 条'));
    await p0.pumpUi(tester);
    expect(find.textContaining('来源追溯'), findsOneWidget);
    expect(find.textContaining('art_ui_1'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await p0.pumpUi(tester);

    // 新建自定义模板
    await tester.tap(find.text('新建自定义模板'));
    await p0.pumpUi(tester);
    await tester.enterText(find.byType(TextFormField).at(0), '我的极简模板');
    await tester.enterText(find.byType(TextFormField).at(2), '只保留最重要的两条');
    await tester.enterText(find.byType(TextFormField).at(3), '2');
    await tester.enterText(find.byType(TextFormField).at(4), '800');
    await tester.tap(find.text('保存'));
    await p0.pumpUi(tester);

    expect(find.text('我的极简模板'), findsOneWidget);
    expect(
      state.templates.any((t) => t.name == '我的极简模板' && !t.isBuiltin),
      isTrue,
    );
    final created = state.templates.firstWhere((t) => t.name == '我的极简模板');
    expect(created.maxOutputItems, 2);
    expect(created.maxOutputTokens, 800);
    expect(created.systemPrompt, '只保留最重要的两条');
  });
}

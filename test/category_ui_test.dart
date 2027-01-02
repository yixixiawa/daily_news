import 'package:daily_news/providers/category_state.dart';
import 'package:daily_news/screens/categories/category_screen.dart';
import 'package:daily_news/services/repositories/category_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite/sqflite.dart';

import 'helpers/migration_test_db.dart';

Future<void> pumpUi(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUpAll(initTestFfi);

  late Database db;
  late CategoryRepository repo;
  late CategoryState state;

  setUp(() async {
    // sqflite_common_ffi 必须在 testWidgets 之外打开，避免与测试绑定隔离冲突。
    db = await openMigratedTestDb();
    repo = CategoryRepository(db);
    await repo.ensureBuiltins();
    state = CategoryState(repository: repo);
    await state.load();
  });

  tearDown(() async {
    await db.close();
  });

  testWidgets('分类管理页显示分类树，可新增分类并筛选文章', (tester) async {
    await tester.pumpWidget(
      ChangeNotifierProvider<CategoryState>.value(
        value: state,
        child: const MaterialApp(home: CategoryScreen()),
      ),
    );
    await pumpUi(tester);
    expect(find.text('分类管理'), findsOneWidget);
    expect(find.textContaining('科技与互联网'), findsWidgets);

    final created = await tester.runAsync(
      () => state.createCategory(
        name: '自定义测试主题',
        slug: 'custom_test_topic',
        parentId: 'cat_tech',
      ),
    );
    await pumpUi(tester);
    expect(find.text('自定义测试主题'), findsWidgets);
    expect(state.categories.map((c) => c.categoryId), contains(created!.categoryId));

    await tester.runAsync(() => state.selectCategory('cat_tech_ai'));
    await pumpUi(tester);
    expect(state.selectedCategoryId, 'cat_tech_ai');
    await tester.scrollUntilVisible(
      find.textContaining('分类下文章'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await pumpUi(tester);
    expect(find.textContaining('分类下文章'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

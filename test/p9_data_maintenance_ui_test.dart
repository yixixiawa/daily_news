import 'package:daily_news/providers/data_management_state.dart';
import 'package:daily_news/screens/settings/data_management_screen.dart';
import 'package:daily_news/services/maintenance/data_maintenance_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite/sqflite.dart';

import 'helpers/migration_test_db.dart';

/// 与 p8_ui_test.dart 一致：FFI 查询必须在 testWidgets 之外完成，
/// 避免 FakeAsync 与真实 SQLite 异步互相等待导致假死锁。
Future<void> _pumpUi(WidgetTester tester) async {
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
  late String path;
  late DataManagementState state;
  late String backup;

  setUpAll(() async {
    path = await freshTempDbPath('p92_ui.db');
    db = await openMigratedTestDb(path: path);
    await db.insert('daily_reports', {
      'id': 1,
      'report_date': '2026-12-25',
      'title': '收藏日报',
      'is_favorite': 1,
      'created_at': '2020-01-01T00:00:00.000Z',
    });
    state = DataManagementState(
      service: DataMaintenanceService(db, preBackupSink: (_) async {}),
    );
    await state.refreshPreview();
    backup = await state.exportBackup();
  });

  tearDownAll(() async {
    await db.close();
    await databaseFactory.deleteDatabase(path);
  });

  test('Provider 明确区分合并导入与完整恢复语义', () async {
    final merge = await state.restoreFromJson(backup, mode: RestoreMode.merge);
    expect(merge.mode, RestoreMode.merge);
    expect(merge.deleted, 0);
    expect(state.status, contains('合并导入'));
    expect(state.status, contains('未删除任何现有数据'));

    final full = await state.restoreFromJson(backup, mode: RestoreMode.full);
    expect(full.mode, RestoreMode.full);
    expect(state.status, contains('完整恢复'));
    expect(state.status, contains('预备份'));
  });

  testWidgets('数据管理页展示 dry-run/受保护统计与合并/完整恢复语义', (tester) async {
    await tester.pumpWidget(
      ChangeNotifierProvider<DataManagementState>.value(
        value: state,
        child: const MaterialApp(home: DataManagementScreen()),
      ),
    );
    await _pumpUi(tester);

    expect(find.textContaining('dry-run 分类'), findsOneWidget);
    expect(find.textContaining('受保护不清理：日报 1'), findsOneWidget);
    expect(find.text('合并导入（保留旧数据）'), findsOneWidget);
    expect(find.text('完整恢复（覆盖并预备份）'), findsOneWidget);
    expect(find.textContaining('上次恢复：完整恢复'), findsOneWidget);
  });
}

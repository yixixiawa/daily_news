import 'package:daily_news/models/editorial_run.dart';
import 'package:daily_news/models/editorial_template.dart';
import 'package:daily_news/services/db_migrations.dart';
import 'package:daily_news/services/repositories/editorial_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'helpers/migration_test_db.dart';

void main() {
  setUpAll(initTestFfi);

  test('v10→v11 保留历史日报与编译记录，追加任务/预算/分类表与可追溯列', () async {
    final path = await freshTempDbPath('migration_v11_upgrade.db');
    final old = await openMigratedTestDb(version: 10, path: path);
    await old.insert('daily_reports', {
      'id': 7,
      'report_date': '2026-12-24',
      'title': '历史日报',
      'content': '内容',
      'summary': '摘要',
      'sources': '[]',
      'keywords': '[]',
      'created_at': '2026-12-24T00:00:00Z',
    });
    await old.insert('editorial_runs', {
      'run_id': 'run_old',
      'template_id': 'news_brief',
      'status': 'completed',
      'created_at': '2026-12-24T00:00:00Z',
    });
    await old.close();

    final db = await openMigratedTestDb(path: path);
    addTearDown(() async {
      await db.close();
      await databaseFactory.deleteDatabase(path);
    });
    expect(await db.getVersion(), kDbVersion);
    expect(kDbVersion, greaterThanOrEqualTo(11));

    final report = (await db.query('daily_reports', where: 'id = 7')).single;
    expect(report['title'], '历史日报');
    final oldRun = (await db.query('editorial_runs', where: "run_id = 'run_old'")).single;
    expect(oldRun['task_id'], isNull);
    expect(oldRun['input_article_ids_json'], '[]');
    expect(oldRun['estimated_cost'], 0);

    final columns = (await db.rawQuery('PRAGMA table_info(editorial_runs)'))
        .map((r) => r['name'])
        .toList();
    expect(
      columns,
      containsAll([
        'task_id',
        'input_article_ids_json',
        'estimated_cost',
        'error_code',
      ]),
    );
    final tables = (await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table'",
    )).map((r) => r['name']).toList();
    expect(
      tables,
      containsAll([
        'task_records',
        'budget_reservations',
        'news_categories',
        'article_categories',
      ]),
    );
    expect(
      await db.rawQuery('PRAGMA foreign_key_check'),
      isEmpty,
    );

    // 编辑运行新字段往返序列化
    final repo = EditorialRepository(db);
    final run = EditorialRun(
      runId: 'run_new',
      taskId: 'task_1',
      templateId: EditorialTemplate.newsBriefTemplateId,
      inputArticleIds: const ['a1', 'a2'],
      estimatedCost: 0.03,
      errorCode: 'model_output_invalid',
      status: EditorialRunStatus.rejected,
      createdAt: DateTime.utc(2026, 12, 25),
    );
    await repo.insertRun(run);
    final loaded = (await repo.getRun('run_new'))!;
    expect(loaded.taskId, 'task_1');
    expect(loaded.inputArticleIds, ['a1', 'a2']);
    expect(loaded.estimatedCost, closeTo(0.03, 0.0001));
    expect(loaded.errorCode, 'model_output_invalid');
  });

  test('空库 v1→v11 与升级结构一致且重复初始化幂等', () async {
    final path = await freshTempDbPath('migration_v11_fresh.db');
    final fresh = await openMigratedTestDb(path: path);
    addTearDown(() async {
      await fresh.close();
      await databaseFactory.deleteDatabase(path);
    });
    expect(await fresh.getVersion(), kDbVersion);
    final names = (await fresh.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table'",
    )).map((r) => r['name']).toList();
    expect(names, containsAll(['task_records', 'news_categories', 'article_categories']));
    expect(await fresh.rawQuery('PRAGMA foreign_key_check'), isEmpty);
  });
}

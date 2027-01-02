import 'package:daily_news/services/db_migrations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'helpers/migration_test_db.dart';

void main() {
  setUpAll(initTestFfi);

  test('v9 老用户升级 v10 保留原日报，新增模板/运行表与日报关联列', () async {
    final path = await freshTempDbPath('migration_v10_test.db');
    final old = await openMigratedTestDb(version: 9, path: path);
    await old.insert('daily_reports', {
      'id': 1,
      'report_date': '2026-12-20',
      'title': '旧日报',
      'content': '旧内容',
      'summary': '旧摘要',
      'sources': '[]',
      'keywords': '[]',
      'created_at': '2026-12-20T00:00:00Z',
    });
    await old.insert('subscription_profiles', {
      'subscription_id': 'sub_v9',
      'name': '老订阅',
      'created_at': '2026-12-20T00:00:00Z',
      'updated_at': '2026-12-20T00:00:00Z',
    });
    await old.close();

    final upgraded = await openMigratedTestDb(path: path);
    expect(await upgraded.getVersion(), kDbVersion);
    expect(kDbVersion, greaterThanOrEqualTo(10));

    final report = (await upgraded.query('daily_reports')).single;
    expect(report['title'], '旧日报');
    expect(report['editorial_run_id'], isNull);
    expect(report['subscription_id'], isNull);
    expect(report['template_id'], isNull);

    final reportColumns = await upgraded.rawQuery(
      'PRAGMA table_info(daily_reports)',
    );
    expect(
      reportColumns.map((r) => r['name']),
      containsAll(['editorial_run_id', 'subscription_id', 'template_id']),
    );

    for (final table in ['editorial_templates', 'editorial_runs']) {
      final rows = await upgraded.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name=?",
        [table],
      );
      expect(rows, hasLength(1), reason: table);
    }

    // 新列可写入：旧日报保留 + 新日报带编译关联
    await upgraded.insert('daily_reports', {
      'report_date': '2026-12-24',
      'title': '新日报',
      'content': '新内容',
      'summary': '新摘要',
      'sources': '[]',
      'keywords': '[]',
      'created_at': '2026-12-24T00:00:00Z',
      'editorial_run_id': 'run_x',
      'subscription_id': 'sub_v9',
      'template_id': 'news_brief',
    });
    final added = await upgraded.query(
      'daily_reports',
      where: 'report_date = ?',
      whereArgs: ['2026-12-24'],
    );
    expect(added.single['editorial_run_id'], 'run_x');

    // 删除订阅：运行记录保留，subscription_id 置空（历史可回溯）
    await upgraded.insert('editorial_runs', {
      'run_id': 'run_x',
      'subscription_id': 'sub_v9',
      'template_id': 'news_brief',
      'model': 'deepseek-chat',
      'status': 'completed',
      'created_at': '2026-12-24T00:00:00Z',
    });
    await upgraded.delete(
      'subscription_profiles',
      where: 'subscription_id = ?',
      whereArgs: ['sub_v9'],
    );
    final run = (await upgraded.query(
      'editorial_runs',
      where: 'run_id = ?',
      whereArgs: ['run_x'],
    )).single;
    expect(run['subscription_id'], isNull);
    expect(run['status'], 'completed');

    // 状态约束：非法状态被数据库拒绝
    expect(
      () => upgraded.insert('editorial_runs', {
        'run_id': 'run_bad',
        'template_id': 'news_brief',
        'status': 'unknown',
        'created_at': '2026-12-24T00:00:00Z',
      }),
      throwsA(anything),
    );

    await upgraded.close();
    await databaseFactory.deleteDatabase(path);
  });

  test('全新安装 v1→v10 与升级得到的表结构一致', () async {
    final path = await freshTempDbPath('migration_v10_fresh.db');
    final fresh = await openMigratedTestDb(path: path);
    final columns = await fresh.rawQuery('PRAGMA table_info(editorial_runs)');
    expect(
      columns.map((r) => r['name']),
      containsAll([
        'run_id',
        'subscription_id',
        'template_id',
        'model',
        'cache_key',
        'status',
        'article_fingerprint',
        'prompt_version',
        'input_tokens',
        'output_tokens',
        'article_count',
        'output_count',
        'rejected_count',
        'error',
        'warnings',
        'item_trace',
        'report_id',
        'report_date',
      ]),
    );
    final templateColumns = await fresh.rawQuery(
      'PRAGMA table_info(editorial_templates)',
    );
    expect(
      templateColumns.map((r) => r['name']),
      containsAll([
        'template_id',
        'name',
        'description',
        'system_prompt',
        'output_schema',
        'max_output_items',
        'max_output_tokens',
        'enabled',
        'is_builtin',
        'version',
      ]),
    );
    await fresh.close();
    await databaseFactory.deleteDatabase(path);
  });
}

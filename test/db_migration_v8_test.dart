import 'package:daily_news/services/db_migrations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'helpers/migration_test_db.dart';

void main() {
  setUpAll(initTestFfi);

  test('v7 老用户升级 v8 保留原有数据，并新增规则/预算/消耗表', () async {
    final path = await freshTempDbPath('migration_v8_test.db');
    final old = await openMigratedTestDb(version: 7, path: path);
    await old.insert('daily_reports', {
      'id': 1,
      'report_date': '2026-12-20',
      'title': '旧日报',
      'content': '旧内容',
    });
    await old.insert('subscription_profiles', {
      'subscription_id': 'sub_v7',
      'name': '老订阅',
      'created_at': '2026-12-20T00:00:00Z',
      'updated_at': '2026-12-20T00:00:00Z',
    });
    await old.close();

    final upgraded = await openMigratedTestDb(path: path);
    expect(await upgraded.getVersion(), kDbVersion);
    expect((await upgraded.query('daily_reports')).single['title'], '旧日报');
    expect(
      (await upgraded.query('subscription_profiles')).single['name'],
      '老订阅',
    );
    for (final table in [
      'collection_policies',
      'resource_budgets',
      'budget_daily_usage',
    ]) {
      expect(
        await upgraded.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table' AND name=?",
          [table],
        ),
        hasLength(1),
        reason: table,
      );
    }
    await upgraded.close();
    await databaseFactory.deleteDatabase(path);
  });

  test('全新安装与升级后的 v8 结构一致，外键级联正确', () async {
    final db = await openMigratedTestDb();
    final fk = await db.rawQuery(
      'PRAGMA foreign_key_list(collection_policies)',
    );
    expect(
      fk
          .where((r) => r['table'] == 'subscription_profiles')
          .single['on_delete'],
      'CASCADE',
    );
    expect(
      fk.where((r) => r['table'] == 'source_registry').single['on_delete'],
      'CASCADE',
    );

    final budgetCols = await db.rawQuery('PRAGMA table_info(resource_budgets)');
    expect(
      budgetCols.map((r) => r['name']),
      containsAll([
        'per_endpoint_max_articles',
        'per_source_daily_max_articles',
        'max_articles_per_job',
        'max_articles_per_day',
        'max_input_tokens',
        'max_output_tokens',
        'max_output_items',
        'over_limit_policy',
      ]),
    );

    await db.insert('subscription_profiles', {
      'subscription_id': 's1',
      'name': '订阅一',
      'created_at': '2026-12-23T00:00:00Z',
      'updated_at': '2026-12-23T00:00:00Z',
    });
    await db.insert('resource_budgets', {
      'budget_id': 'b1',
      'name': '预算一',
      'subscription_id': 's1',
      'created_at': '2026-12-23T00:00:00Z',
      'updated_at': '2026-12-23T00:00:00Z',
    });
    await db.insert('budget_daily_usage', {
      'budget_id': 'b1',
      'usage_date': '2026-12-23',
      'articles_collected': 3,
    });
    await db.insert('collection_policies', {
      'policy_id': 'p1',
      'subscription_id': 's1',
      'created_at': '2026-12-23T00:00:00Z',
      'updated_at': '2026-12-23T00:00:00Z',
    });
    await db.delete(
      'subscription_profiles',
      where: 'subscription_id = ?',
      whereArgs: ['s1'],
    );
    expect(await db.query('collection_policies'), isEmpty);
    expect(await db.query('resource_budgets'), isEmpty);
    expect(await db.query('budget_daily_usage'), isEmpty);
    await db.close();
  });
}

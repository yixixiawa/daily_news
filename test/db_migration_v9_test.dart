import 'package:daily_news/services/db_migrations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'helpers/migration_test_db.dart';

void main() {
  setUpAll(initTestFfi);

  test('v8 老用户升级 v9 保留原有数据，并新增订阅扩展字段与调度表', () async {
    final path = await freshTempDbPath('migration_v9_test.db');
    final old = await openMigratedTestDb(version: 8, path: path);
    await old.insert('daily_reports', {
      'id': 1,
      'report_date': '2026-12-20',
      'title': '旧日报',
      'content': '旧内容',
    });
    await old.insert('subscription_profiles', {
      'subscription_id': 'sub_v8',
      'name': '老订阅',
      'created_at': '2026-12-20T00:00:00Z',
      'updated_at': '2026-12-20T00:00:00Z',
    });
    await old.insert('resource_budgets', {
      'budget_id': 'bud_v8',
      'name': '旧预算',
      'subscription_id': 'sub_v8',
      'created_at': '2026-12-20T00:00:00Z',
      'updated_at': '2026-12-20T00:00:00Z',
    });
    await old.insert('collection_policies', {
      'policy_id': 'pol_v8',
      'subscription_id': 'sub_v8',
      'created_at': '2026-12-20T00:00:00Z',
      'updated_at': '2026-12-20T00:00:00Z',
    });
    await old.close();

    final upgraded = await openMigratedTestDb(path: path);
    expect(await upgraded.getVersion(), kDbVersion);
    expect((await upgraded.query('daily_reports')).single['title'], '旧日报');
    expect((await upgraded.query('resource_budgets')).single['name'], '旧预算');
    final profile = (await upgraded.query('subscription_profiles')).single;
    expect(profile['name'], '老订阅');
    expect(profile['collection_policy_ids'], '["pol_v8"]');
    expect(profile['resource_budget_id'], 'bud_v8');
    expect(profile['editorial_template_id'], isNull);

    for (final table in ['subscription_schedules', 'scheduled_task_runs']) {
      expect(
        await upgraded.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table' AND name=?",
          [table],
        ),
        hasLength(1),
        reason: table,
      );
    }
    final columns = await upgraded.rawQuery(
      'PRAGMA table_info(subscription_profiles)',
    );
    expect(
      columns.map((r) => r['name']),
      containsAll([
        'collection_policy_ids',
        'resource_budget_id',
        'editorial_template_id',
      ]),
    );
    await upgraded.close();
    await databaseFactory.deleteDatabase(path);
  });

  test('v9 调度范围唯一、时间槽去重、手动空槽可多次执行且级联删除', () async {
    final db = await openMigratedTestDb();
    await db.insert('subscription_profiles', {
      'subscription_id': 's1',
      'name': '订阅一',
      'created_at': '2026-12-23T00:00:00Z',
      'updated_at': '2026-12-23T00:00:00Z',
    });
    await db.insert('subscription_schedules', {
      'schedule_id': 'sch1',
      'subscription_id': 's1',
      'frequency': 'daily',
      'minute_of_day': 480,
      'created_at': '2026-12-23T00:00:00Z',
      'updated_at': '2026-12-23T00:00:00Z',
    });
    // 同一订阅 + 同一来源范围（NULL 表示整个订阅）不能重复配置。
    await expectLater(
      db.insert('subscription_schedules', {
        'schedule_id': 'sch2',
        'subscription_id': 's1',
        'frequency': 'weekly',
        'minute_of_day': 600,
        'weekday': 1,
        'created_at': '2026-12-23T00:00:00Z',
        'updated_at': '2026-12-23T00:00:00Z',
      }),
      throwsA(isA<DatabaseException>()),
    );

    Map<String, Object?> run(String id, String slot, String trigger) => {
      'run_id': id,
      'schedule_id': 'sch1',
      'subscription_id': 's1',
      'trigger': trigger,
      'scheduled_slot': slot,
      'status': 'completed',
      'started_at': '2026-12-24T01:00:00Z',
    };
    await db.insert(
      'scheduled_task_runs',
      run('r1', 'D:2026-12-24', 'scheduled'),
    );
    // 同一调度同一时间槽只能有一条记录
    await expectLater(
      db.insert('scheduled_task_runs', run('r2', 'D:2026-12-24', 'scheduled')),
      throwsA(isA<DatabaseException>()),
    );
    // 手动执行使用空槽位，可重复执行
    await db.insert('scheduled_task_runs', run('m1', '', 'manual'));
    await db.insert('scheduled_task_runs', run('m2', '', 'manual'));
    expect(
      (await db.query(
        'scheduled_task_runs',
        where: 'trigger = ?',
        whereArgs: ['manual'],
      )).length,
      2,
    );

    await db.delete(
      'subscription_profiles',
      where: 'subscription_id = ?',
      whereArgs: ['s1'],
    );
    expect(await db.query('subscription_schedules'), isEmpty);
    expect(await db.query('scheduled_task_runs'), isEmpty);
    await db.close();
  });
}

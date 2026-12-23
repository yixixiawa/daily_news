import 'package:daily_news/services/db_migrations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<Database> openMigrated(
  String path,
  int version, {
  Future<void> Function(Database)? seed,
}) async {
  final db = await databaseFactory.openDatabase(
    path,
    options: OpenDatabaseOptions(
      version: version,
      onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
      onCreate: (db, current) async {
        for (var v = 1; v <= current; v++) {
          for (final sql in kMigrations[v]!) {
            await db.execute(sql);
          }
        }
        await seed?.call(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        for (var v = oldVersion + 1; v <= newVersion; v++) {
          for (final sql in kMigrations[v]!) {
            await db.execute(sql);
          }
        }
      },
    ),
  );
  return db;
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('v5 老用户升级 v6 保留原有数据', () async {
    final dir = await databaseFactory.getDatabasesPath();
    final path = p.join(dir, 'migration_v6_test.db');
    await databaseFactory.deleteDatabase(path);
    final old = await openMigrated(
      path,
      5,
      seed: (db) async {
        await db.insert('user_keywords', {
          'id': 1,
          'keyword': 'Flutter',
          'weight': 3,
        });
        await db.insert('daily_reports', {
          'id': 1,
          'report_date': '2026-12-20',
          'title': '旧日报',
          'content': '旧内容',
        });
        await db.insert('domain_whitelist', {
          'domain_pattern': 'old.example',
          'source': 'builtin',
        });
      },
    );
    await old.close();
    final upgraded = await openMigrated(path, kDbVersion);
    expect(await upgraded.query('user_keywords'), hasLength(1));
    expect((await upgraded.query('daily_reports')).single['title'], '旧日报');
    expect(
      (await upgraded.query('domain_whitelist')).single['domain_pattern'],
      'old.example',
    );
    for (final table in [
      'source_registry',
      'source_endpoints',
      'subscription_profiles',
      'subscription_sources',
    ]) {
      final rows = await upgraded.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name=?",
        [table],
      );
      expect(rows, hasLength(1), reason: table);
    }
    expect(await upgraded.getVersion(), kDbVersion);
    await upgraded.close();
    await databaseFactory.deleteDatabase(path);
  });

  test('全新安装与升级后的 P0 表结构一致', () async {
    final fresh = await openMigrated(inMemoryDatabasePath, kDbVersion);
    final columns = await fresh.rawQuery('PRAGMA table_info(source_endpoints)');
    expect(
      columns.map((row) => row['name']),
      containsAll([
        'endpoint_id',
        'source_id',
        'endpoint_url',
        'endpoint_type',
        'parser_type',
        'enabled',
        'last_checked_at',
        'last_success_at',
        'last_error',
      ]),
    );
    final fk = await fresh.rawQuery(
      'PRAGMA foreign_key_list(subscription_sources)',
    );
    expect(
      fk.where((row) => row['table'] == 'source_registry').single['on_delete'],
      'CASCADE',
    );
    await fresh.close();
  });
}

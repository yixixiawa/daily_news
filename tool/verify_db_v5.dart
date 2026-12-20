// ignore_for_file: avoid_print
// 临时验证脚本：回放真实的迁移 SQL（lib/services/db_migrations.dart），
// 验证 v5「域名白名单新增列」与自动学习相关的查询在真实 SQLite 上可执行且行为正确。
// 用 sqflite_common_ffi 在纯 Dart 下运行，不依赖 Flutter 引擎。
import 'package:daily_news/services/db_migrations.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

int _pass = 0;
int _fail = 0;

void check(bool ok, String desc, [String detail = '']) {
  if (ok) {
    _pass++;
    print('  ✔ $desc');
  } else {
    _fail++;
    print('  ✖ $desc ${detail.isEmpty ? '' : '→ $detail'}');
  }
}

Future<Database> _freshDb(String path) async {
  final db = await databaseFactory.openDatabase(path,
      options: OpenDatabaseOptions(
        version: kDbVersion,
        onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
        onCreate: (db, version) async {
          for (var v = 1; v <= version; v++) {
            for (final sql in kMigrations[v] ?? const <String>[]) {
              await db.execute(sql);
            }
          }
        },
        onUpgrade: (db, oldV, newV) async {
          for (var v = oldV + 1; v <= newV; v++) {
            for (final sql in kMigrations[v] ?? const <String>[]) {
              await db.execute(sql);
            }
          }
        },
      ));
  return db;
}

/// 模拟"老用户升级"：先按 v4 建库，再升级到 v5
Future<Database> _upgradeFromV4(String path) async {
  final db = await databaseFactory.openDatabase(path,
      options: OpenDatabaseOptions(
        version: 4,
        onCreate: (db, version) async {
          for (var v = 1; v <= 4; v++) {
            for (final sql in kMigrations[v] ?? const <String>[]) {
              await db.execute(sql);
            }
          }
          await db.insert('domain_whitelist', {'domain_pattern': 'old-site.com'});
        },
        onUpgrade: (db, oldV, newV) async {
          for (var v = oldV + 1; v <= newV; v++) {
            for (final sql in kMigrations[v] ?? const <String>[]) {
              await db.execute(sql);
            }
          }
        },
      ));
  await db.close();
  // 以 v5 重新打开，触发 ALTER
  return _freshDb(path);
}

Future<List<Map<String, Object?>>> _cols(Database db) =>
    db.rawQuery('PRAGMA table_info(domain_whitelist)');

Future<void> main() async {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  print('== 全新安装（v1..v5 全量回放） ==');
  final fresh = await _freshDb(inMemoryDatabasePath);
  final names = (await _cols(fresh)).map((c) => c['name'] as String).toSet();
  for (final c in const [
    'id',
    'domain_pattern',
    'is_active',
    'source',
    'status',
    'hit_count',
    'trust_score',
    'created_at',
    'last_seen_at',
  ]) {
    check(names.contains(c), '列 $c 存在');
  }
  await fresh.close();

  print('== 老库升级（v4 → v5，ALTER 不报错） ==');
  final dir = await databaseFactory.getDatabasesPath();
  final upgraded = await _upgradeFromV4('$dir/verify_upgrade_v5.db');
  final upNames = (await _cols(upgraded)).map((c) => c['name'] as String).toSet();
  check(upNames.contains('source') && upNames.contains('status'),
      '升级后新列存在');
  final legacy = await upgraded
      .query('domain_whitelist', where: 'domain_pattern = ?', whereArgs: ['old-site.com']);
  check(legacy.isNotEmpty, '升级未丢失原有规则');
  check(legacy.first['source'] == 'builtin' && legacy.first['status'] == 'active',
      '老规则默认标记为内置且生效', '${legacy.first}');
  await upgraded.close();

  print('== 学习相关查询行为 ==');
  final db = await _freshDb(inMemoryDatabasePath);
  // 待确认规则不应参与放行
  await db.insert('domain_whitelist', {
    'domain_pattern': 'pending-site.com',
    'source': 'learned',
    'status': 'pending',
    'is_active': 0,
    'hit_count': 1,
  });
  await db.insert('domain_whitelist', {
    'domain_pattern': 'active-site.com',
    'source': 'learned',
    'status': 'active',
    'is_active': 1,
    'hit_count': 3,
  });
  final active = await db.query('domain_whitelist',
      where: 'is_active = 1 AND status = ?', whereArgs: ['active']);
  check(active.length == 1 && active.first['domain_pattern'] == 'active-site.com',
      '仅 active 状态参与放行');

  // 命中次数累加（学习服务的 upsert 语义）
  await db.update(
    'domain_whitelist',
    {'hit_count': 2, 'last_seen_at': DateTime.now().toIso8601String()},
    where: 'domain_pattern = ?',
    whereArgs: ['pending-site.com'],
  );
  final after = await db.query('domain_whitelist',
      where: 'domain_pattern = ?', whereArgs: ['pending-site.com']);
  check(after.first['hit_count'] == 2, '命中次数可累加', '${after.first['hit_count']}');
  check(after.first['status'] == 'pending', '累加不改变待确认状态');

  // 用户放行 / 拒绝
  await db.update('domain_whitelist', {'status': 'active', 'is_active': 1},
      where: 'domain_pattern = ?', whereArgs: ['pending-site.com']);
  final afterApprove = await db.query('domain_whitelist',
      where: 'is_active = 1 AND status = ?', whereArgs: ['active']);
  check(afterApprove.length == 2, '放行后进入生效名单');

  await db.close();
  print('');
  print('验证结果：通过 $_pass，失败 $_fail');
  if (_fail > 0) throw StateError('存在失败用例');
}

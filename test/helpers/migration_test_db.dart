import 'dart:isolate';
import 'dart:math';

import 'package:daily_news/services/db_migrations.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void initTestFfi() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
}

var _dbCounter = 0;
final _random = Random();

/// 使用真实 SQLite 回放 v1..version 迁移，供数据层与采集测试复用。
/// 每个用例使用独立库文件，避免 sqflite_common_ffi 的 :memory: 单例串扰，
/// 也避免全量并发运行时不同测试 isolate 之间文件名冲突。
Future<Database> openMigratedTestDb({
  int version = kDbVersion,
  String? path,
  Future<void> Function(Database db)? seed,
}) async {
  final isolateTag = Isolate.current.debugName?.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '') ?? 'main';
  final dbPath =
      path ??
      p.join(
        await databaseFactory.getDatabasesPath(),
        'daily_news_test_${isolateTag}_${++_dbCounter}_'
        '${DateTime.now().microsecondsSinceEpoch}_'
        '${_random.nextInt(1 << 30)}.db',
      );
  return databaseFactory.openDatabase(
    dbPath,
    options: OpenDatabaseOptions(
      version: version,
      onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
      onCreate: (db, current) async {
        for (var v = 1; v <= current; v++) {
          for (final sql in kMigrations[v] ?? const <String>[]) {
            await db.execute(sql);
          }
        }
        await seed?.call(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        for (var v = oldVersion + 1; v <= newVersion; v++) {
          for (final sql in kMigrations[v] ?? const <String>[]) {
            await db.execute(sql);
          }
        }
      },
    ),
  );
}

Future<String> freshTempDbPath(String name) async {
  final path = p.join(await databaseFactory.getDatabasesPath(), name);
  await databaseFactory.deleteDatabase(path);
  return path;
}

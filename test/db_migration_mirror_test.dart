import 'dart:io';

import 'package:daily_news/services/db_migrations.dart';
import 'package:daily_news/services/db_migration_mirror.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'helpers/migration_test_db.dart';

void main() {
  setUpAll(initTestFfi);

  final mirrorFile = File(kMigrationSqlMirrorPath);
  late String mirrorText;

  setUpAll(() {
    expect(mirrorFile.existsSync(), isTrue, reason: '缺少迁移镜像 $kMigrationSqlMirrorPath');
    mirrorText = mirrorFile.readAsStringSync();
  });

  test('镜像版本与运行时 kMigrations / kDbVersion 严格对齐', () {
    expect(kDbVersion, 14);
    expect(kMigrationMirrorVersion, kDbVersion);
    final versions = kMigrations.keys.toList()..sort();
    expect(versions, List.generate(kDbVersion, (i) => i + 1));
    expect(parseMigrationMirror(mirrorText).outsideStatements, isEmpty);
  });

  test('镜像与运行时迁移 v1–v14 逐版本逐语句一致', () {
    final diff = diffMigrationMirror(mirrorText);
    expect(diff.isEmpty, isTrue, reason: formatMigrationMirrorDiff(diff));
  });

  test('历史迁移 v1–v10 指纹冻结，禁止回改', () {
    for (final version in kFrozenMigrationVersions) {
      expect(
        migrationVersionChecksum(kMigrations[version] ?? const <String>[]),
        kFrozenMigrationChecksums[version],
        reason: '历史迁移 v$version 被改写',
      );
    }
    // 回归保护：v5 曾漏出镜像，此处固定其 6 条白名单列
    expect(kMigrations[5]!.length, 6);
    expect(
      normalizeSqlStatement(kMigrations[5]!.first),
      contains("ALTER TABLE domain_whitelist ADD COLUMN source TEXT NOT NULL DEFAULT 'builtin'"),
    );
  });

  group('镜像校验器负例', () {
    test('可检出版本缺失/多余、语句篡改与块外可执行 SQL', () {
      final versionShift = mirrorText.replaceFirst('-- @MIGRATION_VERSION 14', '-- @MIGRATION_VERSION 99');
      final shifted = diffMigrationMirror(versionShift);
      expect(shifted.isEmpty, isFalse);
      expect(shifted.missingVersions, contains(14));
      expect(shifted.extraVersions, contains(99));
      expect(shifted.versionMismatch, isNotNull);

      final tampered = '${mirrorText.replaceFirst(
        'CREATE TABLE task_metrics (',
        'CREATE TABLE task_metrics_wrong (',
      )}\nCREATE TABLE stray_table (id INTEGER);\n';
      final diff = diffMigrationMirror(tampered);
      expect(diff.isEmpty, isFalse);
      expect(diff.statementDiffs, isNotEmpty);
      expect(diff.statementDiffs.first.version, 14);
      expect(diff.outsideStatements, isNotEmpty);
    });

    test('可检出重复版本块与未闭合版本块', () {
      expect(
        () => parseMigrationMirror('''
-- @MIGRATION_VERSION 1
SELECT 1;
-- @END_MIGRATION_VERSION
-- @MIGRATION_VERSION 1
SELECT 2;
-- @END_MIGRATION_VERSION
'''),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => parseMigrationMirror('-- @MIGRATION_VERSION 1\nSELECT 1;'),
        throwsA(isA<FormatException>()),
      );
    });

    test('规范化忽略缩进、注释与末尾分号，但保留字符串字面量内容', () {
      expect(
        normalizeSqlStatement("  -- 说明\n  ALTER TABLE t ADD COLUMN a TEXT DEFAULT 'x';  "),
        "ALTER TABLE t ADD COLUMN a TEXT DEFAULT 'x'",
      );
      expect(
        normalizeSqlStatement("ALTER TABLE t ADD COLUMN a TEXT DEFAULT 'x'"),
        isNot(normalizeSqlStatement("ALTER TABLE t ADD COLUMN a TEXT DEFAULT 'y'")),
      );
    });
  });

  test('空库 v1→v14 与旧库 v10→v14 的真实 SQLite 结构与镜像声明一致', () async {
    final parsed = parseMigrationMirror(mirrorText);
    final expectedTables = <String>{};
    final expectedIndexes = <String>{};
    for (final statements in parsed.versions.values) {
      for (final sql in statements) {
        final table = RegExp(r'^\s*CREATE\s+TABLE\s+([a-z_][a-z0-9_]*)', caseSensitive: false)
            .firstMatch(sql);
        if (table != null) expectedTables.add(table.group(1)!.toLowerCase());
        final index = RegExp(r'^\s*CREATE\s+(?:UNIQUE\s+)?INDEX\s+([a-z_][a-z0-9_]*)',
            caseSensitive: false).firstMatch(sql);
        if (index != null) expectedIndexes.add(index.group(1)!.toLowerCase());
      }
    }
    expect(expectedTables.length, greaterThan(20));
    expect(expectedIndexes.length, greaterThan(15));

    Future<void> assertSchemaMatches(Database db) async {
      expect(await db.getVersion(), kDbVersion);
      final rows = await db.rawQuery("SELECT name, type FROM sqlite_master WHERE name NOT LIKE 'sqlite_%'");
      final actualTables = {
        for (final r in rows)
          if (r['type'] == 'table') (r['name'] as String).toLowerCase(),
      };
      final actualIndexes = {
        for (final r in rows)
          if (r['type'] == 'index') (r['name'] as String).toLowerCase(),
      };
      expect(actualTables, expectedTables);
      expect(actualIndexes, containsAll(expectedIndexes));
      expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    }

    final freshPath = await freshTempDbPath('mirror_fresh_v14.db');
    final fresh = await openMigratedTestDb(path: freshPath);
    addTearDown(() async {
      await fresh.close();
      await databaseFactory.deleteDatabase(freshPath);
    });
    await assertSchemaMatches(fresh);

    final upgradePath = await freshTempDbPath('mirror_upgrade_v10_to_v14.db');
    final old = await openMigratedTestDb(version: 10, path: upgradePath);
    await old.insert('daily_reports', {
      'id': 1,
      'report_date': '2026-12-24',
      'title': '历史日报',
      'content': '内容',
      'created_at': '2026-12-24T00:00:00Z',
    });
    await old.close();
    final upgraded = await openMigratedTestDb(path: upgradePath);
    addTearDown(() async {
      await upgraded.close();
      await databaseFactory.deleteDatabase(upgradePath);
    });
    await assertSchemaMatches(upgraded);
    expect((await upgraded.query('daily_reports', where: 'id = 1')).single['title'], '历史日报');
  });
}

import 'dart:convert';

import 'package:daily_news/services/db_migrations.dart';
import 'package:daily_news/services/maintenance/backup_manifest.dart';
import 'package:daily_news/services/maintenance/data_maintenance_service.dart';
import 'package:daily_news/services/maintenance/retention_policy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'helpers/migration_test_db.dart';

const _now = '2026-12-25T12:00:00.000Z';
const _old = '2020-01-01T00:00:00.000Z';

Future<void> _seedRelations(Database db) async {
  await db.insert('source_registry', {
    'source_id': 'src_p92',
    'name': 'P92 来源',
    'base_domain': 'p92.example.com',
    'source_type': 'rss',
    'created_at': _now,
    'updated_at': _now,
  });
  await db.insert('source_endpoints', {
    'endpoint_id': 'ep_p92',
    'source_id': 'src_p92',
    'endpoint_url': 'https://p92.example.com/feed.xml',
    'endpoint_type': 'rss',
  });
  await db.insert('subscription_profiles', {
    'subscription_id': 'sub_p92',
    'name': 'P92 订阅',
    'created_at': _now,
    'updated_at': _now,
  });
  await db.insert('subscription_sources', {
    'subscription_id': 'sub_p92',
    'source_id': 'src_p92',
    'created_at': _now,
  });
  await db.insert('news_categories', {
    'category_id': 'cat_p92',
    'slug': 'p92-ai',
    'name': '人工智能',
    'origin': 'system',
    'created_at': _now,
    'updated_at': _now,
  });
  await db.insert('raw_articles', {
    'article_id': 'art_p92',
    'canonical_url': 'https://p92.example.com/a1',
    'title': 'P92 文章',
    'content': '正文',
    'published_at': _now,
    'fetched_at': _now,
    'content_hash': 'hash_p92_1',
  });
  await db.insert('article_sources', {
    'article_id': 'art_p92',
    'source_id': 'src_p92',
    'endpoint_id': 'ep_p92',
    'original_url': 'https://p92.example.com/a1',
    'first_seen_at': _now,
    'last_seen_at': _now,
  });
  await db.insert('article_categories', {
    'article_id': 'art_p92',
    'category_id': 'cat_p92',
    'classification_source': 'rule',
    'classified_at': _now,
  });
  await db.insert('daily_reports', {
    'id': 92,
    'report_date': '2026-12-25',
    'title': 'P92 日报',
    'content': '见 https://p92.example.com/a1',
    'sources': '["https://p92.example.com/a1"]',
    'keywords': '[]',
    'created_at': _now,
  });
  await db.insert('news_events', {
    'event_id': 'evt_p92',
    'title': 'P92 事件',
    'first_seen_at': _now,
    'last_seen_at': _now,
    'created_at': _now,
    'updated_at': _now,
  });
  await db.insert('event_articles', {
    'event_id': 'evt_p92',
    'article_id': 'art_p92',
    'created_at': _now,
  });
  await db.insert('resource_budgets', {
    'budget_id': 'bud_p92',
    'name': 'P92 预算',
    'created_at': _now,
    'updated_at': _now,
  });
  await db.insert('budget_daily_usage', {
    'budget_id': 'bud_p92',
    'usage_date': '2026-12-25',
    'cost': 0.12,
  });
  await db.insert('task_records', {
    'task_id': 'task_p92',
    'task_type': 'source_collection',
    'status': 'completed',
    'created_at': _now,
    'finished_at': _now,
  });
}

/// 构造 checksum 合法、但存在外键悬空引用的备份，用于验证事务回滚。
String _validChecksumButBrokenFk(String raw) {
  final decoded = jsonDecode(raw) as Map<String, dynamic>;
  final tables = (decoded['tables'] as Map<String, dynamic>).map(
    (key, value) => MapEntry(
      key,
      (value as List<dynamic>)
          .map((row) => Map<String, Object?>.from(row as Map))
          .toList(),
    ),
  );
  tables['article_sources']!.add({
    'article_id': 'ghost_article',
    'source_id': 'src_p92',
    'endpoint_id': 'ep_p92',
    'original_url': 'https://p92.example.com/ghost',
    'first_seen_at': _now,
    'last_seen_at': _now,
  });
  decoded['tables'] = tables;
  decoded['checksum'] = computeBackupChecksum(tables);
  decoded['rowCounts'] = {
    for (final entry in tables.entries) entry.key: entry.value.length,
  };
  return jsonEncode(decoded);
}

void main() {
  setUpAll(initTestFfi);

  group('P9.2 备份格式与全库覆盖', () {
    test('备份表清单与保留策略覆盖运行时迁移声明的全部表', () {
      final declared = <String>{};
      for (final statements in kMigrations.values) {
        for (final sql in statements) {
          final match = RegExp(r'^\s*CREATE\s+TABLE\s+([a-z_][a-z0-9_]*)',
              caseSensitive: false).firstMatch(sql.trim());
          if (match != null) declared.add(match.group(1)!.toLowerCase());
        }
      }
      expect(declared.length, 34);
      expect(DataMaintenanceService.backupTables.toSet(), declared);
      expect(RetentionPolicy.byTable.keys.toSet(), declared);
      expect(RetentionPolicy.userAssetTables, isNotEmpty);
      expect(
        RetentionPolicy.byTable['budget_daily_usage']?.category,
        DataCategory.financial,
      );
      expect(RetentionPolicy.byTable['raw_articles']?.autoCleanupAllowed, isTrue);
    });

    test('导出清单包含格式/版本/时间/checksum 且校验通过', () async {
      final path = await freshTempDbPath('p92_manifest.db');
      final db = await openMigratedTestDb(path: path);
      addTearDown(() async {
        await db.close();
        await databaseFactory.deleteDatabase(path);
      });
      await _seedRelations(db);

      final backup = await DataMaintenanceService(db).exportBackupJson();
      final decoded = jsonDecode(backup) as Map<String, dynamic>;
      expect(decoded['format'], 'daily_news_backup');
      expect(decoded['formatVersion'], 2);
      expect(decoded['schemaVersion'], kDbVersion);
      expect(decoded['appVersion'], isNotEmpty);
      expect(DateTime.tryParse(decoded['exportedAt'] as String), isNotNull);
      expect(decoded['checksumAlgorithm'], 'sha256');
      expect(decoded['checksumEncoding'], 'hex');
      expect(decoded['checksumSpec'], contains('canonical_json'));
      expect(decoded['checksum'], matches(RegExp(r'^[0-9a-f]{64}$')));
      final doc = validateBackup(backup);
      expect(doc.manifest.rowCounts['raw_articles'], 1);
      expect(doc.manifest.tables, contains('daily_reports'));
    });
  });

  group('验收 3/5/6：真实 SQLite 导出→校验→完整恢复→关系校验闭环', () {
    test('fullRestore 移除备份中不存在的旧记录并断言关系完整', () async {
      final path = await freshTempDbPath('p92_full_restore.db');
      final db = await openMigratedTestDb(path: path);
      addTearDown(() async {
        await db.close();
        await databaseFactory.deleteDatabase(path);
      });
      await _seedRelations(db);
      final service = DataMaintenanceService(db);
      final backup = await service.exportBackupJson();

      // 额外写入一条备份中不存在的旧记录，并破坏现有日报标题
      await db.insert('daily_reports', {
        'id': 999,
        'report_date': '2020-01-02',
        'title': '旧日报',
        'created_at': _old,
      });
      await db.update('daily_reports', {'title': '被改坏的日报'},
          where: 'id = 92');
      // 显式预备份 + full restore：应移除旧记录并恢复被改坏的日报
      String? preBackupJson;
      final fileService = DataMaintenanceService(db,
          preBackupSink: (json) async => preBackupJson = json);
      final report = await fileService.fullRestore(backup, preBackupPath: 'mem');
      expect(report.mode, RestoreMode.full);
      expect(report.deleted, greaterThanOrEqualTo(1));
      expect(report.preBackupPath, 'mem');
      expect(preBackupJson, isNotNull);
      expect(validateBackup(preBackupJson!).manifest.rowCounts['daily_reports'], 2);

      expect(await db.rawQuery('SELECT COUNT(*) AS c FROM daily_reports'),
          [
            {'c': 1}
          ]);
      expect((await db.query('daily_reports', where: 'id = 92')).single['title'],
          'P92 日报');
      final tables = await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'");
      for (final row in tables) {
        final name = row['name'] as String;
        final expected = (jsonDecode(backup) as Map<String, dynamic>)['tables'][name]
            as List<dynamic>?;
        final actual = await db.rawQuery('SELECT COUNT(*) AS c FROM "$name"');
        expect(actual.first['c'], expected?.length ?? 0, reason: '表 $name 行数不一致');
      }
      expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
      expect((await db.rawQuery('PRAGMA integrity_check')).single.values.single, 'ok');
    });

    test('恢复失败（外键悬空）时事务回滚，原数据完整保留', () async {
      final path = await freshTempDbPath('p92_rollback.db');
      final db = await openMigratedTestDb(path: path);
      addTearDown(() async {
        await db.close();
        await databaseFactory.deleteDatabase(path);
      });
      await _seedRelations(db);
      final service = DataMaintenanceService(db);
      final backup = await service.exportBackupJson();
      final broken = _validChecksumButBrokenFk(backup);
      expect(validateBackup(broken).manifest.checksum, isNotEmpty);

      await expectLater(service.fullRestore(broken), throwsA(isA<Exception>()));
      expect((await db.query('daily_reports', where: 'id = 92')).single['title'],
          'P92 日报');
      expect(await db.rawQuery('SELECT COUNT(*) AS c FROM article_sources'),
          [
            {'c': 1}
          ]);
      expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    });
  });

  group('验收 4：Merge Import 语义与冲突策略', () {
    test('合并导入不删除备份中不存在的旧记录，并报告新增/更新/跳过', () async {
      final path = await freshTempDbPath('p92_merge.db');
      final db = await openMigratedTestDb(path: path);
      addTearDown(() async {
        await db.close();
        await databaseFactory.deleteDatabase(path);
      });
      await _seedRelations(db);
      await db.insert('daily_reports', {
        'id': 555,
        'report_date': '2026-12-24',
        'title': '仅本地存在的日报',
        'created_at': _old,
      });
      final service = DataMaintenanceService(db);
      final backup = await service.exportBackupJson();

      // 改本地日报标题、删掉本地文章，模拟与备份的差异
      await db.update('daily_reports', {'title': '本地新标题'}, where: 'id = 92');
      await db.delete('article_sources');
      await db.delete('raw_articles');

      final report = await service.mergeImport(backup);
      expect(report.mode, RestoreMode.merge);
      expect(report.deleted, 0);
      expect(report.inserted, greaterThanOrEqualTo(2)); // art_p92 + article_sources 等
      expect(report.updated, greaterThanOrEqualTo(1)); // 日报 92
      expect(report.summary, contains('合并导入'));
      expect(report.summary, contains('未删除任何现有数据'));
      expect((await db.query('daily_reports', where: 'id = 92')).single['title'],
          'P92 日报');
      expect((await db.query('daily_reports', where: 'id = 555')).single['title'],
          '仅本地存在的日报');

      // ignore 策略：冲突行跳过，不覆盖本地值
      await db.update('daily_reports', {'title': '保留本地'}, where: 'id = 92');
      final ignored = await service.mergeImport(
        backup,
        conflict: MergeConflictStrategy.ignore,
      );
      expect(ignored.skipped, greaterThanOrEqualTo(1));
      expect((await db.query('daily_reports', where: 'id = 92')).single['title'],
          '保留本地');
      expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    });
  });

  group('验收 7：并发写入下的一致性快照', () {
    test('导出事务内跨表读取来自同一快照，父子关系不撕裂', () async {
      final path = await freshTempDbPath('p92_concurrent.db');
      final db = await openMigratedTestDb(path: path);
      addTearDown(() async {
        await db.close();
        await databaseFactory.deleteDatabase(path);
      });
      await _seedRelations(db);
      final service = DataMaintenanceService(db);

      // 第二个连接并发写入：每个事务同时插入文章与来源关联，保证父子成对。
      final writer = await databaseFactory.openDatabase(
        path,
        options: OpenDatabaseOptions(version: kDbVersion),
      );
      addTearDown(writer.close);

      Future<void> writePair(int i) async {
        await writer.transaction((txn) async {
          final id = 'art_conc_$i';
          await txn.insert('raw_articles', {
            'article_id': id,
            'canonical_url': 'https://p92.example.com/conc/$i',
            'title': '并发文章 $i',
            'published_at': _now,
            'fetched_at': _now,
            'content_hash': 'hash_conc_$i',
          });
          await txn.insert('article_sources', {
            'article_id': id,
            'source_id': 'src_p92',
            'endpoint_id': 'ep_p92',
            'original_url': 'https://p92.example.com/conc/$i',
            'first_seen_at': _now,
            'last_seen_at': _now,
          });
        });
      }

      Future<void> verifySnapshot() async {
        final doc = validateBackup(await service.exportBackupJson());
        final articles = {
          for (final row in doc.tables['raw_articles']!) row['article_id'],
        };
        for (final link in doc.tables['article_sources']!) {
          expect(articles, contains(link['article_id']),
              reason: '快照中出现悬空来源关联');
        }
        final batches = {
          for (final row in doc.tables['agent_task_batches']!) row['batch_id'],
        };
        for (final run in doc.tables['agent_task_runs']!) {
          expect(batches, contains(run['batch_id']));
        }
      }

      await Future.wait([
        for (var i = 0; i < 20; i++) writePair(i),
        for (var i = 0; i < 5; i++) verifySnapshot(),
      ]);
      await verifySnapshot();
    });
  });

  group('验收 8：损坏备份、checksum 错误与未知版本拒绝', () {
    test('明确拒绝非法格式、篡改数据、未知 schemaVersion 与未知列', () async {
      final path = await freshTempDbPath('p92_reject.db');
      final db = await openMigratedTestDb(path: path);
      addTearDown(() async {
        await db.close();
        await databaseFactory.deleteDatabase(path);
      });
      await _seedRelations(db);
      final service = DataMaintenanceService(db);
      final backup = await service.exportBackupJson();
      final decoded = jsonDecode(backup) as Map<String, dynamic>;

      await expectLater(
        service.fullRestore('{not json'),
        throwsA(isA<BackupFormatException>()),
      );
      await expectLater(
        service.fullRestore(jsonEncode({'format': 'daily_news_backup_v1'})),
        throwsA(isA<BackupFormatException>()),
      );

      final unknownVersion = Map<String, dynamic>.from(decoded)
        ..['schemaVersion'] = kDbVersion + 7;
      await expectLater(
        service.fullRestore(jsonEncode(unknownVersion)),
        throwsA(isA<UnsupportedSchemaVersionException>()),
      );

      final tamperedTables = (decoded['tables'] as Map<String, dynamic>).map(
        (key, value) => MapEntry(
          key,
          (value as List)
              .map((row) => Map<String, dynamic>.from(row as Map))
              .toList(),
        ),
      );
      (tamperedTables['daily_reports'] as List).first['title'] = '篡改标题';
      final tampered = Map<String, dynamic>.from(decoded)
        ..['tables'] = tamperedTables;
      await expectLater(
        service.fullRestore(jsonEncode(tampered)),
        throwsA(isA<BackupChecksumException>()),
      );

      final wrongCounts = Map<String, dynamic>.from(decoded)
        ..['rowCounts'] = {'daily_reports': 999};
      await expectLater(
        service.fullRestore(jsonEncode(wrongCounts)),
        throwsA(isA<BackupFormatException>()),
      );

      final unknownColumnTables = Map<String, dynamic>.from(decoded);
      unknownColumnTables['tables'] = (decoded['tables'] as Map<String, dynamic>).map(
        (key, value) => MapEntry(
          key,
          (value as List).map((row) {
            final copy = Map<String, dynamic>.from(row as Map);
            if (key == 'daily_reports') copy['ghost_col'] = 'x';
            return copy;
          }).toList(),
        ),
      );
      final unknownCol = Map<String, dynamic>.from(unknownColumnTables)
        ..['checksum'] = computeBackupChecksum(
          (unknownColumnTables['tables'] as Map<String, dynamic>).map(
            (key, value) => MapEntry(
              key,
              (value as List)
                  .map((r) => Map<String, Object?>.from(r as Map))
                  .toList(),
            ),
          ),
        );
      await expectLater(
        service.fullRestore(jsonEncode(unknownCol)),
        throwsA(isA<BackupFormatException>()),
      );

      // 所有拒绝均未改动原数据
      expect((await db.query('daily_reports', where: 'id = 92')).single['title'],
          'P92 日报');
    });
  });

  group('验收 9/10：保留策略保护引用与 dry-run 确认', () {
    test('清理保护日报/事件/收藏/手工标记引用，并提供 dry-run 与确认步骤', () async {
      final path = await freshTempDbPath('p92_retention.db');
      final db = await openMigratedTestDb(path: path);
      addTearDown(() async {
        await db.close();
        await databaseFactory.deleteDatabase(path);
      });
      await _seedRelations(db);
      final service = DataMaintenanceService(db);

      // 4 篇过期文章：a1 事件引用、a2 日报 sources 引用、a3 手工分类、a4 可清理
      for (final i in [1, 2, 3, 4]) {
        await db.insert('raw_articles', {
          'article_id': 'old_a$i',
          'canonical_url': 'https://p92.example.com/old/$i',
          'title': '旧文章 $i',
          'published_at': _old,
          'fetched_at': _old,
          'content_hash': 'hash_old_$i',
        });
      }
      await db.insert('event_articles', {
        'event_id': 'evt_p92',
        'article_id': 'old_a1',
        'created_at': _old,
      });
      await db.insert('article_categories', {
        'article_id': 'old_a3',
        'category_id': 'cat_p92',
        'classification_source': 'manual',
        'is_manual': 1,
        'classified_at': _old,
      });

      // 3 份过期日报：r1 收藏、r2 被反馈引用、r3 可清理（a2 由 r3 的 sources 引用）
      for (final i in [1, 2, 3]) {
        await db.insert('daily_reports', {
          'id': 100 + i,
          'report_date': '2020-01-0$i',
          'title': '旧日报 $i',
          'sources': i == 3 ? '["https://p92.example.com/old/2"]' : '[]',
          'is_favorite': i == 1 ? 1 : 0,
          'created_at': _old,
        });
      }
      await db.insert('user_feedback', {
        'report_id': 102,
        'keyword': 'AI',
        'feedback_type': 'like',
        'created_at': _old,
      });
      await db.insert('task_records', {
        'task_id': 'running_task',
        'task_type': 'source_collection',
        'status': 'running',
        'created_at': _old,
        'finished_at': _old,
      });
      await db.update('task_records', {'finished_at': _old},
          where: "task_id = 'task_p92'");
      await db.insert('task_metrics', {
        'metric_id': 'old_metric',
        'stage': 'collect',
        'created_at': _old,
      });

      final cutoff = DateTime.utc(2026, 1, 1);
      final preview = await service.preview(cutoff: cutoff);
      expect(preview.protectedArticles, 3);
      expect(preview.protectedReports, 2);
      expect(preview.activeTasks, 1);
      expect(preview.oldArticles, 1);
      expect(preview.oldReports, 1);
      expect(preview.oldMetrics, 1);
      expect(preview.byCategory.values.fold<int>(0, (a, b) => a + b), preview.total);

      // 未确认拒绝清理
      await expectLater(
        service.cleanup(confirm: false, cutoff: cutoff),
        throwsA(isA<StateError>()),
      );
      expect(await db.rawQuery('SELECT COUNT(*) AS c FROM daily_reports'),
          [
            {'c': 4}
          ]);

      final removed = await service.cleanup(
        confirm: true,
        cutoff: cutoff,
        clearOldReports: true,
        clearOldArticles: true,
      );
      expect(removed.oldArticles, 1);
      expect(removed.oldReports, 1);
      expect(removed.expiredCandidates, 0);
      expect(removed.finishedTasks, 1); // 仅已结束的 task_p92，running_task 保留

      final remainingArticles = (await db.query('raw_articles'))
          .map((r) => r['article_id'])
          .toList();
      expect(remainingArticles, containsAll(['old_a1', 'old_a2', 'old_a3']));
      expect(remainingArticles, isNot(contains('old_a4')));
      final remainingReports = (await db.query('daily_reports'))
          .map((r) => r['id'])
          .toList();
      expect(remainingReports, containsAll([92, 101, 102]));
      expect(remainingReports, isNot(contains(103)));
      expect(
        (await db.query('task_records', where: "task_id = 'running_task'")),
        hasLength(1),
      );
      expect(
        await db.rawQuery('SELECT COUNT(*) AS c FROM budget_daily_usage'),
        [
          {'c': 1}
        ],
      );
      expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    });
  });
}

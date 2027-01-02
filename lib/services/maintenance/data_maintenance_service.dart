import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:sqflite/sqflite.dart';

import '../db_migrations.dart';
import 'backup_manifest.dart';
import 'retention_policy.dart';

/// 合并导入的主键冲突策略
enum MergeConflictStrategy {
  /// 备份行覆盖现有行
  replace,

  /// 保留现有行，跳过备份中的冲突行
  ignore,
}

/// 恢复模式
enum RestoreMode {
  /// 合并导入：保留备份中不存在的现有记录
  merge,

  /// 完整恢复：移除备份中不存在的现有记录，仅在全量校验成功后提交
  full,
}

/// 数据清理预览（§7.2 F / P9.2 §4.8）：所有清理必须先预览、再确认。
class MaintenancePreview {
  const MaintenancePreview({
    this.expiredCandidates = 0,
    this.finishedTasks = 0,
    this.oldMetrics = 0,
    this.oldReports = 0,
    this.oldArticles = 0,
    this.protectedReports = 0,
    this.protectedArticles = 0,
    this.activeTasks = 0,
    this.byCategory = const {},
  });

  final int expiredCandidates;
  final int finishedTasks;
  final int oldMetrics;
  final int oldReports;
  final int oldArticles;

  /// 过期但因收藏/反馈/编译引用而被保护的日报
  final int protectedReports;

  /// 过期但因事件/手工分类/候选/日报引用而被保护的文章
  final int protectedArticles;

  /// 在途任务（永远不纳入清理）
  final int activeTasks;

  /// 按 [DataCategory] 名称汇总的可清理数量（dry-run 统计）
  final Map<String, int> byCategory;

  int get total =>
      expiredCandidates + finishedTasks + oldMetrics + oldReports + oldArticles;
}

/// 备份恢复报告（明确区分合并语义与完整恢复语义）
class RestoreReport {
  const RestoreReport({
    required this.mode,
    required this.inserted,
    required this.updated,
    required this.skipped,
    required this.conflicts,
    required this.deleted,
    required this.schemaVersion,
    this.preBackupPath,
  });

  final RestoreMode mode;
  final int inserted;
  final int updated;
  final int skipped;
  final int conflicts;

  /// 仅 full restore：被移除的旧记录数量
  final int deleted;
  final int schemaVersion;
  final String? preBackupPath;

  String get summary => mode == RestoreMode.merge
      ? '合并导入：新增 $inserted，更新 $updated，跳过 $skipped，冲突 $conflicts；'
          '未删除任何现有数据'
      : '完整恢复：移除旧记录 $deleted，写入 $inserted；'
          '已校验全部表行数与外键，预备份：${preBackupPath ?? '内存快照'}';
}

/// 数据管理与备份服务（§7.2 F + P9.2）
///
/// - 备份：单 SQLite 事务一致性快照 + 规范化 SHA-256 checksum + 版本/格式清单；
/// - 恢复：拆分 [mergeImport] 与 [fullRestore]；完整恢复先自动预备份，
///   在单一事务中按外键拓扑顺序清空并写入，失败自动回滚且原数据完整保留；
/// - 清理：按 [RetentionPolicy] 区分用户资产与可再生数据，保护仍被引用的行，
///   提供 dry-run 统计与显式确认。
class DataMaintenanceService {
  DataMaintenanceService(this._db, {this._preBackupSink});

  final Database _db;
  final Future<void> Function(String json)? _preBackupSink;

  /// 备份覆盖的全部受控表（与 [RetentionPolicy.rules] 一一对应）
  static const List<String> backupTables = [
    'user_keywords',
    'user_feedback',
    'domain_whitelist',
    'report_ratings',
    'keyword_suggestions',
    'report_response_cache',
    'source_registry',
    'source_endpoints',
    'subscription_profiles',
    'subscription_sources',
    'raw_articles',
    'article_sources',
    'collection_policies',
    'resource_budgets',
    'budget_daily_usage',
    'subscription_schedules',
    'scheduled_task_runs',
    'editorial_templates',
    'editorial_runs',
    'task_records',
    'budget_reservations',
    'news_categories',
    'article_categories',
    'agent_task_batches',
    'agent_task_runs',
    'agent_search_results',
    'news_events',
    'event_articles',
    'article_quality_scores',
    'event_merge_audits',
    'subscription_categories',
    'subscription_entities',
    'task_metrics',
    'daily_reports',
  ];

  Future<void>? _serialGate = Future.value();

  /// 进程内串行化导出/恢复，避免同一 Service 实例并发交错。
  Future<T> _serialized<T>(Future<T> Function() action) {
    final previous = _serialGate ?? Future.value();
    final completer = Completer<void>();
    _serialGate = completer.future;
    return previous.catchError((Object _) {}).then((_) async {
      try {
        return await action();
      } finally {
        if (!completer.isCompleted) completer.complete();
      }
    });
  }

  Future<MaintenancePreview> preview({required DateTime cutoff}) async {
    final ts = cutoff.toUtc().toIso8601String();
    Future<int> count(String sql, [List<Object?> args = const []]) async {
      final rows = await _db.rawQuery(sql, args);
      return (rows.first['c'] as num?)?.toInt() ?? 0;
    }

    final expiredCandidates = await count(
      'SELECT COUNT(*) AS c FROM agent_search_results '
      'WHERE created_at < ? AND article_id IS NOT NULL',
      [ts],
    );
    final finishedTasks = await count(
      "SELECT COUNT(*) AS c FROM task_records "
      "WHERE status IN ('completed','partial_success','failed','cancelled','interrupted') "
      "AND finished_at IS NOT NULL AND finished_at < ?",
      [ts],
    );
    final oldMetrics = await count(
      'SELECT COUNT(*) AS c FROM task_metrics WHERE created_at < ?',
      [ts],
    );
    final oldReports = await count(
      'SELECT COUNT(*) AS c FROM daily_reports '
      'WHERE created_at < ? AND NOT (${RetentionPolicy.protectedReportWhere})',
      [ts],
    );
    final oldArticles = await count(
      'SELECT COUNT(*) AS c FROM raw_articles '
      'WHERE published_at < ? AND NOT (${RetentionPolicy.protectedArticleWhere})',
      [ts],
    );
    final protectedReports = await count(
      'SELECT COUNT(*) AS c FROM daily_reports '
      'WHERE created_at < ? AND (${RetentionPolicy.protectedReportWhere})',
      [ts],
    );
    final protectedArticles = await count(
      'SELECT COUNT(*) AS c FROM raw_articles '
      'WHERE published_at < ? AND (${RetentionPolicy.protectedArticleWhere})',
      [ts],
    );
    final activeTasks = await count(
      'SELECT COUNT(*) AS c FROM task_records '
      'WHERE status IN ${RetentionPolicy.activeTaskStatuses}',
    );

    return MaintenancePreview(
      expiredCandidates: expiredCandidates,
      finishedTasks: finishedTasks,
      oldMetrics: oldMetrics,
      oldReports: oldReports,
      oldArticles: oldArticles,
      protectedReports: protectedReports,
      protectedArticles: protectedArticles,
      activeTasks: activeTasks,
      byCategory: {
        DataCategory.renewable.name: expiredCandidates,
        DataCategory.audit.name: finishedTasks + oldMetrics,
        DataCategory.userAsset.name: oldReports,
        DataCategory.renewableValuable.name: oldArticles,
      },
    );
  }

  /// 执行清理；未显式确认时拒绝任何写操作。
  ///
  /// 返回本次实际清理的数量（与 [preview] 同结构，但 protected* 为 0）。
  Future<MaintenancePreview> cleanup({
    required bool confirm,
    required DateTime cutoff,
    bool clearCandidates = true,
    bool clearFinishedTasks = true,
    bool clearMetrics = true,
    bool clearOldReports = false,
    bool clearOldArticles = false,
  }) async {
    if (!confirm) {
      throw StateError('数据清理必须先预览并获得用户确认');
    }
    final ts = cutoff.toUtc().toIso8601String();
    int candidates = 0;
    int tasks = 0;
    int metrics = 0;
    int reports = 0;
    int articles = 0;
    await _db.transaction((txn) async {
      // 在删除任何关联数据之前，基于清理前状态固定受保护文章集合，
      // 保证 dry-run 预览与实际删除数量完全一致（验收 10）。
      final protectedArticles = clearOldArticles
          ? (await txn.rawQuery(
              'SELECT article_id FROM raw_articles '
              'WHERE published_at < ? AND (${RetentionPolicy.protectedArticleWhere})',
              [ts],
            )).map((r) => r['article_id']).toList()
          : <Object?>[];

      if (clearCandidates) {
        candidates = await txn.delete(
          'agent_search_results',
          where: 'created_at < ? AND article_id IS NOT NULL',
          whereArgs: [ts],
        );
      }
      if (clearFinishedTasks) {
        tasks = await txn.rawDelete('''
          DELETE FROM task_records
          WHERE status IN ('completed','partial_success','failed','cancelled','interrupted')
            AND finished_at IS NOT NULL AND finished_at < ?''', [ts]);
      }
      if (clearMetrics) {
        metrics = await txn.delete(
          'task_metrics',
          where: 'created_at < ?',
          whereArgs: [ts],
        );
      }
      if (clearOldReports) {
        // 日报默认视为用户资产，仅在显式勾选时清理，且跳过收藏与引用行。
        reports = await txn.rawDelete('''
          DELETE FROM daily_reports
          WHERE created_at < ? AND NOT (${RetentionPolicy.protectedReportWhere})''', [ts]);
      }
      if (clearOldArticles) {
        // 保护事件、手工分类、Agent 候选与日报正文/来源引用的文章；
        // 共享来源与订阅关系不删除，仅由 ON DELETE CASCADE 精准解除关联。
        final placeholders =
            List.filled(protectedArticles.length, '?').join(',');
        final guard = protectedArticles.isEmpty
            ? ''
            : ' AND article_id NOT IN ($placeholders)';
        articles = await txn.rawDelete(
          'DELETE FROM raw_articles WHERE published_at < ?$guard',
          [ts, ...protectedArticles],
        );
      }
      final fk = await txn.rawQuery('PRAGMA foreign_key_check');
      if (fk.isNotEmpty) {
        throw StateError('清理后检测到 ${fk.length} 处外键不一致，已回滚');
      }
    });
    return MaintenancePreview(
      expiredCandidates: candidates,
      finishedTasks: tasks,
      oldMetrics: metrics,
      oldReports: reports,
      oldArticles: articles,
      byCategory: {
        DataCategory.renewable.name: candidates,
        DataCategory.audit.name: tasks + metrics,
        DataCategory.userAsset.name: reports,
        DataCategory.renewableValuable.name: articles,
      },
    );
  }

  /// 导出新闻或日报为可阅读 JSON。
  Future<String> exportNewsJson({
    DateTime? since,
    String? categoryId,
  }) async {
    final clauses = <String>[];
    final args = <Object?>[];
    if (since != null) {
      clauses.add('a.published_at >= ?');
      args.add(since.toUtc().toIso8601String());
    }
    if (categoryId != null) {
      clauses.add('EXISTS (SELECT 1 FROM article_categories ac '
          'WHERE ac.article_id = a.article_id AND ac.category_id = ?)');
      args.add(categoryId);
    }
    final where = clauses.isEmpty ? '' : 'WHERE ${clauses.join(' AND ')}';
    final rows = await _db.rawQuery('''
      SELECT a.article_id, a.title, a.canonical_url, a.summary, a.content,
             a.published_at, a.fetched_at, q.quality_score, q.scoring_version,
             (SELECT GROUP_CONCAT(sr.base_domain, ',')
              FROM article_sources src JOIN source_registry sr
                ON sr.source_id = src.source_id
              WHERE src.article_id = a.article_id) AS sources
      FROM raw_articles a
      LEFT JOIN article_quality_scores q ON q.article_id = a.article_id
      $where
      ORDER BY a.published_at DESC''', args);
    return JsonEncoder.withIndent('  ').convert({
      'exportedAt': DateTime.now().toUtc().toIso8601String(),
      'filter': {'since': since?.toUtc().toIso8601String(), 'categoryId': categoryId},
      'articles': rows,
    });
  }

  Future<String> exportReportsJson() async {
    final rows = await _db.query('daily_reports', orderBy: 'report_date DESC');
    return JsonEncoder.withIndent('  ').convert({
      'exportedAt': DateTime.now().toUtc().toIso8601String(),
      'reports': rows,
    });
  }

  /// 导出全库逻辑备份（单事务一致性快照 + 清单 + checksum）。
  Future<String> exportBackupJson() => _serialized(_exportBackupUnsynchronized);

  Future<String> _exportBackupUnsynchronized() async {
        final data = <String, List<Map<String, Object?>>>{};
        await _db.transaction((txn) async {
          // 立即建立读事务快照；此后所有表读取都来自同一逻辑时刻，
          // 即使并发写入，也不会出现跨表不一致。
          await txn.rawQuery('SELECT 1 FROM sqlite_master LIMIT 1');
          for (final table in backupTables) {
            final exists = await txn.rawQuery(
              "SELECT name FROM sqlite_master WHERE type='table' AND name = ?",
              [table],
            );
            if (exists.isEmpty) continue;
            data[table] = await txn.query(table, orderBy: 'rowid ASC');
          }
        });
        final exportedAt = DateTime.now().toUtc().toIso8601String();
        final checksum = computeBackupChecksum(data);
        final rowCounts = {
          for (final entry in data.entries) entry.key: entry.value.length,
        };
        final manifest = BackupManifest(
          formatVersion: kBackupFormatVersion,
          schemaVersion: kDbVersion,
          appVersion: kBackupAppVersion,
          exportedAt: exportedAt,
          checksumAlgorithm: kBackupChecksumAlgorithm,
          checksumEncoding: kBackupChecksumEncoding,
          checksum: checksum,
          rowCounts: rowCounts,
          tables: data.keys.toList()..sort(),
        );
        return JsonEncoder.withIndent('  ').convert({
          ...manifest.toJson(),
          'tables': data,
        });
  }

  /// 兼容入口：默认按合并语义导入，不删除备份中不存在的旧记录。
  Future<RestoreReport> importBackupJson(String raw) =>
      mergeImport(raw);

  /// 合并导入：保留现有未出现在备份中的数据，仅按主键冲突策略写入。
  Future<RestoreReport> mergeImport(
    String raw, {
    MergeConflictStrategy conflict = MergeConflictStrategy.replace,
  }) =>
      _serialized(() async {
        final doc = await _validate(raw);
        final primaryKeys = await _primaryKeys(_db);
        final order = await _insertOrder(_db);
        var inserted = 0;
        var updated = 0;
        var skipped = 0;
        await _db.transaction((txn) async {
          for (final table in order) {
            final rows = doc.tables[table];
            if (rows == null || rows.isEmpty) continue;
            final pks = primaryKeys[table] ?? const <String>[];
            for (final row in rows) {
              final existing = pks.isEmpty
                  ? 0
                  : (await _countByPrimaryKeys(txn, table, pks, row));
              if (existing == 0) {
                await txn.insert(table, row);
                inserted++;
              } else if (conflict == MergeConflictStrategy.replace) {
                await txn.insert(
                  table,
                  row,
                  conflictAlgorithm: ConflictAlgorithm.replace,
                );
                updated++;
              } else {
                skipped++;
              }
            }
          }
          await _assertIntegrity(txn);
        });
        final report = RestoreReport(
          mode: RestoreMode.merge,
          inserted: inserted,
          updated: updated,
          skipped: skipped,
          conflicts: updated + skipped,
          deleted: 0,
          schemaVersion: doc.manifest.schemaVersion,
        );
        return report;
      });

  /// 完整恢复：预备份 → 事务内按外键顺序清空并写入 → 行数/外键/完整性校验 → 提交。
  ///
  /// 任一步失败自动回滚，原数据库完整保留；不会先清空再尝试导入。
  Future<RestoreReport> fullRestore(String raw, {String? preBackupPath}) =>
      _serialized(() async {
        final doc = await _validate(raw);
        final preBackup = await _exportBackupUnsynchronized();
        String? savedPath;
        final sink = _preBackupSink;
        if (sink != null) {
          await sink(preBackup);
          savedPath = preBackupPath ?? 'memory';
        } else {
          final target = preBackupPath ??
              '${_db.path}.pre_restore_'
              '${DateTime.now().toUtc().toIso8601String().replaceAll(':', '-')}.json';
          await File(target).writeAsString(preBackup, encoding: utf8);
          savedPath = target;
        }

        final insertOrder = await _insertOrder(_db);
        final deleteOrder = insertOrder.reversed.toList();
        var deleted = 0;
        await _db.transaction((txn) async {
          for (final table in deleteOrder) {
            final exists = await txn.rawQuery(
              "SELECT name FROM sqlite_master WHERE type='table' AND name = ?",
              [table],
            );
            if (exists.isEmpty) continue;
            deleted += await txn.delete(table);
          }
          for (final table in insertOrder) {
            final rows = doc.tables[table];
            if (rows == null || rows.isEmpty) continue;
            for (final row in rows) {
              await txn.insert(table, row);
            }
            final count = (await txn.rawQuery(
              'SELECT COUNT(*) AS c FROM "$table"',
            )).first['c'] as num;
            if (count != rows.length) {
              throw StateError(
                '表 $table 行数校验失败：期望 ${rows.length}，实际 $count，已回滚',
              );
            }
          }
          await _assertIntegrity(txn);
        });
        return RestoreReport(
          mode: RestoreMode.full,
          inserted: doc.tables.values.fold<int>(0, (sum, rows) => sum + rows.length),
          updated: 0,
          skipped: 0,
          conflicts: 0,
          deleted: deleted,
          schemaVersion: doc.manifest.schemaVersion,
          preBackupPath: savedPath,
        );
      });

  Future<BackupDocument> _validate(String raw) async {
    final columns = <String, List<String>>{};
    for (final table in backupTables) {
      final exists = await _db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name = ?",
        [table],
      );
      if (exists.isEmpty) continue;
      final info = await _db.rawQuery('PRAGMA table_info("$table")');
      columns[table] = info.map((r) => r['name'] as String).toList();
    }
    return validateBackup(
      raw,
      currentColumns: columns,
      allowedTables: backupTables.toSet(),
    );
  }

  Future<Map<String, List<String>>> _primaryKeys(DatabaseExecutor db) async {
    final result = <String, List<String>>{};
    for (final table in backupTables) {
      final info = await db.rawQuery('PRAGMA table_info("$table")');
      final pks = info
          .where((r) => ((r['pk'] as int?) ?? 0) > 0)
          .map((r) => r['name'] as String)
          .toList();
      result[table] = pks;
    }
    return result;
  }

  Future<int> _countByPrimaryKeys(
    DatabaseExecutor txn,
    String table,
    List<String> pks,
    Map<String, Object?> row,
  ) async {
    final where = pks.map((k) => '"$k" = ?').join(' AND ');
    final args = pks.map((k) => row[k]).toList();
    final rows = await txn.rawQuery(
      'SELECT COUNT(*) AS c FROM "$table" WHERE $where',
      args,
    );
    return (rows.first['c'] as num?)?.toInt() ?? 0;
  }

  /// 依据 PRAGMA foreign_key_list 计算外键拓扑顺序（父表在前）。
  Future<List<String>> _insertOrder(DatabaseExecutor db) async {
    final existing = <String>[];
    for (final table in backupTables) {
      final rows = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name = ?",
        [table],
      );
      if (rows.isNotEmpty) existing.add(table);
    }
    final deps = <String, Set<String>>{};
    for (final table in existing) {
      final fks = await db.rawQuery('PRAGMA foreign_key_list("$table")');
      deps[table] = {
        for (final fk in fks)
          if (existing.contains(fk['table'])) fk['table'] as String,
      };
    }
    final remaining = existing.toSet();
    final ordered = <String>[];
    while (remaining.isNotEmpty) {
      final ready = remaining
          .where((t) => (deps[t] ?? const <String>{})
              .where((d) => d != t && remaining.contains(d))
              .isEmpty)
          .toList()
        ..sort();
      if (ready.isEmpty) {
        // 理论上不存在非自引用的循环依赖；防御性按字典序推进，交由 SQLite 报告。
        ready.add(remaining.reduce((a, b) => a.compareTo(b) < 0 ? a : b));
      }
      for (final table in ready) {
        ordered.add(table);
        remaining.remove(table);
      }
    }
    return ordered;
  }

  Future<void> _assertIntegrity(DatabaseExecutor txn) async {
    final fk = await txn.rawQuery('PRAGMA foreign_key_check');
    if (fk.isNotEmpty) {
      throw StateError('恢复后检测到 ${fk.length} 处外键不一致，已回滚');
    }
    final integrity = await txn.rawQuery('PRAGMA integrity_check');
    if (integrity.length != 1 || integrity.first.values.first != 'ok') {
      throw StateError('数据库完整性校验失败，已回滚');
    }
  }
}

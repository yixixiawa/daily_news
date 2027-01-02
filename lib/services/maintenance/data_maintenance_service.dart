import 'dart:convert';

import 'package:sqflite/sqflite.dart';

/// 数据清理预览（§7.2 F）：所有清理必须先预览、再确认。
class MaintenancePreview {
  const MaintenancePreview({
    this.expiredCandidates = 0,
    this.finishedTasks = 0,
    this.oldMetrics = 0,
    this.oldReports = 0,
    this.oldArticles = 0,
  });

  final int expiredCandidates;
  final int finishedTasks;
  final int oldMetrics;
  final int oldReports;
  final int oldArticles;

  int get total =>
      expiredCandidates + finishedTasks + oldMetrics + oldReports + oldArticles;
}

/// 数据管理与备份服务（§7.2 F）。
///
/// 备份采用跨表 JSON 快照，避免 WAL 模式下直接复制数据库文件损坏；
/// 恢复在单事务中按外键顺序导入并校验 foreign_key_check；
/// 清理绝不删除共享来源与订阅关系，只清理可再生的候选/日志或按保留策略清理过期正文。
class DataMaintenanceService {
  DataMaintenanceService(this._db);

  final Database _db;

  static const _backupTables = [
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

  Future<MaintenancePreview> preview({required DateTime cutoff}) async {
    final ts = cutoff.toUtc().toIso8601String();
    Future<int> count(String sql, [List<Object?> args = const []]) async {
      final rows = await _db.rawQuery(sql, args);
      return (rows.first['c'] as num?)?.toInt() ?? 0;
    }

    return MaintenancePreview(
      expiredCandidates: await count(
          'SELECT COUNT(*) AS c FROM agent_search_results '
          'WHERE created_at < ? AND article_id IS NOT NULL', [ts]),
      finishedTasks: await count(
          "SELECT COUNT(*) AS c FROM task_records "
          "WHERE status IN ('completed','failed','cancelled','interrupted') AND created_at < ?",
          [ts]),
      oldMetrics: await count(
          'SELECT COUNT(*) AS c FROM task_metrics WHERE created_at < ?', [ts]),
      oldReports: await count(
          'SELECT COUNT(*) AS c FROM daily_reports WHERE created_at < ?', [ts]),
      oldArticles: await count(
          'SELECT COUNT(*) AS c FROM raw_articles WHERE published_at < ?', [ts]),
    );
  }

  /// 执行清理；未显式确认时拒绝任何写操作。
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
    final before = await preview(cutoff: cutoff);
    final ts = cutoff.toUtc().toIso8601String();
    await _db.transaction((txn) async {
      if (clearCandidates) {
        await txn.delete('agent_search_results',
            where: 'created_at < ? AND article_id IS NOT NULL', whereArgs: [ts]);
      }
      if (clearFinishedTasks) {
        await txn.rawDelete('''
          DELETE FROM task_records
          WHERE status IN ('completed','partial_success','failed','cancelled','interrupted')
            AND finished_at IS NOT NULL AND finished_at < ?''', [ts]);
      }
      if (clearMetrics) {
        await txn.delete('task_metrics',
            where: 'created_at < ?', whereArgs: [ts]);
      }
      if (clearOldReports) {
        await txn.delete('daily_reports',
            where: 'created_at < ?', whereArgs: [ts]);
      }
      if (clearOldArticles) {
        // 仅过期文章正文；共享来源与订阅关系通过 ON DELETE CASCADE 精准解除，
        // source_registry / source_endpoints / subscription_profiles 完全保留。
        await txn.delete('raw_articles',
            where: 'published_at < ?', whereArgs: [ts]);
      }
    });
    return before;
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
    final rows = await _db.query('daily_reports', orderBy: 'date DESC');
    return JsonEncoder.withIndent('  ').convert({
      'exportedAt': DateTime.now().toUtc().toIso8601String(),
      'reports': rows,
    });
  }

  /// 导出全库逻辑备份。
  Future<String> exportBackupJson() async {
    final data = <String, List<Map<String, Object?>>>{};
    for (final table in _backupTables) {
      final exists = await _db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name = ?",
        [table],
      );
      if (exists.isEmpty) continue;
      data[table] = await _db.query(table);
    }
    return JsonEncoder.withIndent('  ').convert({
      'format': 'daily_news_backup_v1',
      'createdAt': DateTime.now().toUtc().toIso8601String(),
      'tables': data,
    });
  }

  /// 从 JSON 备份恢复；按外键顺序写入单事务，并校验外键完整性。
  Future<void> importBackupJson(String raw) async {
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    if (decoded['format'] != 'daily_news_backup_v1') {
      throw FormatException('不支持的备份格式');
    }
    final tables = decoded['tables'] as Map<String, dynamic>;
    await _db.transaction((txn) async {
      for (final table in _backupTables) {
        final rows = tables[table] as List<dynamic>?;
        if (rows == null || rows.isEmpty) continue;
        for (final row in rows) {
          await txn.insert(
            table,
            Map<String, Object?>.from(row as Map),
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
      }
      final fk = await txn.rawQuery('PRAGMA foreign_key_check');
      if (fk.isNotEmpty) {
        throw StateError('备份恢复后检测到 ${fk.length} 处外键不一致，已回滚');
      }
    });
  }
}

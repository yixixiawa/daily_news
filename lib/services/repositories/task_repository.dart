import 'package:sqflite/sqflite.dart';

import '../../models/task/task_record.dart';

/// 任务状态持久化 Repository（§2.3 / §2.4 / §2.8）。
///
/// 所有队列状态变化均落库，应用重启后可由 [TaskRecoveryService] 识别遗留
/// running/queued 任务；去重键通过唯一部分索引保证同一时间槽不会重复执行。
class TaskRepository {
  TaskRepository(this._db);

  final Database _db;

  Future<void> upsert(TaskRecord record) async {
    await _db.insert(
      'task_records',
      record.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<TaskRecord?> get(String taskId) async {
    final rows = await _db.query(
      'task_records',
      where: 'task_id = ?',
      whereArgs: [taskId],
      limit: 1,
    );
    return rows.isEmpty ? null : TaskRecord.fromMap(rows.first);
  }

  Future<bool> hasActiveDedupe(String dedupeKey) async {
    if (dedupeKey.isEmpty) return false;
    final rows = await _db.rawQuery(
      '''
      SELECT 1 FROM task_records
      WHERE dedupe_key = ? AND status IN ('pending','queued','running')
      LIMIT 1''',
      [dedupeKey],
    );
    return rows.isNotEmpty;
  }

  Future<List<TaskRecord>> list({
    TaskStatus? status,
    TaskType? type,
    int limit = 50,
    int offset = 0,
  }) async {
    final clauses = <String>[];
    final args = <Object?>[];
    if (status != null) {
      clauses.add('status = ?');
      args.add(status.value);
    }
    if (type != null) {
      clauses.add('task_type = ?');
      args.add(type.value);
    }
    final rows = await _db.query(
      'task_records',
      where: clauses.isEmpty ? null : clauses.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: 'created_at DESC',
      limit: limit,
      offset: offset,
    );
    return rows.map(TaskRecord.fromMap).toList();
  }

  /// 查询所有未完成（pending/queued/running）记录，供按类型恢复策略使用。
  Future<List<TaskRecord>> listActive() async {
    final rows = await _db.query(
      'task_records',
      where: "status IN ('pending','queued','running')",
      orderBy: 'created_at ASC',
    );
    return rows.map(TaskRecord.fromMap).toList();
  }

  Future<int> markInterrupted({
    String? reason,
    DateTime? now,
  }) async {
    final at = (now ?? DateTime.now().toUtc()).toIso8601String();
    return _db.rawUpdate(
      '''
      UPDATE task_records
      SET status = 'interrupted',
          error = ?,
          finished_at = ?
      WHERE status IN ('pending','queued','running')''',
      [reason ?? '应用重启，任务被中断', at],
    );
  }

  /// 仅清理指定日期之前的终态任务；活跃任务不会被误删。
  Future<int> deleteFinishedBefore(DateTime cutoff, {int keepLatest = 200}) async {
    final rows = await _db.rawQuery(
      '''
      SELECT task_id FROM task_records
      WHERE status IN ('completed','partial_success','failed','cancelled','interrupted')
        AND finished_at IS NOT NULL AND finished_at < ?
      ORDER BY finished_at DESC
      LIMIT -1 OFFSET ?''',
      [cutoff.toUtc().toIso8601String(), keepLatest],
    );
    final ids = [for (final r in rows) r['task_id'] as String];
    if (ids.isEmpty) return 0;
    var deleted = 0;
    const chunk = 400;
    for (var i = 0; i < ids.length; i += chunk) {
      final part = ids.sublist(i, i + chunk > ids.length ? ids.length : i + chunk);
      final marks = List.filled(part.length, '?').join(',');
      deleted += await _db.rawDelete(
        'DELETE FROM task_records WHERE task_id IN ($marks)',
        part,
      );
    }
    return deleted;
  }
}

import 'package:sqflite/sqflite.dart';

import '../../core/ids.dart';
import '../../core/log.dart';
import '../../models/scheduled_task_run.dart';
import '../../models/subscription_schedule.dart';

/// 订阅调度配置与任务执行记录 Repository。
///
/// 定时任务去重依赖数据库唯一索引 `(schedule_id, scheduled_slot)`（非空槽位），
/// 手动执行与手动覆盖记录使用空槽位，不阻挡用户多次手动执行。
class ScheduleRepository {
  ScheduleRepository(this._db);

  final Database _db;

  Future<List<SubscriptionSchedule>> getAll({String? subscriptionId}) async {
    final rows = subscriptionId == null
        ? await _db.query('subscription_schedules', orderBy: 'created_at ASC')
        : await _db.query(
            'subscription_schedules',
            where: 'subscription_id = ?',
            whereArgs: [subscriptionId],
            orderBy: 'created_at ASC',
          );
    return rows.map(SubscriptionSchedule.fromMap).toList();
  }

  Future<SubscriptionSchedule?> getById(String scheduleId) async {
    final rows = await _db.query(
      'subscription_schedules',
      where: 'schedule_id = ?',
      whereArgs: [scheduleId],
      limit: 1,
    );
    return rows.isEmpty ? null : SubscriptionSchedule.fromMap(rows.first);
  }

  /// 按「订阅 + 来源范围」读取唯一调度；sourceId 为 null 表示整个订阅。
  Future<SubscriptionSchedule?> getByScope(
    String subscriptionId,
    String? sourceId,
  ) async {
    final rows = await _db.query(
      'subscription_schedules',
      where: sourceId == null
          ? 'subscription_id = ? AND source_id IS NULL'
          : 'subscription_id = ? AND source_id = ?',
      whereArgs: sourceId == null
          ? [subscriptionId]
          : [subscriptionId, sourceId],
      limit: 1,
    );
    return rows.isEmpty ? null : SubscriptionSchedule.fromMap(rows.first);
  }

  /// 同一订阅 + 来源范围只保留一条配置：存在则更新，不存在则插入。
  Future<SubscriptionSchedule> upsert(SubscriptionSchedule schedule) async {
    schedule.validate();
    late SubscriptionSchedule saved;
    await AppLog.trace(Layers.db, 'ScheduleRepository.upsert', () async {
      await _db.transaction((txn) async {
        final sub = await txn.query(
          'subscription_profiles',
          columns: ['subscription_id'],
          where: 'subscription_id = ?',
          whereArgs: [schedule.subscriptionId],
          limit: 1,
        );
        if (sub.isEmpty) throw StateError('订阅方案不存在或已被删除');
        if (schedule.sourceId != null) {
          final linked = await txn.query(
            'subscription_sources',
            columns: ['source_id'],
            where: 'subscription_id = ? AND source_id = ?',
            whereArgs: [schedule.subscriptionId, schedule.sourceId],
            limit: 1,
          );
          if (linked.isEmpty) {
            throw StateError('该信息源不属于此订阅方案，无法单独调度');
          }
        }
        final existing = await txn.query(
          'subscription_schedules',
          columns: ['schedule_id'],
          where: schedule.sourceId == null
              ? 'subscription_id = ? AND source_id IS NULL'
              : 'subscription_id = ? AND source_id = ?',
          whereArgs: schedule.sourceId == null
              ? [schedule.subscriptionId]
              : [schedule.subscriptionId, schedule.sourceId],
          limit: 1,
        );
        if (existing.isEmpty) {
          await txn.insert('subscription_schedules', schedule.toMap());
          saved = schedule;
        } else {
          final existingId = existing.first['schedule_id'] as String;
          final map = schedule.toMap();
          map['schedule_id'] = existingId;
          await txn.update(
            'subscription_schedules',
            map,
            where: 'schedule_id = ?',
            whereArgs: [existingId],
          );
          saved = SubscriptionSchedule.fromMap(map);
        }
        // 订阅级调度同步到方案摘要字段，来源级调度不影响订阅摘要。
        if (schedule.sourceId == null) {
          await txn.rawUpdate(
            'UPDATE subscription_profiles '
            'SET schedule = ?, config_version = config_version + 1, '
            'updated_at = ? WHERE subscription_id = ?',
            [
              schedule.frequency.value,
              DateTime.now().toUtc().toIso8601String(),
              schedule.subscriptionId,
            ],
          );
        }
      });
    }, detail: schedule.scheduleId);
    return saved;
  }

  Future<void> setEnabled(String scheduleId, bool enabled) async {
    final changed = await _db.update(
      'subscription_schedules',
      {
        'enabled': enabled ? 1 : 0,
        'updated_at': DateTime.now().toIso8601String(),
      },
      where: 'schedule_id = ?',
      whereArgs: [scheduleId],
    );
    if (changed == 0) throw StateError('调度计划不存在或已被删除');
  }

  Future<void> delete(String scheduleId) async {
    await _db.delete(
      'subscription_schedules',
      where: 'schedule_id = ?',
      whereArgs: [scheduleId],
    );
  }

  /// 手动任务开始：在同一个事务内写入手动执行记录、取消同范围的待重试任务，
  /// 并为当前时间槽写入手动覆盖占位。这样即使中途失败，也不会留下半截状态。
  Future<void> startManualRun(
    ScheduledTaskRun run,
    List<ManualOverrideSlot> overrides,
  ) async {
    await _db.transaction((txn) async {
      await txn.insert('scheduled_task_runs', run.toMap());
      for (final override in overrides) {
        // 手动已执行，旧的待重试任务不再自动重试。
        await txn.update(
          'scheduled_task_runs',
          {
            'status': TaskRunStatus.cancelled.value,
            'finished_at': run.startedAt.toUtc().toIso8601String(),
            'next_retry_at': null,
            'error': '已由手动执行覆盖',
          },
          where: 'schedule_id = ? AND status = ?',
          whereArgs: [override.scheduleId, TaskRunStatus.retryPending.value],
        );
        // 若当前时间槽已有运行/完成记录，保留原记录；否则写入占位防止自动调度重复。
        await txn.insert('scheduled_task_runs', {
          'run_id': newLocalId('run'),
          'schedule_id': override.scheduleId,
          'subscription_id': run.subscriptionId,
          'source_id': override.sourceId,
          'trigger': TaskRunTrigger.manualOverride.value,
          'scheduled_slot': override.slot,
          'status': TaskRunStatus.skipped.value,
          'attempts': 0,
          'max_attempts': 0,
          'started_at': run.startedAt.toUtc().toIso8601String(),
          'finished_at': run.startedAt.toUtc().toIso8601String(),
          'error': '已由手动执行覆盖',
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
      }
    });
  }

  /// 原子占位：同一调度同一时间槽仅允许成功一次。
  /// 空槽位（手动执行）每次都会插入新记录。
  Future<bool> claimRun(ScheduledTaskRun run) async {
    return _db.transaction((txn) async {
      if (run.scheduledSlot.isNotEmpty) {
        final existing = await txn.query(
          'scheduled_task_runs',
          columns: ['run_id'],
          where: 'schedule_id = ? AND scheduled_slot = ?',
          whereArgs: [run.scheduleId, run.scheduledSlot],
          limit: 1,
        );
        if (existing.isNotEmpty) return false;
      }
      try {
        await txn.insert('scheduled_task_runs', run.toMap());
        return true;
      } on DatabaseException catch (e) {
        // 并发调度器同时抢占同一时间槽时，由唯一索引兜底判定为未抢到。
        if (e.toString().toLowerCase().contains('unique constraint')) {
          return false;
        }
        rethrow;
      }
    });
  }

  Future<void> updateRun(ScheduledTaskRun run) async {
    await _db.update(
      'scheduled_task_runs',
      run.toMap(),
      where: 'run_id = ?',
      whereArgs: [run.runId],
    );
  }

  /// 将等待重试的任务原子切换为运行中，防止两个调度器实例同时重试。
  Future<bool> claimRetry(String runId, DateTime startedAt) async {
    final changed = await _db.rawUpdate(
      '''
      UPDATE scheduled_task_runs
      SET status = ?, attempts = attempts + 1, started_at = ?, next_retry_at = NULL
      WHERE run_id = ? AND status = ?
      ''',
      [
        TaskRunStatus.running.value,
        startedAt.toUtc().toIso8601String(),
        runId,
        TaskRunStatus.retryPending.value,
      ],
    );
    return changed == 1;
  }

  Future<ScheduledTaskRun?> getRun(String runId) async {
    final rows = await _db.query(
      'scheduled_task_runs',
      where: 'run_id = ?',
      whereArgs: [runId],
      limit: 1,
    );
    return rows.isEmpty ? null : ScheduledTaskRun.fromMap(rows.first);
  }

  Future<List<ScheduledTaskRun>> getRunsForSubscription(
    String subscriptionId, {
    int limit = 50,
  }) async {
    final rows = await _db.query(
      'scheduled_task_runs',
      where: 'subscription_id = ? AND trigger != ?',
      whereArgs: [subscriptionId, TaskRunTrigger.manualOverride.value],
      orderBy: 'started_at DESC',
      limit: limit,
    );
    return rows.map(ScheduledTaskRun.fromMap).toList();
  }

  Future<List<ScheduledTaskRun>> getDueRetries(DateTime now) async {
    final rows = await _db.query(
      'scheduled_task_runs',
      where: 'status = ? AND next_retry_at IS NOT NULL AND next_retry_at <= ?',
      whereArgs: [
        TaskRunStatus.retryPending.value,
        now.toUtc().toIso8601String(),
      ],
      orderBy: 'next_retry_at ASC',
    );
    return rows.map(ScheduledTaskRun.fromMap).toList();
  }
}

/// 手动执行时需要覆盖的调度时间槽（整个订阅执行时包含订阅级与来源级调度）。
class ManualOverrideSlot {
  const ManualOverrideSlot({
    required this.scheduleId,
    required this.slot,
    required this.sourceId,
  });

  final String scheduleId;
  final String slot;
  final String? sourceId;
}

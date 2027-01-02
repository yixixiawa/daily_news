import 'dart:async';

import '../../core/ids.dart';
import '../../core/log.dart';
import '../../models/scheduled_task_run.dart';
import '../../models/subscription_schedule.dart';
import '../../models/task/task_record.dart';
import '../repositories/schedule_repository.dart';
import '../repositories/subscription_repository.dart';
import '../task/task_orchestrator.dart';

/// 一次调度或手动执行的任务上下文。
class ScheduleExecutionContext {
  const ScheduleExecutionContext({
    required this.subscriptionId,
    required this.trigger,
    required this.now,
    this.sourceId,
    this.scheduleId,
  });

  final String subscriptionId;

  /// null 表示整个订阅；非空表示只执行该来源。
  final String? sourceId;
  final String? scheduleId;
  final TaskRunTrigger trigger;
  final DateTime now;
}

/// 调度任务执行器返回的真实结果。
class ScheduleExecutionResult {
  const ScheduleExecutionResult({
    required this.status,
    this.inserted = 0,
    this.updated = 0,
    this.filtered = 0,
    this.requests = 0,
    this.error,
  });

  final TaskRunStatus status;
  final int inserted;
  final int updated;
  final int filtered;
  final int requests;
  final String? error;
}

typedef ScheduleTaskRunner = Future<ScheduleExecutionResult> Function(
  ScheduleExecutionContext context,
);

/// 多订阅调度器：
/// - 同一时间槽通过数据库唯一索引保证只自动执行一次；
/// - 同一订阅的自动/重试/手动任务串行执行，不同订阅互不阻塞；
/// - 手动执行会覆盖当前时间槽的自动调度，避免重复与竞争；
/// - 失败任务按 [retryDelay] 延迟重试，最多 [maxAttempts] 次；
/// - 仅 WiFi 调度在非 WiFi 网络下跳过且不占用时间槽。
class SubscriptionScheduler {
  SubscriptionScheduler({
    required this.schedules,
    required this.subscriptions,
    required this.runner,
    DateTime Function()? clock,
    this.retryDelay = const Duration(minutes: 5),
    this.maxAttempts = 2,
    this.orchestrator,
  }) : _clock = clock ?? DateTime.now;

  final ScheduleRepository schedules;
  final SubscriptionRepository subscriptions;
  final ScheduleTaskRunner runner;

  /// P3.1-D：接入统一任务队列后，认领的时间槽只投递任务，不在此直接执行采集。
  final TaskOrchestrator? orchestrator;
  final Duration retryDelay;
  final int maxAttempts;
  final DateTime Function() _clock;

  static final Map<String, Future<void>> _locks = {};

  /// 检查并执行当前到期（含到期重试）的任务；返回本次实际处理的任务记录。
  Future<List<ScheduledTaskRun>> runDue(
    DateTime now, {
    NetworkCondition network = NetworkCondition.wifi,
  }) async {
    final processed = <ScheduledTaskRun>[];
    final enabledSubscriptions = await subscriptions.getAll(
      includeDisabled: false,
    );
    final enabledIds = {
      for (final item in enabledSubscriptions) item.profile.subscriptionId,
    };
    if (enabledIds.isEmpty) return processed;

    final allSchedules = await schedules.getAll();
    for (final schedule in allSchedules) {
      if (!enabledIds.contains(schedule.subscriptionId)) continue;
      if (!schedule.enabled) continue;
      if (schedule.frequency == ScheduleFrequency.manual) continue;
      if (schedule.networkRequirement == NetworkRequirement.wifi &&
          network != NetworkCondition.wifi) {
        continue;
      }
      if (!schedule.isDueAt(now)) continue;
      final slot = schedule.slotFor(now);
      if (slot == null) continue;
      final run = ScheduledTaskRun(
        runId: newLocalId('run'),
        scheduleId: schedule.scheduleId,
        subscriptionId: schedule.subscriptionId,
        sourceId: schedule.sourceId,
        trigger: TaskRunTrigger.scheduled,
        scheduledSlot: slot,
        status: TaskRunStatus.running,
        attempts: 1,
        maxAttempts: maxAttempts,
        startedAt: now,
      );
      final claimed = await schedules.claimRun(run);
      if (!claimed) continue;
      final finished = await _withLock(run.subscriptionId, () async {
        if (!await _stillEnabled(schedule)) {
          return _finishWithoutRun(
            run,
            TaskRunStatus.skipped,
            now,
            '订阅或调度已暂停/删除',
          );
        }
        return _execute(
          run,
          ScheduleExecutionContext(
            subscriptionId: run.subscriptionId,
            sourceId: run.sourceId,
            scheduleId: run.scheduleId,
            trigger: TaskRunTrigger.scheduled,
            now: now,
          ),
        );
      });
      processed.add(finished);
    }

    final dueRetries = await schedules.getDueRetries(now);
    for (final retry in dueRetries) {
      if (!enabledIds.contains(retry.subscriptionId)) continue;
      final schedule = retry.scheduleId == null
          ? null
          : await schedules.getById(retry.scheduleId!);
      if (schedule != null) {
        if (!schedule.enabled) continue;
        if (schedule.networkRequirement == NetworkRequirement.wifi &&
            network != NetworkCondition.wifi) {
          continue;
        }
      }
      final finished = await _withLock(retry.subscriptionId, () async {
        final claimed = await schedules.claimRetry(retry.runId, now);
        if (!claimed) return null;
        final fresh = await schedules.getRun(retry.runId);
        if (fresh == null) return null;
        if (schedule != null && !await _stillEnabled(schedule)) {
          return _finishWithoutRun(
            fresh,
            TaskRunStatus.skipped,
            now,
            '订阅或调度已暂停/删除',
          );
        }
        return _execute(
          fresh,
          ScheduleExecutionContext(
            subscriptionId: fresh.subscriptionId,
            sourceId: fresh.sourceId,
            scheduleId: fresh.scheduleId,
            trigger: TaskRunTrigger.retry,
            now: now,
          ),
        );
      });
      if (finished != null) processed.add(finished);
    }
    return processed;
  }

  /// 手动立即执行：不受调度时间/网络条件限制，与自动任务共用订阅锁；
  /// 手动执行会取消同范围的待重试任务并覆盖当前时间槽的自动调度。
  /// 只手动执行单个来源时，不会覆盖整个订阅的自动调度。
  Future<ScheduledTaskRun> runNow(
    String subscriptionId, {
    String? sourceId,
    DateTime? now,
  }) async {
    final at = now ?? _clock();
    final subscription = await subscriptions.getById(subscriptionId);
    if (subscription == null) throw StateError('订阅方案不存在或已被删除');
    if (sourceId != null &&
        !subscription.sources.any((item) => item.source.sourceId == sourceId)) {
      throw StateError('该信息源不属于此订阅方案');
    }
    return _withLock(subscriptionId, () async {
      final allSchedules = await schedules.getAll(
        subscriptionId: subscriptionId,
      );
      final overrides = <ManualOverrideSlot>[];
      for (final schedule in allSchedules) {
        if (!schedule.isScheduled) continue;
        if (sourceId != null && schedule.sourceId != sourceId) continue;
        final slot = schedule.slotFor(at);
        if (slot == null) continue;
        overrides.add(
          ManualOverrideSlot(
            scheduleId: schedule.scheduleId,
            slot: slot,
            sourceId: schedule.sourceId,
          ),
        );
      }
      final run = ScheduledTaskRun(
        runId: newLocalId('run'),
        subscriptionId: subscriptionId,
        sourceId: sourceId,
        trigger: TaskRunTrigger.manual,
        scheduledSlot: '',
        status: TaskRunStatus.running,
        attempts: 1,
        maxAttempts: 1,
        startedAt: at,
      );
      await schedules.startManualRun(run, overrides);
      return _execute(
        run,
        ScheduleExecutionContext(
          subscriptionId: subscriptionId,
          sourceId: sourceId,
          trigger: TaskRunTrigger.manual,
          now: at,
        ),
      );
    });
  }

  TaskRunStatus _taskStatusToRunStatus(TaskStatus status) => switch (status) {
    TaskStatus.completed => TaskRunStatus.completed,
    TaskStatus.partialSuccess => TaskRunStatus.partialSuccess,
    TaskStatus.cancelled => TaskRunStatus.cancelled,
    TaskStatus.interrupted => TaskRunStatus.failed,
    _ => TaskRunStatus.failed,
  };

  Future<bool> _stillEnabled(SubscriptionSchedule schedule) async {
    final subscription = await subscriptions.getById(schedule.subscriptionId);
    if (subscription == null || !subscription.profile.enabled) return false;
    final latest = await schedules.getById(schedule.scheduleId);
    return latest != null && latest.enabled;
  }

  Future<ScheduledTaskRun> _execute(
    ScheduledTaskRun run,
    ScheduleExecutionContext context,
  ) async {
    ScheduleExecutionResult result;
    try {
      final queue = orchestrator;
      if (queue != null) {
        // §2.7：调度器只负责发现与原子认领，实际执行投递统一队列。
        final task = await queue.submitAndWait(
          TaskCommand(
            type: TaskType.subscriptionCollection,
            dedupeKey: 'slot:${run.runId}',
            subscriptionId: context.subscriptionId,
            sourceId: context.sourceId,
            payload: {
              'runId': run.runId,
              'trigger': context.trigger.value,
              'scheduledAt': context.now.toUtc().toIso8601String(),
            },
          ),
        );
        final inserted =
            int.tryParse('${task.resultSummary['inserted'] ?? 0}') ?? 0;
        final updated =
            int.tryParse('${task.resultSummary['updated'] ?? 0}') ?? 0;
        final filtered =
            int.tryParse('${task.resultSummary['filtered'] ?? 0}') ?? 0;
        final requests =
            int.tryParse('${task.resultSummary['requests'] ?? 0}') ?? 0;
        result = ScheduleExecutionResult(
          status: _taskStatusToRunStatus(task.status),
          inserted: inserted,
          updated: updated,
          filtered: filtered,
          requests: requests,
          error: task.error,
        );
      } else {
        result = await runner(context);
      }
    } catch (e, st) {
      AppLog.fail(Layers.collector, 'SubscriptionScheduler.execute', e, st);
      result = ScheduleExecutionResult(
        status: TaskRunStatus.failed,
        error: '$e',
      );
    }
    var status = result.status;
    if (status == TaskRunStatus.running) status = TaskRunStatus.failed;
    final retryable =
        (run.trigger == TaskRunTrigger.scheduled ||
            run.trigger == TaskRunTrigger.retry) &&
        status == TaskRunStatus.failed &&
        run.attempts < run.maxAttempts;
    final nextRetryAt = retryable ? context.now.add(retryDelay) : null;
    final finished = ScheduledTaskRun(
      runId: run.runId,
      scheduleId: run.scheduleId,
      subscriptionId: run.subscriptionId,
      sourceId: run.sourceId,
      trigger: run.trigger,
      scheduledSlot: run.scheduledSlot,
      status: retryable ? TaskRunStatus.retryPending : status,
      attempts: run.attempts,
      maxAttempts: run.maxAttempts,
      startedAt: run.startedAt,
      finishedAt: retryable ? null : context.now,
      nextRetryAt: nextRetryAt,
      error: result.error,
      articlesInserted: result.inserted,
      articlesUpdated: result.updated,
      articlesFiltered: result.filtered,
      requestsMade: result.requests,
    );
    await schedules.updateRun(finished);
    return finished;
  }

  Future<ScheduledTaskRun> _finishWithoutRun(
    ScheduledTaskRun run,
    TaskRunStatus status,
    DateTime now,
    String reason,
  ) async {
    final finished = ScheduledTaskRun(
      runId: run.runId,
      scheduleId: run.scheduleId,
      subscriptionId: run.subscriptionId,
      sourceId: run.sourceId,
      trigger: run.trigger,
      scheduledSlot: run.scheduledSlot,
      status: status,
      attempts: run.attempts,
      maxAttempts: run.maxAttempts,
      startedAt: run.startedAt,
      finishedAt: now,
      error: reason,
    );
    await schedules.updateRun(finished);
    return finished;
  }

  Future<T> _withLock<T>(String subscriptionId, Future<T> Function() action) {
    final previous = _locks[subscriptionId] ?? Future<void>.value();
    final completer = Completer<void>();
    _locks[subscriptionId] = completer.future;
    return previous.catchError((_) {}).then((_) async {
      try {
        return await action();
      } finally {
        completer.complete();
        if (identical(_locks[subscriptionId], completer.future)) {
          _locks.remove(subscriptionId);
        }
      }
    });
  }
}

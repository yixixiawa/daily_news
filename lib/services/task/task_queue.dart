import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/errors/error_classification.dart';
import '../../core/ids.dart';
import '../../core/log.dart';
import '../../core/task/task_cancellation.dart';
import '../../core/task/task_state_machine.dart';
import '../../models/task/task_record.dart';
import '../repositories/task_repository.dart';
import 'task_executor.dart';

/// 有界异步任务队列配置（§2.3 初值，均可调整）。
class TaskQueueConfig {
  const TaskQueueConfig({
    this.maxConcurrentTasks = 3,
    this.maxPerSubscription = 2,
    this.maxQueued = 100,
    this.sourceCooldown = Duration.zero,
    this.retryBaseDelay = const Duration(milliseconds: 200),
  });

  final int maxConcurrentTasks;
  final int maxPerSubscription;
  final int maxQueued;
  final Duration sourceCooldown;
  final Duration retryBaseDelay;
}

class _RunningTask {
  _RunningTask(this.command, this.record, this.token, this.completer);

  final TaskCommand command;
  TaskRecord record;
  final TaskCancellationToken token;
  final Completer<TaskRecord> completer;
}

/// 有界并发任务队列：全局/订阅并发上限、优先级与公平性、来源冷却、
/// 去重键、单任务超时、取消、受控重试与持久化状态（§2.2–§2.3 / P9.1）。
class TaskQueue extends ChangeNotifier {
  TaskQueue({
    required this.executor,
    this.repository,
    this.config = const TaskQueueConfig(),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final TaskExecutor executor;
  final TaskRepository? repository;
  final TaskQueueConfig config;
  final DateTime Function() _now;

  final List<TaskCommand> _pending = [];
  final Map<String, _RunningTask> _running = {};
  final Map<String, Completer<TaskRecord>> _waiters = {};
  final Map<String, DateTime> _lastSourceStart = {};
  bool _pumping = false;
  bool _closed = false;
  bool _disposed = false;
  int _persistenceErrors = 0;
  Future<void> _persistChain = Future.value();
  Timer? _cooldownTimer;

  /// 持久化写入异常计数，供可观测性检查（异常同时进入 AppLog.fail）。
  int get persistenceErrorCount => _persistenceErrors;
  bool get isClosed => _closed;

  List<TaskRecord> get runningRecords =>
      [for (final item in _running.values) item.record];

  List<TaskViewState> get activeTasks => [
    for (final item in _running.values)
      TaskViewState(
        taskId: item.command.taskId,
        type: item.command.type,
        status: item.record.status,
        subscriptionId: item.command.subscriptionId,
        sourceId: item.command.sourceId,
        progressLabel: item.record.progressLabel,
        error: item.record.error,
        attempts: item.record.attempts,
      ),
    for (final cmd in _pending)
      TaskViewState(
        taskId: cmd.taskId,
        type: cmd.type,
        status: TaskStatus.queued,
        subscriptionId: cmd.subscriptionId,
        sourceId: cmd.sourceId,
        attempts: 0,
      ),
  ];

  int get activeCount => _running.length + _pending.length;

  /// 拒绝新任务；已排队任务按配置取消或继续排空。
  Future<void> close({bool cancelRunning = false}) async {
    if (_closed) return;
    _closed = true;
    _cooldownTimer?.cancel();
    _cooldownTimer = null;
    if (cancelRunning) {
      for (final id in List<String>.from(_running.keys)) {
        unawaited(cancel(id, reason: TaskCancelReason.shutdown));
      }
    }
    for (final cmd in List<TaskCommand>.from(_pending)) {
      _pending.remove(cmd);
      final record = TaskRecord.fromCommand(cmd).copyWith(
        status: TaskStatus.cancelled,
        error: '队列已关闭',
        finishedAt: _now().toUtc(),
      );
      await _persist(record);
      _completeWaiter(cmd.taskId, record);
    }
    _notify();
  }

  /// 等待活动任务排空；[timeout] 为最大等待时长，超时返回 false。
  Future<bool> drain({Duration? timeout}) async {
    if (activeCount == 0) return true;
    final completer = Completer<bool>();
    void check() {
      if (activeCount == 0 && !completer.isCompleted) {
        completer.complete(true);
      }
    }

    addListener(check);
    try {
      if (timeout == null) return await completer.future;
      return await completer.future.timeout(timeout, onTimeout: () => false);
    } finally {
      removeListener(check);
    }
  }

  /// 应用退出时释放 Timer、取消信号与内存态；不得由页面 dispose 触发。
  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _closed = true;
    _cooldownTimer?.cancel();
    _cooldownTimer = null;
    for (final item in _running.values) {
      item.token.cancel(TaskCancelReason.shutdown);
    }
    _pending.clear();
    _running.clear();
    super.dispose();
  }

  /// 入队并返回 taskId；重复去重键返回正在活动的既有任务 ID。
  Future<String> enqueue(TaskCommand command) async {
    if (_closed || _disposed) {
      throw StateError('任务队列已关闭，拒绝新任务');
    }
    final key = command.dedupeKey?.trim() ?? '';
    if (key.isNotEmpty) {
      for (final item in _running.values) {
        if (item.command.dedupeKey == key) return item.command.taskId;
      }
      for (final item in _pending) {
        if (item.dedupeKey == key) return item.taskId;
      }
      if (repository != null && await repository!.hasActiveDedupe(key)) {
        final existing = await repository!.list(limit: 200);
        for (final record in existing) {
          if (record.dedupeKey == key && record.status.isActive) {
            return record.taskId;
          }
        }
      }
    }
    if (_pending.length >= config.maxQueued) {
      throw StateError('任务队列已满（上限 ${config.maxQueued}）');
    }
    _pending.add(command);
    // 先把 pending 写入挂到串行链尾，再同步泵入运行态，最后 await 落库；
    // 保证 pending → running 的持久化顺序，同时避免 submit 竞态。
    final pendingWrite = _persist(TaskRecord.fromCommand(command));
    _notify();
    unawaited(_pump());
    await pendingWrite;
    return command.taskId;
  }

  /// 提交并等待最终状态（UI 或调度器需要结果时使用）。
  Future<TaskRecord> submit(TaskCommand command) async {
    final id = await enqueue(command);
    final existing = _waiters[id];
    if (existing != null) return existing.future;
    final completer = Completer<TaskRecord>();
    final running = _running[id];
    if (running != null) return running.completer.future;
    _waiters[id] = completer;
    return completer.future;
  }

  /// 取消排队中或执行中的任务；所有状态写入均 await。
  Future<bool> cancel(
    String taskId, {
    TaskCancelReason reason = TaskCancelReason.user,
  }) async {
    final pendingIndex = _pending.indexWhere((c) => c.taskId == taskId);
    if (pendingIndex >= 0) {
      final cmd = _pending.removeAt(pendingIndex);
      final record = TaskRecord.fromCommand(cmd).copyWith(
        status: TaskStatus.cancelled,
        error: reason.label,
        finishedAt: _now().toUtc(),
      );
      await _persist(record);
      _completeWaiter(taskId, record);
      _notify();
      return true;
    }
    final running = _running[taskId];
    if (running != null) {
      running.token.cancel(reason);
      await _commitState(
        running,
        TaskStatus.cancelRequested,
        error: '${reason.label}，等待底层确认停止',
      );
      return true;
    }
    return false;
  }

  /// 取消某一订阅的所有活动任务（例如订阅被停用）。
  Future<void> cancelSubscription(String subscriptionId) async {
    for (final cmd in List<TaskCommand>.from(_pending)) {
      if (cmd.subscriptionId == subscriptionId) {
        await cancel(cmd.taskId);
      }
    }
    for (final id in List<String>.from(_running.keys)) {
      if (_running[id]?.command.subscriptionId == subscriptionId) {
        await cancel(id);
      }
    }
  }

  /// 强制把已中断的旧任务状态从内存态中清掉（重启恢复时调用）。
  void clearInMemory() {
    _pending.clear();
    for (final item in _running.values) {
      item.token.cancel(TaskCancelReason.shutdown);
    }
    _running.clear();
    _notify();
  }

  Future<void> _pump() async {
    if (_pumping || _closed || _disposed) return;
    _pumping = true;
    final started = <_RunningTask>[];
    try {
      // 同步建立所有可启动的运行态，保证 enqueue 返回时 activeCount 已准确。
      while (_running.length < config.maxConcurrentTasks && _pending.isNotEmpty) {
        final idx = _pickNext();
        if (idx < 0) break;
        final cmd = _pending.removeAt(idx);
        final record = TaskRecord.fromCommand(cmd).copyWith(
          status: TaskStatus.running,
          attempts: 1,
          attemptId: newLocalId('attempt'),
          startedAt: _now().toUtc(),
        );
        final token = TaskCancellationToken();
        final completer = Completer<TaskRecord>();
        final entry = _RunningTask(cmd, record, token, completer);
        _running[cmd.taskId] = entry;
        final waiter = _waiters.remove(cmd.taskId);
        if (waiter != null && !waiter.isCompleted) {
          completer.future.then(waiter.complete, onError: waiter.completeError);
        }
        if (cmd.sourceId != null) {
          _lastSourceStart[cmd.sourceId!] = _now();
        }
        started.add(entry);
      }
      for (final entry in started) {
        await _commitState(entry, TaskStatus.running);
        _notify();
        unawaited(_run(entry));
      }
    } finally {
      _pumping = false;
      _scheduleCooldownRepump();
    }
  }

  /// 当排队任务仅因来源冷却被阻塞时，安排一次定时重泵。
  void _scheduleCooldownRepump() {
    _cooldownTimer?.cancel();
    _cooldownTimer = null;
    if (_disposed || _closed || _pending.isEmpty ||
        config.sourceCooldown <= Duration.zero) {
      return;
    }
    final now = _now();
    Duration? shortest;
    for (final cmd in _pending) {
      final sourceId = cmd.sourceId;
      if (sourceId == null) continue;
      final last = _lastSourceStart[sourceId];
      if (last == null) continue;
      final remaining = config.sourceCooldown - now.difference(last);
      if (remaining > Duration.zero &&
          (shortest == null || remaining < shortest)) {
        shortest = remaining;
      }
    }
    if (shortest != null) {
      _cooldownTimer = Timer(shortest, () {
        _cooldownTimer = null;
        unawaited(_pump());
      });
    }
  }

  /// 优先级 + 公平性：按优先级升序，同优先级按入队时间 FIFO；
  /// 长等待任务每 2 分钟自动提升 1 级，避免低优先级任务永久饥饿。
  int _pickNext() {
    final now = _now();
    var best = -1;
    TaskCommand? bestCmd;
    for (var i = 0; i < _pending.length; i++) {
      final cmd = _pending[i];
      if (!_canStart(cmd, now)) continue;
      final ageBoost = now.difference(cmd.createdAt).inMinutes ~/ 2;
      final effective = cmd.priority - ageBoost;
      if (bestCmd == null ||
          effective < bestCmd.priority - now.difference(bestCmd.createdAt).inMinutes ~/ 2) {
        best = i;
        bestCmd = cmd;
      }
    }
    return best;
  }

  bool _canStart(TaskCommand cmd, DateTime now) {
    final subId = cmd.subscriptionId;
    if (subId != null) {
      final count = _running.values
          .where((item) => item.command.subscriptionId == subId)
          .length;
      if (count >= config.maxPerSubscription) return false;
    }
    final sourceId = cmd.sourceId;
    if (sourceId != null && config.sourceCooldown > Duration.zero) {
      final last = _lastSourceStart[sourceId];
      if (last != null && now.difference(last) < config.sourceCooldown) {
        return false;
      }
    }
    return true;
  }

  Future<void> _run(_RunningTask entry) async {
    final cmd = entry.command;
    var attempt = 1;
    var finalOutcome = const TaskOutcome(status: TaskStatus.failed);
    try {
      while (true) {
        entry.token.throwIfCancelled();
        await _commitState(
          entry,
          TaskStatus.running,
          attempts: attempt,
          attemptId: newLocalId('attempt'),
          startedAt: attempt == 1 ? _now().toUtc() : null,
          clearError: true,
        );
        AppLog.enter(
          Layers.state,
          'TaskQueue.execute',
          '${cmd.type.value} · ${cmd.taskId} · 第 $attempt 次 · ${entry.record.attemptId}',
        );
        final outcome = await executor.execute(
          cmd,
          entry.token,
          onProgress: (label) {
            entry.record = entry.record.copyWith(progressLabel: label);
            unawaited(_persist(entry.record));
            _notify();
          },
        );
        entry.token.throwIfCancelled();
        finalOutcome = outcome;
        if (outcome.status != TaskStatus.failed) break;
        // 超时/取消未确认底层停止 → 不允许盲目并发重试，转需人工确认。
        if (!outcome.stopConfirmed ||
            outcome.status == TaskStatus.timeoutRequested ||
            outcome.status == TaskStatus.cancelRequested) {
          finalOutcome = TaskOutcome(
            status: TaskStatus.needsReview,
            error: outcome.error ?? '底层执行结果未知，需人工确认',
            errorKind: outcome.errorKind,
            stopConfirmed: false,
          );
          break;
        }
        final kind = outcome.errorKind ?? TaskErrorKind.unknownError;
        final canRetry = kind.retryable && attempt < cmd.maxAttempts;
        if (!canRetry) break;
        await entry.token.delay(config.retryBaseDelay * (1 << (attempt - 1)));
        attempt++;
      }
    } on TaskCancelledSignal {
      finalOutcome = TaskOutcome(
        status: TaskStatus.cancelled,
        error: entry.token.reason?.label ?? '任务已取消',
        errorKind: TaskErrorKind.cancelled,
        stopConfirmed: entry.token.stopConfirmed,
        cancelReason: entry.token.reason,
      );
    } catch (e, st) {
      AppLog.fail(Layers.state, 'TaskQueue.run', e, st);
      finalOutcome = TaskOutcome(
        status: TaskStatus.failed,
        error: sanitizeTaskError(e),
        errorKind: classifyTaskError(e),
      );
    } finally {
      final status = _finalStatus(entry, finalOutcome);
      final error = status == TaskStatus.cancelled
          ? (finalOutcome.error ?? '任务已取消')
          : finalOutcome.error;
      await _commitState(
        entry,
        status,
        attempts: attempt,
        error: error,
        resultSummary: finalOutcome.summary,
        result: finalOutcome.result,
        finishedAt: _now().toUtc(),
      );
      _running.remove(cmd.taskId);
      _notify();
      if (!entry.completer.isCompleted) entry.completer.complete(entry.record);
      _completeWaiter(cmd.taskId, entry.record);
      unawaited(_pump());
    }
  }

  static TaskStatus _finalStatus(
    _RunningTask entry,
    TaskOutcome outcome,
  ) {
    final token = entry.token;
    if (!outcome.stopConfirmed &&
        (outcome.status == TaskStatus.timeoutRequested ||
            outcome.status == TaskStatus.cancelRequested)) {
      return TaskStatus.needsReview;
    }
    if (outcome.status == TaskStatus.completed ||
        outcome.status == TaskStatus.partialSuccess) {
      return outcome.status;
    }
    if (token.isCancelled) {
      if (token.reason == TaskCancelReason.timeout) {
        return outcome.stopConfirmed ? TaskStatus.timedOut : TaskStatus.needsReview;
      }
      return outcome.stopConfirmed ? TaskStatus.cancelled : TaskStatus.needsReview;
    }
    return outcome.status;
  }

  Future<void> _commitState(
    _RunningTask entry,
    TaskStatus status, {
    int? attempts,
    String? attemptId,
    String? error,
    Map<String, Object?>? resultSummary,
    Object? result,
    DateTime? startedAt,
    DateTime? finishedAt,
    bool clearError = false,
  }) async {
    try {
      TaskStateMachine.requireTransition(entry.record.status, status);
    } catch (e, st) {
      AppLog.fail(Layers.state, 'TaskQueue.stateTransition', e, st);
    }
    entry.record = entry.record.copyWith(
      status: status,
      attempts: attempts,
      attemptId: attemptId,
      error: error,
      resultSummary: resultSummary,
      result: result,
      startedAt: startedAt,
      finishedAt: finishedAt,
      clearError: clearError,
    );
    await _persist(entry.record);
    _notify();
  }

  /// 串行化所有持久化写入，保证状态与 attempt 的先后顺序可证明（§3.6 第 8 条）。
  Future<void> _persist(TaskRecord record) {
    final write = _persistChain.then((_) async {
      final repo = repository;
      if (repo == null) return;
      try {
        await repo.upsert(record);
      } catch (e, st) {
        _persistenceErrors++;
        AppLog.fail(Layers.state, 'TaskQueue.persist(${record.taskId})', e, st);
      }
    });
    _persistChain = write.catchError((_) {});
    return write;
  }

  void _completeWaiter(String taskId, TaskRecord record) {
    final waiter = _waiters.remove(taskId);
    if (waiter != null && !waiter.isCompleted) waiter.complete(record);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }
}

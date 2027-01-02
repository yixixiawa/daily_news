import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/errors/error_classification.dart';
import '../../core/log.dart';
import '../../core/task/task_cancellation.dart';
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
/// 去重键、单任务超时、取消、指数退避重试与持久化状态（§2.2–§2.3）。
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
  Timer? _cooldownTimer;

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

  /// 入队并返回 taskId；重复去重键返回正在活动的既有任务 ID。
  Future<String> enqueue(TaskCommand command) async {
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
    await repository?.upsert(TaskRecord.fromCommand(command));
    _pending.add(command);
    notifyListeners();
    _pump();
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

  /// 取消排队中或执行中的任务；返回是否找到该任务。
  bool cancel(String taskId) {
    final pendingIndex = _pending.indexWhere((c) => c.taskId == taskId);
    if (pendingIndex >= 0) {
      final cmd = _pending.removeAt(pendingIndex);
      repository?.upsert(
        TaskRecord.fromCommand(cmd).copyWith(
          status: TaskStatus.cancelled,
          error: '任务已取消',
          finishedAt: _now().toUtc(),
        ),
      );
      final waiter = _waiters.remove(taskId);
      if (waiter != null && !waiter.isCompleted) {
        waiter.complete(
          TaskRecord.fromCommand(cmd).copyWith(
            status: TaskStatus.cancelled,
            error: '任务已取消',
            finishedAt: _now().toUtc(),
          ),
        );
      }
      notifyListeners();
      return true;
    }
    final running = _running[taskId];
    if (running != null) {
      running.token.cancel();
      return true;
    }
    return false;
  }

  /// 取消某一订阅的所有活动任务（例如订阅被停用）。
  void cancelSubscription(String subscriptionId) {
    for (final cmd in List<TaskCommand>.from(_pending)) {
      if (cmd.subscriptionId == subscriptionId) cancel(cmd.taskId);
    }
    for (final id in List<String>.from(_running.keys)) {
      if (_running[id]?.command.subscriptionId == subscriptionId) cancel(id);
    }
  }

  /// 强制把已中断的旧任务状态从内存态中清掉（重启恢复时调用）。
  void clearInMemory() {
    _pending.clear();
    for (final item in _running.values) {
      item.token.cancel();
    }
    _running.clear();
    notifyListeners();
  }

  void _pump() {
    if (_pumping) return;
    _pumping = true;
    try {
      while (_running.length < config.maxConcurrentTasks && _pending.isNotEmpty) {
        final idx = _pickNext();
        if (idx < 0) break;
        final cmd = _pending.removeAt(idx);
        final record = TaskRecord.fromCommand(cmd).copyWith(
          status: TaskStatus.running,
          attempts: 1,
          startedAt: _now().toUtc(),
        );
        final token = TaskCancellationToken();
        final completer = Completer<TaskRecord>();
        _running[cmd.taskId] = _RunningTask(cmd, record, token, completer);
        final waiter = _waiters.remove(cmd.taskId);
        if (waiter != null && !waiter.isCompleted) {
          completer.future.then(waiter.complete, onError: waiter.completeError);
        }
        if (cmd.sourceId != null) {
          _lastSourceStart[cmd.sourceId!] = _now();
        }
        repository?.upsert(record);
        notifyListeners();
        unawaited(_run(_running[cmd.taskId]!));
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
    if (_pending.isEmpty || config.sourceCooldown <= Duration.zero) return;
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
        _pump();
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
        entry.record = entry.record.copyWith(
          status: TaskStatus.running,
          attempts: attempt,
          startedAt: attempt == 1 ? _now().toUtc() : entry.record.startedAt,
          clearError: true,
        );
        repository?.upsert(entry.record);
        notifyListeners();
        AppLog.enter(
          Layers.state,
          'TaskQueue.execute',
          '${cmd.type.value} · ${cmd.taskId} · 第 $attempt 次',
        );
        final outcome = await executor.execute(
          cmd,
          entry.token,
          onProgress: (label) {
            entry.record = entry.record.copyWith(progressLabel: label);
            repository?.upsert(entry.record);
            notifyListeners();
          },
        );
        entry.token.throwIfCancelled();
        finalOutcome = outcome;
        if (outcome.status != TaskStatus.failed) break;
        final kind = outcome.errorKind ?? TaskErrorKind.unknownError;
        final canRetry = kind.retryable && attempt < cmd.maxAttempts;
        if (!canRetry) break;
        await entry.token.delay(config.retryBaseDelay * (1 << (attempt - 1)));
        attempt++;
      }
    } on TaskCancelledSignal {
      finalOutcome = const TaskOutcome(
        status: TaskStatus.cancelled,
        error: '任务已取消',
        errorKind: TaskErrorKind.cancelled,
      );
    } catch (e, st) {
      AppLog.fail(Layers.state, 'TaskQueue.run', e, st);
      finalOutcome = TaskOutcome(
        status: TaskStatus.failed,
        error: sanitizeTaskError(e),
        errorKind: classifyTaskError(e),
      );
    } finally {
      final status = entry.token.isCancelled && finalOutcome.status != TaskStatus.completed
          ? TaskStatus.cancelled
          : finalOutcome.status;
      entry.record = entry.record.copyWith(
        status: status,
        attempts: attempt,
        error: status == TaskStatus.cancelled ? '任务已取消' : finalOutcome.error,
        resultSummary: finalOutcome.summary,
        result: finalOutcome.result,
        finishedAt: _now().toUtc(),
      );
      await repository?.upsert(entry.record);
      _running.remove(cmd.taskId);
      notifyListeners();
      if (!entry.completer.isCompleted) entry.completer.complete(entry.record);
      _pump();
    }
  }
}

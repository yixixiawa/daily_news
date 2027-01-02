import 'dart:async';

import '../../core/errors/error_classification.dart';
import '../../core/task/task_cancellation.dart';
import '../../models/task/task_record.dart';

/// 单个任务的执行结果（允许业务层返回 partial_success）。
class TaskOutcome {
  const TaskOutcome({
    required this.status,
    this.result,
    this.error,
    this.errorKind,
    this.summary = const {},
    this.stopConfirmed = true,
    this.cancelReason,
  });

  final TaskStatus status;
  final Object? result;
  final String? error;
  final TaskErrorKind? errorKind;

  /// 供任务中心与调度器展示的扁平统计（inserted/updated/requests 等）。
  final Map<String, Object?> summary;

  /// 底层执行是否已确认停止（P9.1 §3.6）。未确认时禁止盲目重试。
  final bool stopConfirmed;
  final TaskCancelReason? cancelReason;
}

typedef TaskHandler = Future<Object?> Function(
  TaskCommand command,
  TaskCancellationToken token,
  void Function(String label) reportProgress,
);

/// 统一任务执行器：处理超时、取消与错误分类，不决定业务内容（§2.2 / P9.1）。
///
/// P9.1 关键语义：
/// - 超时/取消先向 Token 发出信号，再在 [timeoutGrace] 内等待底层确认停止；
/// - 底层未确认停止时返回 `timeout_requested` / `cancel_requested`
///   （`stopConfirmed = false`），不伪报已停止，也不允许立即重试；
/// - `Future.timeout()` 只用于等待确认的宽限期，不再作为唯一超时手段。
class TaskExecutor {
  TaskExecutor(
    Map<TaskType, TaskHandler> handlers, {
    this.timeoutGrace = const Duration(seconds: 2),
  }) : _handlers = Map<TaskType, TaskHandler>.of(handlers);

  final Map<TaskType, TaskHandler> _handlers;

  /// 发出取消/超时信号后等待底层终止的最长时间。
  final Duration timeoutGrace;

  void register(TaskType type, TaskHandler handler) {
    _handlers[type] = handler;
  }

  bool supports(TaskType type) => _handlers.containsKey(type);

  Future<TaskOutcome> execute(
    TaskCommand command,
    TaskCancellationToken token, {
    void Function(String label)? onProgress,
  }) async {
    token.throwIfCancelled();
    final handler = _handlers[command.type];
    if (handler == null) {
      return const TaskOutcome(
        status: TaskStatus.failed,
        error: '未注册的任务类型',
        errorKind: TaskErrorKind.validationError,
      );
    }

    var timedOut = false;
    final done = Completer<TaskOutcome>();
    final stopSignal = Completer<void>();
    void onCancel() {
      if (!stopSignal.isCompleted) stopSignal.complete();
    }

    token.addListener(onCancel);
    final timeoutTimer = Timer(command.timeout, () {
      timedOut = true;
      if (!token.isCancelled) token.cancel(TaskCancelReason.timeout);
      if (!stopSignal.isCompleted) stopSignal.complete();
    });

    // 把 handler Future 转成永不抛错的完成信号，避免 Future.any 产生未捕获异常。
    unawaited(
      Future<Object?>.sync(() => handler(
            command,
            token,
            (label) => onProgress?.call(label),
          )).then(
        (value) {
          if (!done.isCompleted) {
            done.complete(_outcomeOf(value, token, timedOut));
          }
        },
        onError: (Object e, StackTrace st) {
          if (!done.isCompleted) {
            done.complete(_outcomeOfError(e, token, timedOut));
          }
        },
      ),
    );

    try {
      final first = await Future.any<Object?>([done.future, stopSignal.future]);
      if (first is TaskOutcome) return first;

      // 取消/超时信号已发出：等待底层在宽限期内确认停止。
      final settled = await done.future
          .then<TaskOutcome?>((v) => v)
          .timeout(timeoutGrace, onTimeout: () => null);
      if (settled == null) {
        return TaskOutcome(
          status: timedOut
              ? TaskStatus.timeoutRequested
              : TaskStatus.cancelRequested,
          error: timedOut
              ? '任务超时，底层执行未确认停止，结果未知'
              : '已请求取消，底层执行未确认停止，结果未知',
          errorKind: timedOut ? TaskErrorKind.timeout : TaskErrorKind.cancelled,
          stopConfirmed: false,
          cancelReason: token.reason,
        );
      }
      return settled;
    } finally {
      timeoutTimer.cancel();
      token.removeListener(onCancel);
    }
  }

  static TaskOutcome _outcomeOf(
    Object? value,
    TaskCancellationToken token,
    bool timedOut,
  ) {
    if (token.isCancelled) {
      // handler Future 已结束，底层不再持有在途执行。
      token.confirmStopped();
      return TaskOutcome(
        status: timedOut ? TaskStatus.timedOut : TaskStatus.cancelled,
        error: timedOut ? '任务超时，已中止底层执行' : '任务已取消',
        errorKind: timedOut ? TaskErrorKind.timeout : TaskErrorKind.cancelled,
        stopConfirmed: true,
        cancelReason: token.reason,
      );
    }
    if (value is TaskOutcome) return value;
    return TaskOutcome(status: TaskStatus.completed, result: value);
  }

  static TaskOutcome _outcomeOfError(
    Object error,
    TaskCancellationToken token,
    bool timedOut,
  ) {
    if (error is TaskCancelledSignal || token.isCancelled) {
      token.confirmStopped();
      return TaskOutcome(
        status: timedOut ? TaskStatus.timedOut : TaskStatus.cancelled,
        error: timedOut ? '任务超时，已中止底层执行' : '任务已取消',
        errorKind: timedOut ? TaskErrorKind.timeout : TaskErrorKind.cancelled,
        stopConfirmed: true,
        cancelReason: token.reason,
      );
    }
    return TaskOutcome(
      status: TaskStatus.failed,
      error: sanitizeTaskError(error),
      errorKind: classifyTaskError(error),
      stopConfirmed: true,
    );
  }
}

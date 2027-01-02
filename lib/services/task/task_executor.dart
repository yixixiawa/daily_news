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
  });

  final TaskStatus status;
  final Object? result;
  final String? error;
  final TaskErrorKind? errorKind;

  /// 供任务中心与调度器展示的扁平统计（inserted/updated/requests 等）。
  final Map<String, Object?> summary;
}

typedef TaskHandler = Future<Object?> Function(
  TaskCommand command,
  TaskCancellationToken token,
  void Function(String label) reportProgress,
);

/// 统一任务执行器：处理超时、取消与错误分类，不决定业务内容（§2.2）。
class TaskExecutor {
  TaskExecutor(this._handlers);

  final Map<TaskType, TaskHandler> _handlers;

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
      return TaskOutcome(
        status: TaskStatus.failed,
        error: '未注册的任务类型：${command.type.value}',
        errorKind: TaskErrorKind.validationError,
      );
    }
    try {
      final result = await handler(
        command,
        token,
        (label) => onProgress?.call(label),
      ).timeout(command.timeout, onTimeout: () {
        throw TaskTimeoutException(command.timeout);
      });
      token.throwIfCancelled();
      if (result is TaskOutcome) return result;
      return TaskOutcome(status: TaskStatus.completed, result: result);
    } on TaskCancelledSignal {
      return TaskOutcome(
        status: TaskStatus.cancelled,
        error: '任务已取消',
        errorKind: TaskErrorKind.cancelled,
      );
    } catch (e) {
      token.throwIfCancelled();
      return TaskOutcome(
        status: TaskStatus.failed,
        error: sanitizeTaskError(e),
        errorKind: classifyTaskError(e),
      );
    }
  }
}

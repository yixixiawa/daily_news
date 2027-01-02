import '../../models/task/task_record.dart';

/// 任务状态机（P9.1 §3.5）。
///
/// 内存态使用 [TaskStatus] 的全部枚举值，持久化时由 [TaskStatus.persistenceValue]
/// 映射到 `task_records.status` 的 CHECK 约束所允许的 8 个既有值，
/// 因此无需修改历史迁移、旧数据 100% 可读。
///
/// ```text
/// queued -> running -> completed / partial_success / failed
///                   -> cancel_requested -> cancelled
///                   -> timeout_requested -> timed_out / failed
///                   -> interrupted
/// interrupted -> queued（仅可安全恢复的任务） / needs_review
/// failed      -> queued（显式重试且满足重试策略）
/// needs_review -> queued / cancelled（人工确认后）
/// ```
abstract final class TaskStateMachine {
  static const Map<TaskStatus, Set<TaskStatus>> _allowed = {
    TaskStatus.pending: {TaskStatus.queued, TaskStatus.cancelled},
    TaskStatus.queued: {
      TaskStatus.running,
      TaskStatus.cancelled,
      TaskStatus.interrupted,
      TaskStatus.needsReview,
    },
    TaskStatus.running: {
      TaskStatus.completed,
      TaskStatus.partialSuccess,
      TaskStatus.failed,
      TaskStatus.cancelRequested,
      TaskStatus.timeoutRequested,
      TaskStatus.cancelled,
      TaskStatus.timedOut,
      TaskStatus.interrupted,
      TaskStatus.needsReview,
    },
    TaskStatus.cancelRequested: {
      TaskStatus.cancelled,
      TaskStatus.failed,
      TaskStatus.interrupted,
      TaskStatus.needsReview,
    },
    TaskStatus.timeoutRequested: {
      TaskStatus.timedOut,
      TaskStatus.cancelled,
      TaskStatus.failed,
      TaskStatus.interrupted,
      TaskStatus.needsReview,
    },
    TaskStatus.interrupted: {
      TaskStatus.queued,
      TaskStatus.needsReview,
      TaskStatus.cancelled,
    },
    TaskStatus.failed: {TaskStatus.queued},
    TaskStatus.needsReview: {TaskStatus.queued, TaskStatus.cancelled},
  };

  static bool canTransition(TaskStatus from, TaskStatus to) =>
      from == to || (_allowed[from]?.contains(to) ?? false);

  static TaskStatus requireTransition(TaskStatus from, TaskStatus to) {
    if (!canTransition(from, to)) {
      throw StateError('非法任务状态迁移：${from.value} -> ${to.value}');
    }
    return to;
  }

  /// 仅这些状态表示底层执行已停止，可安全启动下一次尝试。
  static bool isSettled(TaskStatus status) =>
      status == TaskStatus.completed ||
      status == TaskStatus.partialSuccess ||
      status == TaskStatus.failed ||
      status == TaskStatus.cancelled ||
      status == TaskStatus.timedOut ||
      status == TaskStatus.interrupted ||
      status == TaskStatus.needsReview;

  /// 从数据库兼容状态还原内存态（旧库仅 8 个值，均原样映射）。
  static TaskStatus fromPersistence(String value) => TaskStatus.from(value);

  /// 判断某状态是否需要等待底层操作确认停止，而不是伪报已停止。
  static bool isStopPending(TaskStatus status) =>
      status == TaskStatus.cancelRequested ||
      status == TaskStatus.timeoutRequested;
}

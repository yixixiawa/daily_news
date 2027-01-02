import 'dart:async';

import '../../core/log.dart';
import '../../models/task/task_record.dart';
import '../repositories/task_repository.dart';
import 'task_queue.dart';

/// 重启恢复动作（P9.1 §3.3 / §3.7）。
enum TaskRecoveryAction {
  /// 可安全重入队（业务幂等，载荷可从任务标识重建）。
  requeue,
  /// 不可安全自动重放，标记需人工确认。
  needsReview,
  /// 直接丢弃（如排队中已取消的残留）。
  discard,
}

class TaskRecoveryPolicy {
  const TaskRecoveryPolicy(this.action, {this.reason});

  final TaskRecoveryAction action;
  final String? reason;
}

/// 应用重启后的遗留任务恢复（§2.8 / P9.1 §3.7）。
///
/// 按 [TaskType] 注册策略，不再无条件重放所有 running 任务；
/// 带幂等重入保护，状态写入逐条 await。
class TaskRecoveryService {
  TaskRecoveryService({
    required this.repository,
    this.queue,
    this.budgetRecovery,
    Map<TaskType, TaskRecoveryPolicy>? policies,
  }) : _policies = <TaskType, TaskRecoveryPolicy>{
      ...defaultPolicies,
      ...?policies,
    };

  /// 默认策略：仅订阅级采集可安全重放；单入口与可能重复写入文章的批次需人工确认。
  static const Map<TaskType, TaskRecoveryPolicy> defaultPolicies = {
    TaskType.subscriptionCollection: TaskRecoveryPolicy(
      TaskRecoveryAction.requeue,
    ),
    TaskType.sourceCollection: TaskRecoveryPolicy(
      TaskRecoveryAction.needsReview,
      reason: '单入口采集载荷无法在重启后完整重建，需人工确认',
    ),
    TaskType.editorialCompile: TaskRecoveryPolicy(
      TaskRecoveryAction.needsReview,
      reason: '日报编译可能已写入生成记录，需人工确认',
    ),
    TaskType.agentSearchBatch: TaskRecoveryPolicy(
      TaskRecoveryAction.needsReview,
      reason: 'Agent 批次可能已写入文章与预算扣减，需人工确认',
    ),
  };

  final TaskRepository repository;
  final TaskQueue? queue;
  final Future<int> Function()? budgetRecovery;
  final Map<TaskType, TaskRecoveryPolicy> _policies;

  bool _recovering = false;

  Future<int> recover({String? reason}) async {
    if (_recovering) return 0;
    _recovering = true;
    try {
      final active = await repository.listActive();
      queue?.clearInMemory();
      final released = await budgetRecovery?.call() ?? 0;
      var interrupted = 0;
      for (final record in active) {
        final policy = policyFor(record);
        if (policy.action == TaskRecoveryAction.discard) continue;
        final status = policy.action == TaskRecoveryAction.needsReview
            ? TaskStatus.needsReview
            : TaskStatus.interrupted;
        await repository.upsert(
          record.copyWith(
            status: status,
            error: policy.reason ?? reason ?? '应用重启，任务被中断',
            finishedAt: DateTime.now().toUtc(),
          ),
        );
        interrupted++;
      }
      if (queue != null) {
        for (final cmd in await retryableCommands()) {
          await queue!.enqueue(cmd);
        }
      }
      AppLog.info(
        Layers.state,
        '任务恢复：$interrupted 条遗留任务按类型处理，'
        '释放 $released 条过期预算预留',
      );
      return interrupted;
    } finally {
      _recovering = false;
    }
  }

  TaskRecoveryPolicy policyFor(TaskRecord record) {
    final base = _policies[record.type] ??
        const TaskRecoveryPolicy(TaskRecoveryAction.needsReview);
    // 即使策略允许重放，缺少必要订阅标识时也不可盲目重放。
    if (base.action == TaskRecoveryAction.requeue &&
        record.type == TaskType.subscriptionCollection &&
        record.subscriptionId == null) {
      return const TaskRecoveryPolicy(
        TaskRecoveryAction.needsReview,
        reason: '缺少订阅标识，无法安全重放',
      );
    }
    return base;
  }

  /// 读取可安全重入队的中断任务，供调用方重新投递到对应类型处理器。
  Future<List<TaskCommand>> retryableCommands({int limit = 20}) async {
    final rows = await repository.list(
      status: TaskStatus.interrupted,
      limit: limit,
    );
    return [
      for (final record in rows)
        if (policyFor(record).action == TaskRecoveryAction.requeue)
          _commandOf(record),
    ];
  }

  static TaskCommand _commandOf(TaskRecord record) => TaskCommand(
        type: record.type,
        taskId: record.taskId,
        dedupeKey: record.dedupeKey,
        priority: record.priority,
        subscriptionId: record.subscriptionId,
        sourceId: record.sourceId,
        payload: record.payload,
        maxAttempts: record.maxAttempts,
        createdAt: record.createdAt,
      );
}

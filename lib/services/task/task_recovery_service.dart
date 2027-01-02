import '../../core/log.dart';
import '../../models/task/task_record.dart';
import '../repositories/task_repository.dart';
import 'task_queue.dart';

/// 应用重启后的遗留任务恢复（§2.8）。
///
/// 把数据库中残留的 pending/queued/running 记录标记为 interrupted（可重试），
/// 清空队列内存态并释放过期预算预留，防止任务永久卡住。
class TaskRecoveryService {
  TaskRecoveryService({
    required this.repository,
    this.queue,
    this.budgetRecovery,
  });

  final TaskRepository repository;
  final TaskQueue? queue;
  final Future<int> Function()? budgetRecovery;

  Future<int> recover({String? reason}) async {
    final interrupted = await repository.markInterrupted(reason: reason);
    queue?.clearInMemory();
    final released = await budgetRecovery?.call() ?? 0;
    AppLog.info(
      Layers.state,
      '任务恢复：$interrupted 条遗留任务标记 interrupted，'
      '释放 $released 条过期预算预留',
    );
    return interrupted;
  }

  /// 读取可重试的中断任务，由调用方重新入队到对应类型处理器。
  Future<List<TaskCommand>> retryableCommands({int limit = 20}) async {
    final rows = await repository.list(
      status: TaskStatus.interrupted,
      limit: limit,
    );
    return [
      for (final record in rows)
        TaskCommand(
          taskId: record.taskId,
          type: record.type,
          dedupeKey: record.dedupeKey,
          priority: record.priority,
          subscriptionId: record.subscriptionId,
          sourceId: record.sourceId,
          maxAttempts: record.maxAttempts,
        ),
    ];
  }
}

import '../../core/task/task_cancellation.dart';
import '../../models/task/task_record.dart';
import '../repositories/task_repository.dart';
import 'task_executor.dart';
import 'task_queue.dart';

/// 任务总控：按类型注册业务处理器，向统一队列提交任务（§2.2）。
///
/// 手动采集、订阅调度、日报编译与后续 Agent 批次均通过本入口进入队列，
/// 不再由各 State 自行实现并发循环。
class TaskOrchestrator {
  TaskOrchestrator({
    required this.queue,
    required this.executor,
  });

  final TaskQueue queue;
  final TaskExecutor executor;

  void register(TaskType type, TaskHandler handler) =>
      executor.register(type, handler);

  Future<String> submit(TaskCommand command) => queue.enqueue(command);

  Future<TaskRecord> submitAndWait(TaskCommand command) =>
      queue.submit(command);

  Future<bool> cancel(
    String taskId, {
    TaskCancelReason reason = TaskCancelReason.user,
  }) =>
      queue.cancel(taskId, reason: reason);

  Future<void> cancelSubscription(String subscriptionId) =>
      queue.cancelSubscription(subscriptionId);

  Future<void> close({bool cancelRunning = false}) =>
      queue.close(cancelRunning: cancelRunning);

  Future<bool> drain({Duration? timeout}) => queue.drain(timeout: timeout);

  void dispose() => queue.dispose();

  List<TaskViewState> get activeTasks => queue.activeTasks;
}

/// 构造默认队列与总控（注入实际业务处理器即可使用）。
TaskOrchestrator createTaskOrchestrator({
  required Map<TaskType, TaskHandler> handlers,
  TaskRepository? repository,
  TaskQueueConfig config = const TaskQueueConfig(),
  DateTime Function()? now,
}) {
  final executor = TaskExecutor(handlers);
  final queue = TaskQueue(
    executor: executor,
    repository: repository,
    config: config,
    now: now,
  );
  return TaskOrchestrator(queue: queue, executor: executor);
}

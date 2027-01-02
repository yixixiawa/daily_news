import 'package:sqflite/sqflite.dart';

import '../../core/errors/error_classification.dart';
import '../../core/task/task_cancellation.dart';
import '../../models/scheduled_task_run.dart';
import '../../models/task/task_record.dart';
import '../collectors/collector_interface.dart';
import '../policies/budget_reservation_service.dart';
import '../repositories/schedule_repository.dart';
import '../repositories/source_repository.dart';
import '../repositories/task_repository.dart';
import '../repositories/subscription_repository.dart';
import '../task/task_executor.dart';
import '../task/task_orchestrator.dart';
import '../task/task_recovery_service.dart';
import 'scheduled_collection_runner.dart';
import 'subscription_scheduler.dart';

/// 把取消信号传播到每一次 HTTP 取数，保证取消后不再启动新请求。
class CancellableContentFetcher implements ContentFetcher {
  CancellableContentFetcher(this._inner, this.token);

  final ContentFetcher _inner;
  final TaskCancellationToken token;

  @override
  Future<HttpPayload> fetch(
    Uri uri, {
    int maxBytes = SafeContentFetcher.defaultMaxBytes,
    Duration timeout = SafeContentFetcher.defaultTimeout,
  }) async {
    token.throwIfCancelled();
    final payload = await _inner.fetch(uri, maxBytes: maxBytes, timeout: timeout);
    token.throwIfCancelled();
    return payload;
  }
}

/// P3.1-D 桥接：把订阅调度与手动采集统一投递到 [TaskOrchestrator]。
class QueueSchedulingBridge {
  QueueSchedulingBridge({
    required this.db,
    required this.orchestrator,
    ContentFetcher? fetcher,
    DateTime Function()? clock,
    this.retryDelay = const Duration(minutes: 5),
    this.maxAttempts = 2,
  })  : _fetcher = fetcher ?? SafeContentFetcher(),
        _clock = clock ?? DateTime.now {
    final runner = ScheduledCollectionRunner(db: db, fetcher: fetcher);
    final subscriptions = SubscriptionRepository(db, SourceRepository(db));
    scheduler = SubscriptionScheduler(
      schedules: ScheduleRepository(db),
      subscriptions: subscriptions,
      runner: runner.run,
      clock: _clock,
      retryDelay: retryDelay,
      maxAttempts: maxAttempts,
      orchestrator: orchestrator,
    );
    final reservations = BudgetReservationService(db);
    recovery = TaskRecoveryService(
      repository: orchestrator.queue.repository as TaskRepository,
      queue: orchestrator.queue,
      budgetRecovery: () =>
          reservations.expireStale(now: _clock().toUtc()),
    );
    _registerHandlers(runner);
  }

  final Database db;
  final TaskOrchestrator orchestrator;
  final ContentFetcher _fetcher;
  final DateTime Function() _clock;
  final Duration retryDelay;
  final int maxAttempts;

  late final SubscriptionScheduler scheduler;
  late final TaskRecoveryService recovery;

  void _registerHandlers(ScheduledCollectionRunner runner) {
    orchestrator.register(
      TaskType.subscriptionCollection,
      (cmd, token, progress) async {
        final subscriptionId = cmd.subscriptionId;
        if (subscriptionId == null) {
          return const TaskOutcome(
            status: TaskStatus.failed,
            error: '缺少订阅 ID',
            errorKind: TaskErrorKind.validationError,
          );
        }
        progress('采集订阅 $subscriptionId');
        final result = await runner.run(
          ScheduleExecutionContext(
            subscriptionId: subscriptionId,
            sourceId: cmd.sourceId,
            trigger: TaskRunTrigger.from('${cmd.payload['trigger'] ?? 'manual'}'),
            now: DateTime.tryParse('${cmd.payload['scheduledAt'] ?? ''}')
                    ?.toUtc() ??
                _clock().toUtc(),
          ),
          fetcherOverride: CancellableContentFetcher(_fetcher, token),
        );
        token.throwIfCancelled();
        return TaskOutcome(
          status: _mapStatus(result.status),
          error: result.error,
          result: result,
        );
      },
    );

    orchestrator.register(TaskType.sourceCollection, (cmd, token, progress) async {
      final subscriptionId = cmd.subscriptionId;
      if (subscriptionId == null || cmd.sourceId == null) {
        return const TaskOutcome(
          status: TaskStatus.failed,
          error: '缺少订阅或信息源 ID',
          errorKind: TaskErrorKind.validationError,
        );
      }
      progress('采集来源 ${cmd.sourceId}');
      final result = await runner.run(
        ScheduleExecutionContext(
          subscriptionId: subscriptionId,
          sourceId: cmd.sourceId,
          trigger: TaskRunTrigger.manual,
          now: _clock().toUtc(),
        ),
        fetcherOverride: CancellableContentFetcher(_fetcher, token),
      );
      token.throwIfCancelled();
      return TaskOutcome(
        status: _mapStatus(result.status),
        error: result.error,
        result: result,
      );
    });
  }

  TaskStatus _mapStatus(TaskRunStatus status) => switch (status) {
    TaskRunStatus.completed => TaskStatus.completed,
    TaskRunStatus.partialSuccess => TaskStatus.partialSuccess,
    TaskRunStatus.cancelled => TaskStatus.cancelled,
    _ => TaskStatus.failed,
  };
}

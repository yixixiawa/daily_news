import 'package:sqflite/sqflite.dart';

import '../../core/errors/error_classification.dart';
import '../../models/agent/agent_models.dart';
import '../../models/scheduled_task_run.dart';
import '../../models/task/task_record.dart';
import '../agents/agent_orchestrator.dart';
import '../collectors/cancellable_content_fetcher.dart';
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

/// P3.1-D 桥接：把订阅调度与手动采集统一投递到 [TaskOrchestrator]。
class QueueSchedulingBridge {
  QueueSchedulingBridge({
    required this.db,
    required this.orchestrator,
    ContentFetcher? fetcher,
    DateTime Function()? clock,
    this.agentOrchestrator,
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

  /// 生产组装注入的 Agent 批次编排器；为 null 时不注册 agentSearchBatch 处理器，
  /// 该类型任务将被 TaskExecutor 明确判为「未注册的任务类型」，不会静默忽略。
  final AgentOrchestrator? agentOrchestrator;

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
      final endpointId = cmd.payload['endpointId'] as String?;
      final result = await runner.run(
        ScheduleExecutionContext(
          subscriptionId: subscriptionId,
          sourceId: cmd.sourceId,
          trigger: TaskRunTrigger.manual,
          now: DateTime.tryParse('${cmd.payload['scheduledAt'] ?? ''}')
                  ?.toUtc() ??
              _clock().toUtc(),
        ),
        fetcherOverride: CancellableContentFetcher(_fetcher, token),
        endpointId: endpointId,
      );
      token.throwIfCancelled();
      return TaskOutcome(
        status: _mapStatus(result.status),
        error: result.error,
        result: result,
      );
    });

    final agentOrch = agentOrchestrator;
    if (agentOrch != null) {
      orchestrator.register(
        TaskType.agentSearchBatch,
        (cmd, token, progress) async {
          final query = cmd.payload['query'] as String? ?? '';
          final providerId = cmd.payload['providerId'] as String?;
          final scope = _scopeOf(cmd.payload['scope'] as Map<String, Object?>?);
          progress('Agent 搜索：$query');
          final result = await agentOrch.run(
            query: query,
            scope: scope,
            taskId: cmd.taskId,
            providerId: providerId,
            externalToken: token,
            onBatchCreated: (id) => progress('批次 $id 已创建'),
          );
          token.throwIfCancelled();
          return TaskOutcome(
            status: _mapAgentStatus(result.status),
            error: result.error,
            result: result,
            summary: {
              'inserted': result.collectedArticleIds.length,
              'candidates': result.candidates.length,
              'validCandidates': result.validCandidates,
              'successfulWorkers': result.successfulWorkers,
              'failedWorkers': result.failedWorkers,
            },
          );
        },
      );
    }
  }

  static SearchScope _scopeOf(Map<String, Object?>? raw) {
    if (raw == null) return const SearchScope();
    DateTime? parseDate(Object? v) => DateTime.tryParse('$v')?.toUtc();
    return SearchScope(
      categories:
          (raw['categories'] as List?)?.whereType<String>().toList() ??
              const [],
      since: raw['since'] == null ? null : parseDate(raw['since']),
      until: raw['until'] == null ? null : parseDate(raw['until']),
      language: raw['language'] as String?,
      region: raw['region'] as String?,
      maxResults: (raw['maxResults'] as num?)?.toInt() ?? 30,
      maxWorkers: (raw['maxWorkers'] as num?)?.toInt() ?? 4,
      qualityThreshold: (raw['qualityThreshold'] as num?)?.toDouble() ?? 0,
    );
  }

  TaskStatus _mapStatus(TaskRunStatus status) => switch (status) {
    TaskRunStatus.completed => TaskStatus.completed,
    TaskRunStatus.partialSuccess => TaskStatus.partialSuccess,
    TaskRunStatus.cancelled => TaskStatus.cancelled,
    _ => TaskStatus.failed,
  };

  TaskStatus _mapAgentStatus(AgentBatchStatus status) => switch (status) {
    AgentBatchStatus.completed => TaskStatus.completed,
    AgentBatchStatus.partialSuccess => TaskStatus.partialSuccess,
    AgentBatchStatus.cancelled => TaskStatus.cancelled,
    _ => TaskStatus.failed,
  };
}

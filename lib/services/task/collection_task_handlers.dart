import 'package:sqflite/sqflite.dart';

import '../../core/errors/error_classification.dart';
import '../../core/task/task_cancellation.dart';
import '../../models/source_endpoint.dart';
import '../../models/task/task_record.dart';
import '../collectors/cancellable_content_fetcher.dart';
import '../collectors/collection_service.dart';
import '../collectors/collector_interface.dart';
import '../policies/collection_policy_engine.dart';
import '../policies/resource_budget_manager.dart';
import '../repositories/article_repository.dart';
import '../repositories/budget_repository.dart';
import '../repositories/policy_repository.dart';
import '../repositories/source_repository.dart';
import '../repositories/subscription_repository.dart';
import 'task_executor.dart';

/// 采集类任务处理器：单个任务内入口以有界并发执行，共享同一预算快照，
/// 单个入口失败不影响其他入口，最终返回 completed / partial_success / failed。
class CollectionTaskHandlers {
  CollectionTaskHandlers({
    required this.db,
    ContentFetcher? fetcher,
    this.maxEntryConcurrency = 3,
  })  : _fetcher = fetcher ?? SafeContentFetcher();

  final Database db;
  final ContentFetcher _fetcher;
  final int maxEntryConcurrency;

  Future<TaskOutcome> sourceCollection(
    TaskCommand cmd,
    TaskCancellationToken token,
    void Function(String label) progress,
  ) =>
      _runCollection(
        subscriptionId: cmd.subscriptionId,
        sourceId: cmd.sourceId,
        token: token,
        progress: progress,
      );

  Future<TaskOutcome> subscriptionCollection(
    TaskCommand cmd,
    TaskCancellationToken token,
    void Function(String label) progress,
  ) =>
      _runCollection(
        subscriptionId: cmd.subscriptionId,
        sourceId: cmd.sourceId,
        token: token,
        progress: progress,
      );

  Future<TaskOutcome> _runCollection({
    required String? subscriptionId,
    required String? sourceId,
    required TaskCancellationToken token,
    required void Function(String label) progress,
  }) async {
    if (subscriptionId == null) {
      return const TaskOutcome(
        status: TaskStatus.failed,
        error: '缺少订阅 ID',
        errorKind: TaskErrorKind.validationError,
      );
    }
    final sources = SourceRepository(db);
    final subscriptions = SubscriptionRepository(db, sources);
    final subscription = await subscriptions.getById(subscriptionId);
    if (subscription == null) {
      return const TaskOutcome(
        status: TaskStatus.failed,
        error: '订阅方案不存在或已被删除',
        errorKind: TaskErrorKind.validationError,
      );
    }
    final entries = <({String sourceId, SourceEndpoint endpoint})>[];
    for (final source in subscription.sources) {
      if (!source.source.enabled) continue;
      if (sourceId != null && source.source.sourceId != sourceId) continue;
      for (final endpoint in source.endpoints) {
        if (endpoint.enabled) {
          entries.add((sourceId: source.source.sourceId, endpoint: endpoint));
        }
      }
    }
    if (entries.isEmpty) {
      return const TaskOutcome(
        status: TaskStatus.failed,
        error: '没有启用的采集入口',
        errorKind: TaskErrorKind.validationError,
      );
    }

    final budgets = BudgetRepository(db);
    final budget = await budgets.getOrCreate(subscriptionId);
    final manager = ResourceBudgetManager(budgets, budget);
    final service = CollectionService(
      sources: sources,
      articles: ArticleRepository(db),
      fetcher: CancellableContentFetcher(_fetcher, token),
      policyEngine: CollectionPolicyEngine(PolicyRepository(db)),
      budgetManager: manager,
      subscriptionId: subscriptionId,
    );

    final results = <CollectionRunResult>[];
    var cursor = 0;
    final workers = List.generate(
      maxEntryConcurrency < entries.length ? maxEntryConcurrency : entries.length,
      (_) async {
        while (true) {
          token.throwIfCancelled();
          final idx = cursor++;
          if (idx >= entries.length) return;
          final item = entries[idx];
          progress('采集入口 ${idx + 1}/${entries.length}');
          results.add(
            await service.collectEndpoint(
              item.endpoint,
              sourceId: item.sourceId,
              subscriptionId: subscriptionId,
            ),
          );
        }
      },
    );
    try {
      await Future.wait(workers);
    } on TaskCancelledSignal {
      rethrow;
    }
    token.throwIfCancelled();

    var inserted = 0;
    var updated = 0;
    var filtered = 0;
    final errors = <String>[];
    for (final r in results) {
      inserted += r.inserted;
      updated += r.updated;
      filtered += r.filtered;
      if (r.error != null && r.error!.isNotEmpty) errors.add(r.error!);
    }
    final allCompleted = results.every((r) => r.status == CollectionJobStatus.completed);
    final anyCompleted = results.any((r) => r.status == CollectionJobStatus.completed);
    final anyBudget = results.any((r) => r.status == CollectionJobStatus.budgetExceeded);
    final status = allCompleted
        ? TaskStatus.completed
        : anyCompleted
        ? TaskStatus.partialSuccess
        : anyBudget
        ? TaskStatus.failed
        : TaskStatus.failed;
    return TaskOutcome(
      status: status,
      result: results,
      error: errors.isEmpty ? null : errors.join('；'),
      summary: {
        'inserted': inserted,
        'updated': updated,
        'filtered': filtered,
        'requests': manager.usage().requests,
        'endpoints': results.length,
      },
    );
  }
}

import 'package:sqflite/sqflite.dart';

import '../../models/scheduled_task_run.dart';
import '../../models/source_endpoint.dart';
import '../collectors/collection_service.dart';
import '../collectors/collector_interface.dart';
import '../policies/collection_policy_engine.dart';
import '../policies/resource_budget_manager.dart';
import '../repositories/article_repository.dart';
import '../repositories/budget_repository.dart';
import '../repositories/policy_repository.dart';
import '../repositories/schedule_repository.dart';
import '../repositories/source_repository.dart';
import '../repositories/subscription_repository.dart';
import 'subscription_scheduler.dart';

/// 生产环境调度执行器：按订阅读取来源/入口、采集规则与预算，
/// 复用 P1/P2 的真实采集与预算链路，不生成任何虚假采集结果。
///
/// 同一任务内所有入口共享同一份预算快照与管理器；不同订阅各自使用自己的
/// 规则与预算，不互相影响。
class ScheduledCollectionRunner {
  ScheduledCollectionRunner({required Database db, this.fetcher})
    : _db = db,
      _subscriptions = SubscriptionRepository(db, SourceRepository(db)),
      _articles = ArticleRepository(db),
      _policies = PolicyRepository(db),
      _budgets = BudgetRepository(db);

  final Database _db;
  final SubscriptionRepository _subscriptions;
  final ArticleRepository _articles;
  final PolicyRepository _policies;
  final BudgetRepository _budgets;
  final ContentFetcher? fetcher;

  Future<ScheduleExecutionResult> run(
    ScheduleExecutionContext context, {
    ContentFetcher? fetcherOverride,
    String? endpointId,
  }) async {
    final subscription = await _subscriptions.getById(context.subscriptionId);
    if (subscription == null) {
      return const ScheduleExecutionResult(
        status: TaskRunStatus.failed,
        error: '订阅方案不存在或已被删除',
      );
    }
    final endpoints = <({String sourceId, SourceEndpoint endpoint})>[];
    for (final source in subscription.sources) {
      if (!source.source.enabled) continue;
      if (context.sourceId != null &&
          source.source.sourceId != context.sourceId) {
        continue;
      }
      for (final endpoint in source.endpoints) {
        if (endpoint.enabled &&
            (endpointId == null || endpoint.endpointId == endpointId)) {
          endpoints.add((sourceId: source.source.sourceId, endpoint: endpoint));
        }
      }
    }
    if (endpoints.isEmpty) {
      return const ScheduleExecutionResult(
        status: TaskRunStatus.failed,
        error: '没有启用的采集入口',
      );
    }

    final budget = await _budgets.getOrCreate(context.subscriptionId);
    final manager = ResourceBudgetManager(_budgets, budget, now: context.now);
    final service = CollectionService(
      sources: SourceRepository(_db),
      articles: _articles,
      fetcher: fetcherOverride ?? fetcher,
      policyEngine: CollectionPolicyEngine(_policies),
      budgetManager: manager,
      subscriptionId: context.subscriptionId,
    );

    var inserted = 0;
    var updated = 0;
    var filtered = 0;
    final errors = <String>[];
    final statuses = <CollectionJobStatus>[];
    for (final item in endpoints) {
      final result = await service.collectEndpoint(
        item.endpoint,
        sourceId: item.sourceId,
        subscriptionId: context.subscriptionId,
      );
      inserted += result.inserted;
      updated += result.updated;
      filtered += result.filtered;
      statuses.add(result.status);
      if (result.error != null && result.error!.isNotEmpty) {
        errors.add(result.error!);
      }
    }
    final TaskRunStatus status;
    if (statuses.every((s) => s == CollectionJobStatus.completed)) {
      status = TaskRunStatus.completed;
    } else if (statuses.any((s) => s == CollectionJobStatus.completed)) {
      status = TaskRunStatus.partialSuccess;
    } else if (statuses.any((s) => s == CollectionJobStatus.budgetExceeded)) {
      status = TaskRunStatus.budgetExceeded;
    } else {
      status = TaskRunStatus.failed;
    }
    return ScheduleExecutionResult(
      status: status,
      inserted: inserted,
      updated: updated,
      filtered: filtered,
      requests: manager.usage().requests,
      error: errors.isEmpty ? null : errors.join('；'),
    );
  }
}

/// 基于已打开数据库组装生产调度器。
SubscriptionScheduler createSubscriptionScheduler(
  Database db, {
  ContentFetcher? fetcher,
  DateTime Function()? clock,
  Duration retryDelay = const Duration(minutes: 5),
  int maxAttempts = 2,
}) {
  final sources = SourceRepository(db);
  final subscriptions = SubscriptionRepository(db, sources);
  final schedules = ScheduleRepository(db);
  final runner = ScheduledCollectionRunner(db: db, fetcher: fetcher);
  return SubscriptionScheduler(
    schedules: schedules,
    subscriptions: subscriptions,
    runner: runner.run,
    clock: clock,
    retryDelay: retryDelay,
    maxAttempts: maxAttempts,
  );
}

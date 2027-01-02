import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../core/log.dart';
import '../models/raw_article.dart';
import '../models/source_endpoint.dart';
import '../models/source_registry.dart';
import '../models/task/task_record.dart';
import '../services/collectors/collection_service.dart';
import '../services/collectors/collector_interface.dart';
import '../services/database_service.dart';
import '../services/policies/collection_policy_engine.dart';
import '../services/policies/resource_budget_manager.dart';
import '../services/repositories/article_repository.dart';
import '../services/repositories/budget_repository.dart';
import '../services/repositories/policy_repository.dart';
import '../services/repositories/source_repository.dart';
import '../services/repositories/subscription_repository.dart';
import '../services/task/task_orchestrator.dart';

/// 采集状态，与 AppState / SourceState / SubscriptionState 分离。
///
/// P3.1-B：以 `Map<taskId, TaskViewState>` 跟踪多个并发任务，`running` 仅是
/// 「活动任务数 > 0」的派生兼容属性，不再作为禁止其他任务的全局门闩。
/// 注入 [orchestrator] 后，所有采集通过统一 TaskQueue 提交与取消。
class CollectionState extends ChangeNotifier {
  CollectionState({
    CollectionService? service,
    ArticleRepository? articles,
    SourceRepository? sources,
    PolicyRepository? policies,
    BudgetRepository? budgets,
    SubscriptionRepository? subscriptions,
    this.fetcher,
    this.subscriptionId,
    this.orchestrator,
  }) : _injectedService = service,
       _injectedArticles = articles,
       _injectedSources = sources,
       _injectedPolicies = policies,
       _injectedBudgets = budgets,
       _injectedSubscriptions = subscriptions;

  final CollectionService? _injectedService;
  final ArticleRepository? _injectedArticles;
  final SourceRepository? _injectedSources;
  final PolicyRepository? _injectedPolicies;
  final BudgetRepository? _injectedBudgets;
  final SubscriptionRepository? _injectedSubscriptions;
  final ContentFetcher? fetcher;
  final String? subscriptionId;
  final TaskOrchestrator? orchestrator;
  Future<Database>? _databaseFuture;

  Future<Database> get _database =>
      _databaseFuture ??= DatabaseService.instance.database;

  final Map<String, TaskViewState> _tasks = {};
  Object? _error;
  CollectionRunResult? _lastResult;
  List<RawArticleWithSources> _articles = [];
  String? _loadedKeyword;

  /// 兼容旧 UI：仅表示是否存在活动任务，不再阻止提交新任务。
  bool get running => _tasks.values.any((t) => t.status.isActive);
  Object? get error => _error;
  CollectionRunResult? get lastResult => _lastResult;
  List<RawArticleWithSources> get articles => List.unmodifiable(_articles);

  /// 多任务进度视图，供任务中心同时展示多个采集任务。
  List<TaskViewState> get tasks => List.unmodifiable(_tasks.values);

  bool cancelTask(String taskId) => orchestrator?.cancel(taskId) ?? false;

  void cancelAll() {
    for (final id in List<String>.from(_tasks.keys)) {
      orchestrator?.cancel(id);
    }
  }

  Future<CollectionService> _serviceFor(
    String? sourceId, {
    String? requestedSubscriptionId,
  }) async {
    final injected = _injectedService;
    if (injected != null) return injected;

    final sources = _injectedSources ?? SourceRepository(await _database);
    final articles = _injectedArticles ?? ArticleRepository(await _database);
    final policies = _injectedPolicies ?? PolicyRepository(await _database);
    final budgets = _injectedBudgets ?? BudgetRepository(await _database);

    var resolvedSubscriptionId = requestedSubscriptionId ?? subscriptionId;
    if (resolvedSubscriptionId == null && sourceId != null) {
      final subscriptions =
          _injectedSubscriptions ??
          SubscriptionRepository(await _database, sources);
      final active = await subscriptions.getAll(includeDisabled: false);
      for (final item in active) {
        if (item.sources.any((s) => s.source.sourceId == sourceId)) {
          resolvedSubscriptionId = item.profile.subscriptionId;
          break;
        }
      }
    }

    ResourceBudgetManager? manager;
    if (resolvedSubscriptionId != null) {
      final budget =
          await budgets.getForSubscription(resolvedSubscriptionId) ??
          await budgets.getOrCreate(resolvedSubscriptionId);
      manager = ResourceBudgetManager(budgets, budget);
    }

    return CollectionService(
      sources: sources,
      articles: articles,
      fetcher: fetcher,
      policyEngine: CollectionPolicyEngine(policies),
      budgetManager: manager,
      subscriptionId: resolvedSubscriptionId,
    );
  }

  /// 对单个启用的入口执行真实采集，并把结果持久化。
  Future<CollectionRunResult> collectEndpoint(
    SourceEndpoint endpoint, {
    String? sourceId,
    String? subscriptionId,
  }) =>
      _trackTask(
        type: TaskType.sourceCollection,
        subscriptionId: subscriptionId ?? this.subscriptionId,
        sourceId: sourceId ?? endpoint.sourceId,
        useQueue: false,
        action: () async {
          final service = await _serviceFor(
            sourceId ?? endpoint.sourceId,
            requestedSubscriptionId: subscriptionId,
          );
          final result = await service.collectEndpoint(
            endpoint,
            sourceId: sourceId ?? endpoint.sourceId,
            subscriptionId: subscriptionId,
          );
          _lastResult = result;
          if (result.error != null) _error = result.error;
          await loadArticles(
            sourceId: result.sourceId,
            keyword: _loadedKeyword,
          );
          return result;
        },
      );

  /// 采集一个信息源下所有启用的入口；注入队列时由队列有界并发执行，
  /// 单个入口失败不影响其余入口。
  Future<List<CollectionRunResult>> collectSource(
    SourceWithEndpoints source, {
    String? subscriptionId,
  }) =>
      _trackTask(
        type: TaskType.sourceCollection,
        subscriptionId: subscriptionId ?? this.subscriptionId,
        sourceId: source.source.sourceId,
        useQueue: true,
        action: () async {
          final service = await _serviceFor(
            source.source.sourceId,
            requestedSubscriptionId: subscriptionId,
          );
          final results = <CollectionRunResult>[];
          for (final endpoint in source.endpoints.where((e) => e.enabled)) {
            results.add(
              await service.collectEndpoint(
                endpoint,
                sourceId: source.source.sourceId,
                subscriptionId: subscriptionId,
              ),
            );
          }
          if (results.isNotEmpty) _lastResult = results.last;
          final errors = [
            for (final r in results)
              if (r.error != null) r.error!,
          ];
          if (errors.isNotEmpty) _error = errors.join('；');
          await loadArticles(sourceId: source.source.sourceId);
          return results;
        },
      );

  /// 独立于日报查询原始文章。
  Future<void> loadArticles({
    String? sourceId,
    String? keyword,
    int limit = 50,
  }) async {
    final repo = _injectedArticles ?? ArticleRepository(await _database);
    _articles = await repo.query(
      sourceId: sourceId,
      keyword: keyword,
      limit: limit,
    );
    _loadedKeyword = keyword;
    notifyListeners();
  }

  Future<T> _trackTask<T>({
    required TaskType type,
    required String? subscriptionId,
    required String? sourceId,
    required bool useQueue,
    required Future<T> Function() action,
  }) async {
    final queue = useQueue ? orchestrator : null;
    if (queue == null) {
      // 未注入队列时保持独立任务跟踪，不再设置全局互斥门闩。
      final id = 'local_${DateTime.now().microsecondsSinceEpoch}';
      _tasks[id] = TaskViewState(
        taskId: id,
        type: type,
        status: TaskStatus.running,
        subscriptionId: subscriptionId,
        sourceId: sourceId,
      );
      _error = null;
      notifyListeners();
      try {
        return await AppLog.trace(
          Layers.state,
          'CollectionState.${type.value}',
          action,
        );
      } catch (e, st) {
        _error = e;
        AppLog.fail(Layers.state, 'CollectionState.${type.value}', e, st);
        rethrow;
      } finally {
        _tasks.remove(id);
        notifyListeners();
      }
    }

    final command = TaskCommand(
      type: type,
      subscriptionId: subscriptionId,
      sourceId: sourceId,
      dedupeKey: subscriptionId != null && sourceId != null
          ? '${type.value}:$subscriptionId:$sourceId'
          : null,
    );
    _tasks[command.taskId] = TaskViewState(
      taskId: command.taskId,
      type: type,
      status: TaskStatus.queued,
      subscriptionId: subscriptionId,
      sourceId: sourceId,
    );
    _error = null;
    notifyListeners();
    try {
      final record = await queue.submitAndWait(command);
      _tasks[command.taskId] = TaskViewState(
        taskId: record.taskId,
        type: record.type,
        status: record.status,
        subscriptionId: record.subscriptionId,
        sourceId: record.sourceId,
        progressLabel: record.progressLabel,
        error: record.error,
        attempts: record.attempts,
      );
      if (record.error != null) _error = record.error;
      if (record.status == TaskStatus.failed ||
          record.status == TaskStatus.cancelled) {
        throw StateError(record.error ?? '采集任务未成功');
      }
      await loadArticles(sourceId: sourceId);
      if (record.result is T) return record.result as T;
      throw StateError('队列任务未返回预期结果（${record.taskId}）');
    } finally {
      // 保留终态一段时间供 UI 观察，随后清理；活动态实时同步。
      final current = _tasks[command.taskId];
      if (current != null && !current.status.isActive) {
        Future<void>.delayed(const Duration(seconds: 10), () {
          _tasks.remove(command.taskId);
          notifyListeners();
        });
      }
      notifyListeners();
    }
  }
}

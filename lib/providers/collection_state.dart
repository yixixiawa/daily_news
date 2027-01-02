import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../core/log.dart';
import '../models/raw_article.dart';
import '../models/scheduled_task_run.dart';
import '../models/source_endpoint.dart';
import '../models/source_registry.dart';
import '../models/task/task_record.dart';
import '../services/collectors/collection_service.dart';
import '../services/database_service.dart';
import '../services/repositories/article_repository.dart';
import '../services/repositories/source_repository.dart';
import '../services/repositories/subscription_repository.dart';
import '../services/scheduling/subscription_scheduler.dart';
import '../services/task/task_orchestrator.dart';

/// 采集状态，与 AppState / SourceState / SubscriptionState 分离。
///
/// P9.0：所有采集命令统一经应用级 [TaskOrchestrator] 提交，删除 queue 缺失时
/// 直接执行业务方法的静默回退；`running` 仅是「活动任务数 > 0」的派生属性。
class CollectionState extends ChangeNotifier {
  CollectionState({
    ArticleRepository? articles,
    this.subscriptionId,
    required this.orchestrator,
  }) : _injectedArticles = articles;

  final ArticleRepository? _injectedArticles;
  final String? subscriptionId;
  final TaskOrchestrator orchestrator;
  Future<Database>? _databaseFuture;

  Future<Database> get _database =>
      _databaseFuture ??= DatabaseService.instance.database;

  final Map<String, TaskViewState> _tasks = {};
  Object? _error;
  CollectionRunResult? _lastResult;
  List<RawArticleWithSources> _articles = [];

  /// 兼容旧 UI：仅表示是否存在活动任务，不再阻止提交新任务。
  bool get running => _tasks.values.any((t) => t.status.isActive);
  Object? get error => _error;
  CollectionRunResult? get lastResult => _lastResult;
  List<RawArticleWithSources> get articles => List.unmodifiable(_articles);

  /// 多任务进度视图，供任务中心同时展示多个采集任务。
  List<TaskViewState> get tasks => List.unmodifiable(_tasks.values);

  Future<bool> cancelTask(String taskId) => orchestrator.cancel(taskId);

  Future<void> cancelAll() async {
    for (final id in List<String>.from(_tasks.keys)) {
      await orchestrator.cancel(id);
    }
  }

  /// 按信息源反查所属订阅，保证统一队列命令携带完整 subscriptionId。
  Future<String?> _resolveSubscriptionId(String? sourceId) async {
    if (subscriptionId != null) return subscriptionId;
    if (sourceId == null) return null;
    final sources = SourceRepository(await _database);
    final subscriptions =
        SubscriptionRepository(await _database, sources);
    for (final item in await subscriptions.getAll(includeDisabled: false)) {
      if (item.sources.any((s) => s.source.sourceId == sourceId)) {
        return item.profile.subscriptionId;
      }
    }
    return null;
  }

  /// 对单个启用的入口执行真实采集，结果由统一队列持久化。
  Future<CollectionRunResult> collectEndpoint(
    SourceEndpoint endpoint, {
    String? sourceId,
    String? subscriptionId,
  }) async {
    final resolvedSourceId = sourceId ?? endpoint.sourceId;
    final resolvedSubscriptionId =
        subscriptionId ?? await _resolveSubscriptionId(resolvedSourceId);
    return _trackTask<CollectionRunResult>(
      type: TaskType.sourceCollection,
      subscriptionId: resolvedSubscriptionId,
      sourceId: resolvedSourceId,
      endpointId: endpoint.endpointId,
    );
  }

  /// 采集一个信息源下所有启用的入口；由统一队列执行并持久化结果。
  Future<List<CollectionRunResult>> collectSource(
    SourceWithEndpoints source, {
    String? subscriptionId,
  }) async {
    final resolvedSubscriptionId =
        subscriptionId ??
        await _resolveSubscriptionId(source.source.sourceId);
    return _trackTask<List<CollectionRunResult>>(
      type: TaskType.sourceCollection,
      subscriptionId: resolvedSubscriptionId,
      sourceId: source.source.sourceId,
    );
  }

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
    notifyListeners();
  }

  Future<T> _trackTask<T>({
    required TaskType type,
    required String? subscriptionId,
    required String? sourceId,
    String? endpointId,
  }) async {
    final command = TaskCommand(
      type: type,
      subscriptionId: subscriptionId,
      sourceId: sourceId,
      dedupeKey: subscriptionId != null && sourceId != null
          ? '${type.value}:$subscriptionId:$sourceId'
              '${endpointId != null ? ':$endpointId' : ''}'
          : null,
      payload: {
        'endpointId': ?endpointId,
      },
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
      final record = await orchestrator.submitAndWait(command);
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
      final result = _adaptResult<T>(
        record.result,
        sourceId: sourceId,
        endpointId: endpointId,
      );
      if (result is CollectionRunResult) {
        _lastResult = result;
      } else if (result is List<CollectionRunResult> && result.isNotEmpty) {
        _lastResult = result.last;
      }
      await loadArticles(sourceId: sourceId);
      return result;
    } catch (e, st) {
      _error = e;
      AppLog.fail(Layers.state, 'CollectionState.${type.value}', e, st);
      rethrow;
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

  /// 将统一队列的调度执行结果适配为采集 UI 既有结果类型。
  T _adaptResult<T>(
    Object? raw, {
    required String? sourceId,
    String? endpointId,
  }) {
    if (raw is T) return raw;
    if (raw is ScheduleExecutionResult) {
      final now = DateTime.now().toUtc();
      final single = CollectionRunResult(
        status: _mapRunStatus(raw.status),
        sourceId: sourceId ?? '',
        endpointId: endpointId ?? '',
        startedAt: now,
        finishedAt: now,
        inserted: raw.inserted,
        updated: raw.updated,
        filtered: raw.filtered,
        requestsMade: raw.requests,
        error: raw.error,
      );
      if (T == List<CollectionRunResult>) return [single] as T;
      if (T == CollectionRunResult) return single as T;
    }
    throw StateError('队列任务未返回预期结果（$T）');
  }

  CollectionJobStatus _mapRunStatus(TaskRunStatus status) => switch (status) {
    TaskRunStatus.completed => CollectionJobStatus.completed,
    TaskRunStatus.partialSuccess => CollectionJobStatus.partialSuccess,
    TaskRunStatus.cancelled => CollectionJobStatus.cancelled,
    TaskRunStatus.budgetExceeded => CollectionJobStatus.budgetExceeded,
    _ => CollectionJobStatus.failed,
  };
}

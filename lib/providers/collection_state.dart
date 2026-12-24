import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../core/log.dart';
import '../models/raw_article.dart';
import '../models/source_endpoint.dart';
import '../models/source_registry.dart';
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

/// 采集状态，与 AppState / SourceState / SubscriptionState 分离。
/// 仅持有采集进度、预算快照与原始文章查询结果，不承载订阅配置或 AI 编译逻辑。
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
  Future<Database>? _databaseFuture;

  Future<Database> get _database =>
      _databaseFuture ??= DatabaseService.instance.database;

  /// 每次手动采集任务都重新读取预算并生成新的预算快照与管理器：
  /// 用户修改预算后只影响后续任务，同一任务内（含多入口）共享同一份快照。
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
      // P2 手动采集尚未绑定具体订阅：优先使用包含该来源且启用中的订阅。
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

  bool _running = false;
  Object? _error;
  CollectionRunResult? _lastResult;
  List<RawArticleWithSources> _articles = [];
  String? _loadedKeyword;

  bool get running => _running;
  Object? get error => _error;
  CollectionRunResult? get lastResult => _lastResult;
  List<RawArticleWithSources> get articles => List.unmodifiable(_articles);

  /// 对单个启用的入口执行真实采集，并把结果持久化。
  Future<CollectionRunResult> collectEndpoint(
    SourceEndpoint endpoint, {
    String? sourceId,
    String? subscriptionId,
  }) => _guard('collectEndpoint', () async {
    final resolvedSourceId = sourceId ?? endpoint.sourceId;
    final service = await _serviceFor(
      resolvedSourceId,
      requestedSubscriptionId: subscriptionId,
    );
    final result = await service.collectEndpoint(
      endpoint,
      sourceId: resolvedSourceId,
      subscriptionId: subscriptionId,
    );
    _lastResult = result;
    if (result.error != null) _error = result.error;
    await loadArticles(sourceId: result.sourceId, keyword: _loadedKeyword);
    return result;
  });

  /// 采集一个信息源下所有启用的入口；单个入口失败不影响其余入口。
  Future<List<CollectionRunResult>> collectSource(
    SourceWithEndpoints source, {
    String? subscriptionId,
  }) => _guard('collectSource', () async {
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
  });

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

  Future<T> _guard<T>(String operation, Future<T> Function() action) async {
    if (_running) throw StateError('已有采集任务正在执行，请稍后重试');
    _running = true;
    _error = null;
    notifyListeners();
    try {
      return await AppLog.trace(
        Layers.state,
        'CollectionState.$operation',
        action,
      );
    } catch (e, st) {
      _error = e;
      AppLog.fail(Layers.state, 'CollectionState.$operation', e, st);
      rethrow;
    } finally {
      _running = false;
      notifyListeners();
    }
  }
}

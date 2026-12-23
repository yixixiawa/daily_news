import 'package:flutter/foundation.dart';

import '../core/log.dart';
import '../models/raw_article.dart';
import '../models/source_endpoint.dart';
import '../models/source_registry.dart';
import '../services/collectors/collection_service.dart';
import '../services/database_service.dart';
import '../services/repositories/article_repository.dart';
import '../services/repositories/source_repository.dart';

/// 采集状态，与 AppState / SourceState / SubscriptionState 分离。
/// 仅持有采集进度与原始文章查询结果，不承载订阅配置或 AI 编译逻辑。
class CollectionState extends ChangeNotifier {
  CollectionState({
    CollectionService? service,
    ArticleRepository? articles,
    SourceRepository? sources,
  }) : _injectedService = service,
       _injectedArticles = articles,
       _injectedSources = sources;

  final CollectionService? _injectedService;
  final ArticleRepository? _injectedArticles;
  final SourceRepository? _injectedSources;
  Future<CollectionService>? _serviceFuture;

  Future<CollectionService> get _service => _injectedService != null
      ? Future.value(_injectedService)
      : (_serviceFuture ??= _openService());

  Future<CollectionService> _openService() async {
    final db = await DatabaseService.instance.database;
    final sources = _injectedSources ?? SourceRepository(db);
    final articles = _injectedArticles ?? ArticleRepository(db);
    return CollectionService(sources: sources, articles: articles);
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
  }) => _guard('collectEndpoint', () async {
    final service = await _service;
    final result = await service.collectEndpoint(endpoint, sourceId: sourceId);
    _lastResult = result;
    if (result.error != null) _error = result.error;
    await loadArticles(sourceId: result.sourceId, keyword: _loadedKeyword);
    return result;
  });

  /// 采集一个信息源下所有启用的入口；单个入口失败不影响其余入口。
  Future<List<CollectionRunResult>> collectSource(SourceWithEndpoints source) =>
      _guard('collectSource', () async {
        final service = await _service;
        final results = <CollectionRunResult>[];
        for (final endpoint in source.endpoints.where((e) => e.enabled)) {
          results.add(
            await service.collectEndpoint(
              endpoint,
              sourceId: source.source.sourceId,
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
    final db = await DatabaseService.instance.database;
    final repo = _injectedArticles ?? ArticleRepository(db);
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

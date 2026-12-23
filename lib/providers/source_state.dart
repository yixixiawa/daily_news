import 'package:flutter/foundation.dart';

import '../core/ids.dart';
import '../core/log.dart';
import '../models/source_endpoint.dart';
import '../models/source_registry.dart';
import '../services/database_service.dart';
import '../services/discovery/endpoint_inspector.dart';
import '../services/discovery/source_detector.dart';
import '../services/repositories/source_repository.dart';

/// 信息源状态，与关键词、日报、订阅状态分离。
class SourceState extends ChangeNotifier {
  SourceState({SourceRepository? repository, EndpointInspector? inspector})
    : _injectedRepository = repository,
      _injectedInspector = inspector;

  final SourceRepository? _injectedRepository;
  final EndpointInspector? _injectedInspector;
  Future<SourceRepository>? _repositoryFuture;
  Future<SourceRepository> get _repository => _injectedRepository != null
      ? Future.value(_injectedRepository)
      : (_repositoryFuture ??= _openRepository());

  Future<SourceRepository> _openRepository() async =>
      SourceRepository(await DatabaseService.instance.database);

  List<SourceWithEndpoints> _sources = [];
  bool _loading = false;
  bool _mutating = false;
  bool _testing = false;
  Object? _error;

  List<SourceWithEndpoints> get sources => List.unmodifiable(_sources);
  int get enabledCount => _sources.where((item) => item.source.enabled).length;
  bool get loading => _loading;
  bool get mutating => _mutating;
  bool get testing => _testing;
  Object? get error => _error;

  Future<void> load() async {
    if (_loading) return;
    _loading = true;
    _error = null;
    notifyListeners();
    try {
      final repository = await _repository;
      _sources = await repository.getAll();
    } catch (e, st) {
      _error = e;
      AppLog.fail(Layers.state, 'SourceState.load', e, st);
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  Future<SourceWithEndpoints> createSource({
    required String name,
    required String url,
    String description = '',
    required String endpointType,
    bool sourceEnabled = true,
    bool endpointEnabled = true,
  }) async {
    return _mutate('createSource', () async {
      final uri = SourceDetector.requireSafeUrl(url);
      final repo = await _repository;
      final endpoint = SourceEndpoint(
        endpointId: newEndpointId(),
        sourceId: '',
        endpointUrl: uri.toString(),
        endpointType: endpointType,
        parserType: SourceDetector.inferParserType(endpointType) ?? 'auto',
        enabled: endpointEnabled,
      );
      final created = await repo.create(
        name: name,
        baseDomain: uri.host.toLowerCase(),
        sourceType: 'mixed',
        description: description,
        enabled: sourceEnabled,
        endpoints: [endpoint],
      );
      _sources = await repo.getAll();
      return created;
    });
  }

  Future<SourceWithEndpoints> updateSource(SourceRegistry source) async =>
      _mutate('updateSource', () async {
        final repo = await _repository;
        await repo.updateSource(source);
        _sources = await repo.getAll();
        return (await repo.getById(source.sourceId))!;
      });

  Future<void> setEnabled(String sourceId, bool enabled) =>
      _mutate('setEnabled', () async {
        final repo = await _repository;
        await repo.setEnabled(sourceId, enabled);
        _sources = await repo.getAll();
      });

  Future<SourceWithEndpoints> addEndpoint({
    required String sourceId,
    required String url,
    required String endpointType,
    bool enabled = true,
  }) async {
    final uri = SourceDetector.requireSafeUrl(url);
    return _mutate('addEndpoint', () async {
      final repo = await _repository;
      await repo.addEndpoint(
        sourceId,
        SourceEndpoint(
          endpointId: newEndpointId(),
          sourceId: sourceId,
          endpointUrl: uri.toString(),
          endpointType: endpointType,
          parserType: SourceDetector.inferParserType(endpointType) ?? 'auto',
          enabled: enabled,
        ),
      );
      _sources = await repo.getAll();
      return (await repo.getById(sourceId))!;
    });
  }

  Future<void> updateEndpoint(SourceEndpoint endpoint) =>
      _mutate('updateEndpoint', () async {
        final repo = await _repository;
        await repo.updateEndpoint(endpoint);
        _sources = await repo.getAll();
      });

  Future<void> setEndpointEnabled(String endpointId, bool enabled) =>
      _mutate('setEndpointEnabled', () async {
        final repo = await _repository;
        await repo.setEndpointEnabled(endpointId, enabled);
        _sources = await repo.getAll();
      });

  Future<void> deleteEndpoint(String endpointId) =>
      _mutate('deleteEndpoint', () async {
        final repo = await _repository;
        await repo.deleteEndpoint(endpointId);
        _sources = await repo.getAll();
      });

  Future<void> deleteSource(String sourceId) =>
      _mutate('deleteSource', () async {
        final repo = await _repository;
        await repo.deleteSource(sourceId);
        _sources = await repo.getAll();
      });

  /// 对未保存或已保存的入口进行真实连通性识别，不修改数据库。
  Future<EndpointInspection> probeUrl(String url) async {
    _testing = true;
    _error = null;
    notifyListeners();
    try {
      return await (_injectedInspector ?? EndpointInspector()).inspect(url);
    } catch (e, st) {
      _error = e;
      AppLog.fail(Layers.net, 'SourceState.probeUrl', e, st);
      rethrow;
    } finally {
      _testing = false;
      notifyListeners();
    }
  }

  Future<SourceDeleteImpact> getDeleteImpact(String sourceId) async =>
      (await _repository).getDeleteImpact(sourceId);

  /// 真正发起一次受限 HTTP 请求，并把结果写回入口健康字段。
  Future<EndpointInspection> testEndpoint(SourceEndpoint endpoint) async {
    _testing = true;
    _error = null;
    notifyListeners();
    final checkedAt = DateTime.now();
    try {
      final inspection = await (_injectedInspector ?? EndpointInspector())
          .inspect(endpoint.endpointUrl);
      await updateEndpoint(
        endpoint.copyWith(
          lastCheckedAt: checkedAt,
          lastSuccessAt: DateTime.now(),
          clearError: true,
        ),
      );
      return inspection;
    } catch (e, st) {
      AppLog.fail(Layers.net, 'SourceState.testEndpoint', e, st);
      try {
        await updateEndpoint(
          endpoint.copyWith(lastCheckedAt: checkedAt, lastError: e.toString()),
        );
      } catch (dbError, dbStack) {
        AppLog.fail(Layers.db, '记录入口检测失败', dbError, dbStack);
      }
      rethrow;
    } finally {
      _testing = false;
      notifyListeners();
    }
  }

  Future<T> _mutate<T>(String operation, Future<T> Function() action) async {
    if (_mutating) throw StateError('另一项信息源操作正在进行，请稍后重试');
    _mutating = true;
    _error = null;
    notifyListeners();
    try {
      return await AppLog.trace(Layers.state, 'SourceState.$operation', action);
    } catch (e, st) {
      _error = e;
      AppLog.fail(Layers.state, 'SourceState.$operation', e, st);
      rethrow;
    } finally {
      _mutating = false;
      notifyListeners();
    }
  }
}

String newEndpointId() => newLocalId('ep');

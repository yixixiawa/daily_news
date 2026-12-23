import 'package:flutter/foundation.dart';

import '../core/log.dart';
import '../models/subscription_profile.dart';
import '../services/database_service.dart';
import '../services/repositories/source_repository.dart';
import '../services/repositories/subscription_repository.dart';

/// 订阅方案状态。共享信息源由 SourceState 独立管理。
class SubscriptionState extends ChangeNotifier {
  SubscriptionState({SubscriptionRepository? repository})
    : _injectedRepository = repository;

  final SubscriptionRepository? _injectedRepository;
  Future<SubscriptionRepository>? _repositoryFuture;
  Future<SubscriptionRepository> get _repository => _injectedRepository != null
      ? Future.value(_injectedRepository)
      : (_repositoryFuture ??= _openRepository());

  Future<SubscriptionRepository> _openRepository() async =>
      SubscriptionRepository(
        await DatabaseService.instance.database,
        SourceRepository(await DatabaseService.instance.database),
      );

  List<SubscriptionWithSources> _subscriptions = [];
  bool _loading = false;
  bool _mutating = false;
  Object? _error;

  List<SubscriptionWithSources> get subscriptions =>
      List.unmodifiable(_subscriptions);
  bool get loading => _loading;
  bool get mutating => _mutating;
  Object? get error => _error;

  Future<void> load() async {
    if (_loading) return;
    _loading = true;
    _error = null;
    notifyListeners();
    try {
      _subscriptions = await (await _repository).getAll();
    } catch (e, st) {
      _error = e;
      AppLog.fail(Layers.state, 'SubscriptionState.load', e, st);
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  Future<SubscriptionWithSources> create({
    required String name,
    String description = '',
    List<String> sourceIds = const [],
  }) => _mutate('create', () async {
    final repo = await _repository;
    final result = await repo.create(
      name: name,
      description: description,
      sourceIds: sourceIds,
    );
    _subscriptions = await repo.getAll();
    return result;
  });

  Future<void> update(SubscriptionProfile profile, {List<String>? sourceIds}) =>
      _mutate('update', () async {
        final repo = await _repository;
        await repo.update(profile, sourceIds: sourceIds);
        _subscriptions = await repo.getAll();
      });

  Future<void> setSources(String subscriptionId, List<String> sourceIds) =>
      _mutate('setSources', () async {
        final repo = await _repository;
        await repo.setSources(subscriptionId, sourceIds);
        _subscriptions = await repo.getAll();
      });

  Future<void> setEnabled(String subscriptionId, bool enabled) =>
      _mutate('setEnabled', () async {
        final repo = await _repository;
        await repo.setEnabled(subscriptionId, enabled);
        _subscriptions = await repo.getAll();
      });

  Future<void> delete(String subscriptionId) => _mutate('delete', () async {
    final repo = await _repository;
    await repo.delete(subscriptionId);
    _subscriptions = await repo.getAll();
  });

  Future<T> _mutate<T>(String operation, Future<T> Function() action) async {
    if (_mutating) throw StateError('另一项订阅操作正在进行，请稍后重试');
    _mutating = true;
    _error = null;
    notifyListeners();
    try {
      return await AppLog.trace(
        Layers.state,
        'SubscriptionState.$operation',
        action,
      );
    } catch (e, st) {
      _error = e;
      AppLog.fail(Layers.state, 'SubscriptionState.$operation', e, st);
      rethrow;
    } finally {
      _mutating = false;
      notifyListeners();
    }
  }
}

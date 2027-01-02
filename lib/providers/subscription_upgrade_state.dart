import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../models/subscription/subscription_filters.dart';
import '../services/database_service.dart';
import '../services/repositories/subscription_upgrade_repository.dart';

/// 分类订阅与升级过滤条件状态（§7.2 C/D）。
class SubscriptionUpgradeState extends ChangeNotifier {
  SubscriptionUpgradeState({
    SubscriptionUpgradeRepository? repository,
    Future<Database>? database,
  })  : _injectedRepository = repository,
        _databaseFuture = database;

  final SubscriptionUpgradeRepository? _injectedRepository;
  Future<Database>? _databaseFuture;

  Future<SubscriptionUpgradeRepository> get _repository async =>
      _injectedRepository ??
      SubscriptionUpgradeRepository(
          await (_databaseFuture ??= DatabaseService.instance.database));

  String? _subscriptionId;
  SubscriptionFilters _filters = const SubscriptionFilters();
  List<Map<String, Object?>> _categories = [];
  Object? _error;

  String? get subscriptionId => _subscriptionId;
  SubscriptionFilters get filters => _filters;
  List<Map<String, Object?>> get categories => List.unmodifiable(_categories);
  Object? get error => _error;

  Future<void> load(String subscriptionId) async {
    _subscriptionId = subscriptionId;
    try {
      final repo = await _repository;
      final db = await (_databaseFuture ??= DatabaseService.instance.database);
      _filters = await repo.getFilters(subscriptionId);
      _categories = await db.query('news_categories',
          where: 'is_active = 1', orderBy: 'sort_order ASC');
      _error = null;
      notifyListeners();
    } catch (e) {
      _error = e;
      notifyListeners();
    }
  }

  Future<void> setCategories(List<String> categoryIds) async {
    if (_subscriptionId == null) return;
    await (await _repository).setCategories(_subscriptionId!, categoryIds);
    await load(_subscriptionId!);
  }

  Future<void> addEntity(String entity, {String type = 'entity'}) async {
    if (_subscriptionId == null) return;
    await (await _repository).addEntity(_subscriptionId!, entity, type: type);
    await load(_subscriptionId!);
  }

  Future<void> removeEntity(String entity, {String? type}) async {
    if (_subscriptionId == null) return;
    await (await _repository).removeEntity(_subscriptionId!, entity, type: type);
    await load(_subscriptionId!);
  }

  Future<void> updateFilters(SubscriptionFilters filters) async {
    if (_subscriptionId == null) return;
    await (await _repository).updateFilters(_subscriptionId!, filters);
    await load(_subscriptionId!);
  }
}

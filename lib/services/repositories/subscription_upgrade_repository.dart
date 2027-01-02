import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../../models/subscription/subscription_filters.dart';

/// 订阅升级 Repository（§7.2 C/D / v14）。
/// 所有关系表均 ON DELETE CASCADE 绑定到 subscription_profiles，
/// 删除订阅不会误删共享来源或原始文章。
class SubscriptionUpgradeRepository {
  SubscriptionUpgradeRepository(this._db);

  final Database _db;

  Future<void> setCategories(
    String subscriptionId,
    List<String> categoryIds,
  ) async =>
      _db.transaction((txn) async {
        await txn.delete('subscription_categories',
            where: 'subscription_id = ?', whereArgs: [subscriptionId]);
        final now = DateTime.now().toUtc().toIso8601String();
        for (final categoryId in categoryIds.toSet()) {
          await txn.insert('subscription_categories', {
            'subscription_id': subscriptionId,
            'category_id': categoryId,
            'created_at': now,
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
        }
      });

  Future<List<String>> getCategories(String subscriptionId) async {
    final rows = await _db.query('subscription_categories',
        columns: ['category_id'],
        where: 'subscription_id = ?',
        whereArgs: [subscriptionId]);
    return rows.map((r) => r['category_id'] as String).toList();
  }

  Future<void> addEntity(
    String subscriptionId,
    String entity, {
    String type = 'entity',
  }) async {
    final value = entity.trim();
    if (value.isEmpty) return;
    await _db.insert('subscription_entities', {
      'subscription_id': subscriptionId,
      'entity': value,
      'entity_type': type,
      'created_at': DateTime.now().toUtc().toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  Future<int> removeEntity(
    String subscriptionId,
    String entity, {
    String? type,
  }) =>
      _db.delete(
        'subscription_entities',
        where: type == null
            ? 'subscription_id = ? AND entity = ?'
            : 'subscription_id = ? AND entity = ? AND entity_type = ?',
        whereArgs: type == null ? [subscriptionId, entity] : [subscriptionId, entity, type],
      );

  Future<List<(String value, String type)>> getEntities(
    String subscriptionId,
  ) async {
    final rows = await _db.query('subscription_entities',
        where: 'subscription_id = ?', whereArgs: [subscriptionId]);
    return [
      for (final row in rows)
        (row['entity'] as String, row['entity_type'] as String? ?? 'entity'),
    ];
  }

  Future<void> updateFilters(
    String subscriptionId,
    SubscriptionFilters filters,
  ) =>
      _db.update(
        'subscription_profiles',
        {
          'min_quality_score':
              filters.minQualityScore.clamp(0.0, 1.0).toStringAsFixed(4),
          'since_hours': filters.sinceHours.clamp(
              0, SubscriptionFilters.hardMaxSinceHours),
          'max_push_per_day': filters.maxPushPerDay.clamp(
              1, SubscriptionFilters.hardMaxPushPerDay),
          'keywords_json': jsonEncode(filters.keywords),
          'events_json': jsonEncode(filters.events),
        },
        where: 'subscription_id = ?',
        whereArgs: [subscriptionId],
      );

  Future<SubscriptionFilters> getFilters(String subscriptionId) async {
    final rows = await _db.query('subscription_profiles',
        where: 'subscription_id = ?', whereArgs: [subscriptionId], limit: 1);
    if (rows.isEmpty) return const SubscriptionFilters();
    final row = rows.first;
    return SubscriptionFilters(
      categoryIds: await getCategories(subscriptionId),
      entities: await getEntities(subscriptionId),
      keywords: _decodeList(row['keywords_json'] as String?),
      events: _decodeList(row['events_json'] as String?),
      minQualityScore: (row['min_quality_score'] as num?)?.toDouble() ?? 0,
      sinceHours: (row['since_hours'] as num?)?.toInt() ?? 0,
      maxPushPerDay: (row['max_push_per_day'] as num?)?.toInt() ?? 20,
    );
  }

  static List<String> _decodeList(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      return (jsonDecode(raw) as List).map((e) => e.toString()).toList();
    } catch (_) {
      return const [];
    }
  }
}

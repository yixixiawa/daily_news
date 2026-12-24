import 'package:sqflite/sqflite.dart';

import '../../core/ids.dart';
import '../../core/log.dart';
import '../../models/source_endpoint.dart';
import '../../models/source_registry.dart';
import '../../models/subscription_profile.dart';
import 'source_repository.dart';

class SubscriptionWithSources {
  const SubscriptionWithSources(this.profile, this.sources);
  final SubscriptionProfile profile;
  final List<SourceWithEndpoints> sources;
}

/// 订阅方案 Repository。只调整关联，不修改或删除共享信息源。
class SubscriptionRepository {
  SubscriptionRepository(this._db, this._sources);

  final Database _db;
  final SourceRepository _sources;

  Future<List<SubscriptionWithSources>> getAll({
    bool includeDisabled = true,
  }) async {
    return AppLog.trace(Layers.db, 'SubscriptionRepository.getAll', () async {
      final rows = await _db.query(
        'subscription_profiles',
        orderBy: 'updated_at DESC',
      );
      final allSources = await _sources.getAll();
      final sourceMap = {
        for (final source in allSources) source.source.sourceId: source,
      };
      final links = await _db.query(
        'subscription_sources',
        orderBy: 'created_at ASC',
      );
      final grouped = <String, List<SourceWithEndpoints>>{};
      for (final link in links) {
        final source = sourceMap[link['source_id'] as String];
        if (source != null) {
          (grouped[link['subscription_id'] as String] ??= []).add(source);
        }
      }
      return [
        for (final row in rows)
          if (includeDisabled || (row['enabled'] as int) == 1)
            SubscriptionWithSources(
              SubscriptionProfile.fromMap(row),
              grouped[row['subscription_id'] as String] ?? [],
            ),
      ];
    });
  }

  Future<SubscriptionWithSources?> getById(String subscriptionId) async {
    final rows = await _db.query(
      'subscription_profiles',
      where: 'subscription_id = ?',
      whereArgs: [subscriptionId],
    );
    if (rows.isEmpty) return null;
    final sourceRows = await _db.rawQuery(
      '''
      SELECT sr.* FROM source_registry sr
      JOIN subscription_sources ss ON ss.source_id = sr.source_id
      WHERE ss.subscription_id = ? ORDER BY sr.name
    ''',
      [subscriptionId],
    );
    final endpoints = await _db.query('source_endpoints');
    final grouped = <String, List<SourceEndpoint>>{};
    for (final row in endpoints) {
      final endpoint = SourceEndpoint.fromMap(row);
      (grouped[endpoint.sourceId] ??= []).add(endpoint);
    }
    return SubscriptionWithSources(SubscriptionProfile.fromMap(rows.first), [
      for (final row in sourceRows)
        SourceWithEndpoints(
          SourceRegistry.fromMap(row),
          grouped[row['source_id'] as String] ?? const [],
        ),
    ]);
  }

  Future<SubscriptionWithSources> create({
    required String name,
    String description = '',
    List<String> sourceIds = const [],
    String schedule = 'manual',
    List<String> collectionPolicyIds = const [],
    String? resourceBudgetId,
    String? editorialTemplateId,
  }) async {
    final now = DateTime.now();
    final profile = SubscriptionProfile(
      subscriptionId: newLocalId('sub'),
      name: name.trim(),
      description: description.trim(),
      schedule: schedule,
      collectionPolicyIds: collectionPolicyIds,
      resourceBudgetId: resourceBudgetId,
      editorialTemplateId: editorialTemplateId,
      createdAt: now,
      updatedAt: now,
    );
    await AppLog.trace(Layers.db, 'SubscriptionRepository.create', () async {
      await _db.transaction((txn) async {
        await txn.insert('subscription_profiles', profile.toMap());
        await _replaceLinks(txn, profile.subscriptionId, sourceIds);
      });
    }, detail: profile.subscriptionId);
    return (await getById(profile.subscriptionId))!;
  }

  Future<void> update(
    SubscriptionProfile profile, {
    List<String>? sourceIds,
  }) async {
    await AppLog.trace(Layers.db, 'SubscriptionRepository.update', () async {
      await _db.transaction((txn) async {
        final changed = await txn.update(
          'subscription_profiles',
          profile.toMap(),
          where: 'subscription_id = ?',
          whereArgs: [profile.subscriptionId],
        );
        if (changed == 0) throw StateError('订阅方案不存在或已被删除');
        if (sourceIds != null) {
          await _replaceLinks(txn, profile.subscriptionId, sourceIds);
        }
      });
    }, detail: profile.subscriptionId);
  }

  Future<void> setSources(String subscriptionId, List<String> sourceIds) async {
    final profile = await getById(subscriptionId);
    if (profile == null) throw StateError('订阅方案不存在或已被删除');
    await update(profile.profile, sourceIds: sourceIds);
  }

  Future<void> setEnabled(String subscriptionId, bool enabled) async {
    final subscription = await getById(subscriptionId);
    if (subscription == null) throw StateError('订阅方案不存在或已被删除');
    await update(subscription.profile.copyWith(enabled: enabled));
  }

  Future<void> delete(String subscriptionId) async {
    await _db.delete(
      'subscription_profiles',
      where: 'subscription_id = ?',
      whereArgs: [subscriptionId],
    );
  }

  Future<void> _replaceLinks(
    DatabaseExecutor txn,
    String subscriptionId,
    List<String> sourceIds,
  ) async {
    final distinct = sourceIds.toSet().toList();
    for (final sourceId in distinct) {
      final exists = await txn.query(
        'source_registry',
        columns: ['source_id'],
        where: 'source_id = ?',
        whereArgs: [sourceId],
      );
      if (exists.isEmpty) throw StateError('所选信息源不存在，请刷新后重试');
    }
    await txn.delete(
      'subscription_sources',
      where: 'subscription_id = ?',
      whereArgs: [subscriptionId],
    );
    final now = DateTime.now().toIso8601String();
    for (final sourceId in distinct) {
      await txn.insert('subscription_sources', {
        'subscription_id': subscriptionId,
        'source_id': sourceId,
        'created_at': now,
      });
    }
  }
}

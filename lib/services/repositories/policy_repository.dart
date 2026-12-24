import 'package:sqflite/sqflite.dart';

import '../../core/log.dart';
import '../../models/collection_policy.dart';

/// 采集规则 Repository。规则按订阅隔离，可进一步收窄到指定来源/入口。
class PolicyRepository {
  PolicyRepository(this._db);

  final Database _db;

  Future<List<CollectionPolicy>> getAll({String? subscriptionId}) async {
    final rows = subscriptionId == null
        ? await _db.query(
            'collection_policies',
            orderBy: 'priority DESC, updated_at DESC',
          )
        : await _db.query(
            'collection_policies',
            where: 'subscription_id = ?',
            whereArgs: [subscriptionId],
            orderBy: 'priority DESC, updated_at DESC',
          );
    return rows.map(CollectionPolicy.fromMap).toList();
  }

  Future<CollectionPolicy?> getById(String policyId) async {
    final rows = await _db.query(
      'collection_policies',
      where: 'policy_id = ?',
      whereArgs: [policyId],
      limit: 1,
    );
    return rows.isEmpty ? null : CollectionPolicy.fromMap(rows.first);
  }

  Future<CollectionPolicy> create(CollectionPolicy policy) async {
    policy.validate();
    await AppLog.trace(Layers.db, 'PolicyRepository.create', () async {
      await _db.transaction((txn) async {
        await _validateScope(txn, policy);
        await txn.insert('collection_policies', {
          ...policy.toMap(),
          'policy_id': policy.policyId,
        });
      });
    }, detail: policy.policyId);
    return policy;
  }

  Future<void> update(CollectionPolicy policy) async {
    policy.validate();
    await AppLog.trace(Layers.db, 'PolicyRepository.update', () async {
      await _db.transaction((txn) async {
        await _validateScope(txn, policy);
        final changed = await txn.update(
          'collection_policies',
          policy.toMap(),
          where: 'policy_id = ?',
          whereArgs: [policy.policyId],
        );
        if (changed == 0) throw StateError('采集规则不存在或已被删除');
      });
    }, detail: policy.policyId);
  }

  Future<void> setEnabled(String policyId, bool enabled) async {
    await _db.update(
      'collection_policies',
      {
        'enabled': enabled ? 1 : 0,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      where: 'policy_id = ?',
      whereArgs: [policyId],
    );
  }

  Future<int> delete(String policyId) => _db.delete(
    'collection_policies',
    where: 'policy_id = ?',
    whereArgs: [policyId],
  );

  Future<void> _validateScope(
    DatabaseExecutor txn,
    CollectionPolicy policy,
  ) async {
    final sub = await txn.query(
      'subscription_profiles',
      columns: ['subscription_id'],
      where: 'subscription_id = ?',
      whereArgs: [policy.subscriptionId],
      limit: 1,
    );
    if (sub.isEmpty) throw StateError('所属订阅方案不存在');
    if (policy.sourceId != null) {
      final src = await txn.query(
        'source_registry',
        columns: ['source_id'],
        where: 'source_id = ?',
        whereArgs: [policy.sourceId],
        limit: 1,
      );
      if (src.isEmpty) throw StateError('规则绑定的信息源不存在');
    }
    if (policy.endpointId != null) {
      final ep = await txn.query(
        'source_endpoints',
        columns: ['source_id'],
        where: 'endpoint_id = ?',
        whereArgs: [policy.endpointId],
        limit: 1,
      );
      if (ep.isEmpty) throw StateError('规则绑定的入口不存在');
      if (policy.sourceId != null && ep.first['source_id'] != policy.sourceId) {
        throw StateError('入口不属于规则指定的信息源');
      }
    }
  }
}

import 'dart:convert';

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
        await _linkPolicy(txn, policy.subscriptionId, policy.policyId);
      });
    }, detail: policy.policyId);
    return policy;
  }

  Future<void> update(CollectionPolicy policy) async {
    policy.validate();
    await AppLog.trace(Layers.db, 'PolicyRepository.update', () async {
      await _db.transaction((txn) async {
        await _validateScope(txn, policy);
        final oldRows = await txn.query(
          'collection_policies',
          columns: ['subscription_id'],
          where: 'policy_id = ?',
          whereArgs: [policy.policyId],
          limit: 1,
        );
        final changed = await txn.update(
          'collection_policies',
          policy.toMap(),
          where: 'policy_id = ?',
          whereArgs: [policy.policyId],
        );
        if (changed == 0) throw StateError('采集规则不存在或已被删除');
        final oldSubscriptionId = oldRows.isEmpty
            ? null
            : oldRows.first['subscription_id'] as String?;
        if (oldSubscriptionId != null &&
            oldSubscriptionId != policy.subscriptionId) {
          await _unlinkPolicy(txn, oldSubscriptionId, policy.policyId);
          await _linkPolicy(txn, policy.subscriptionId, policy.policyId);
        }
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

  Future<int> delete(String policyId) async {
    return _db.transaction((txn) async {
      final rows = await txn.query(
        'collection_policies',
        columns: ['subscription_id'],
        where: 'policy_id = ?',
        whereArgs: [policyId],
        limit: 1,
      );
      final removed = await txn.delete(
        'collection_policies',
        where: 'policy_id = ?',
        whereArgs: [policyId],
      );
      if (removed > 0 && rows.isNotEmpty) {
        await _unlinkPolicy(
          txn,
          rows.first['subscription_id'] as String,
          policyId,
        );
      }
      return removed;
    });
  }

  /// 将规则 ID 同步进订阅方案的 collection_policy_ids 引用字段。
  Future<void> _linkPolicy(
    DatabaseExecutor txn,
    String subscriptionId,
    String policyId,
  ) async {
    final rows = await txn.query(
      'subscription_profiles',
      columns: ['collection_policy_ids'],
      where: 'subscription_id = ?',
      whereArgs: [subscriptionId],
      limit: 1,
    );
    if (rows.isEmpty) return;
    final ids = _decodeIds(rows.first['collection_policy_ids']);
    if (ids.contains(policyId)) return;
    ids.add(policyId);
    await _saveIds(txn, subscriptionId, ids);
  }

  Future<void> _unlinkPolicy(
    DatabaseExecutor txn,
    String subscriptionId,
    String policyId,
  ) async {
    final rows = await txn.query(
      'subscription_profiles',
      columns: ['collection_policy_ids'],
      where: 'subscription_id = ?',
      whereArgs: [subscriptionId],
      limit: 1,
    );
    if (rows.isEmpty) return;
    final ids = _decodeIds(rows.first['collection_policy_ids']);
    if (!ids.remove(policyId)) return;
    await _saveIds(txn, subscriptionId, ids);
  }

  Future<void> _saveIds(
    DatabaseExecutor txn,
    String subscriptionId,
    List<String> ids,
  ) async {
    await txn.rawUpdate(
      'UPDATE subscription_profiles '
      'SET collection_policy_ids = ?, '
      'config_version = config_version + 1, updated_at = ? '
      'WHERE subscription_id = ?',
      [
        jsonEncode(ids),
        DateTime.now().toUtc().toIso8601String(),
        subscriptionId,
      ],
    );
  }

  static List<String> _decodeIds(Object? raw) {
    if (raw is! String || raw.trim().isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return [
          for (final item in decoded)
            if (item is String && item.trim().isNotEmpty) item,
        ];
      }
    } on FormatException {
      // 损坏字段按空引用处理，后续写入会恢复为合法 JSON。
    }
    return [];
  }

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

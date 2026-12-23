import 'package:sqflite/sqflite.dart';

import '../../core/ids.dart';
import '../../core/log.dart';
import '../../models/source_endpoint.dart';
import '../../models/source_registry.dart';

/// 信息源业务 Repository。负责事务、约束和关联查询，不处理网络或 UI。
class SourceRepository {
  SourceRepository(this._db);

  final Database _db;

  Future<List<SourceWithEndpoints>> getAll({
    bool includeDisabled = true,
  }) async {
    return AppLog.trace(Layers.db, 'SourceRepository.getAll', () async {
      final rows = await _db.query(
        'source_registry',
        orderBy: 'updated_at DESC',
      );
      final sources = rows.map(SourceRegistry.fromMap).toList();
      if (sources.isEmpty) return [];
      final endpoints = await _db.query(
        'source_endpoints',
        orderBy: 'endpoint_url ASC',
      );
      final grouped = <String, List<SourceEndpoint>>{};
      for (final row in endpoints) {
        final endpoint = SourceEndpoint.fromMap(row);
        (grouped[endpoint.sourceId] ??= []).add(endpoint);
      }
      return [
        for (final source in sources)
          if (includeDisabled || source.enabled)
            SourceWithEndpoints(source, grouped[source.sourceId] ?? []),
      ];
    });
  }

  Future<SourceWithEndpoints?> getById(String sourceId) async {
    final rows = await _db.query(
      'source_registry',
      where: 'source_id = ?',
      whereArgs: [sourceId],
    );
    if (rows.isEmpty) return null;
    final endpoints = await _db.query(
      'source_endpoints',
      where: 'source_id = ?',
      whereArgs: [sourceId],
      orderBy: 'endpoint_url ASC',
    );
    return SourceWithEndpoints(
      SourceRegistry.fromMap(rows.first),
      endpoints.map(SourceEndpoint.fromMap).toList(),
    );
  }

  Future<SourceWithEndpoints> create({
    required String name,
    required String baseDomain,
    required String sourceType,
    String description = '',
    bool enabled = true,
    List<SourceEndpoint> endpoints = const [],
  }) async {
    final now = DateTime.now();
    final source = SourceRegistry(
      sourceId: newLocalId('src'),
      name: name.trim(),
      baseDomain: baseDomain.trim().toLowerCase(),
      description: description.trim(),
      sourceType: sourceType,
      enabled: enabled,
      createdAt: now,
      updatedAt: now,
    );
    await AppLog.trace(Layers.db, 'SourceRepository.create', () async {
      await _db.transaction((txn) async {
        await txn.insert('source_registry', source.toMap());
        for (final endpoint in endpoints) {
          await _insertEndpoint(txn, endpoint, source.sourceId);
        }
      });
    }, detail: source.sourceId);
    return SourceWithEndpoints(source, endpoints);
  }

  Future<void> updateSource(SourceRegistry source) async {
    await AppLog.trace(Layers.db, 'SourceRepository.updateSource', () async {
      final changed = await _db.update(
        'source_registry',
        source.toMap(),
        where: 'source_id = ?',
        whereArgs: [source.sourceId],
      );
      if (changed == 0) throw StateError('信息源不存在或已被删除');
    }, detail: source.sourceId);
  }

  Future<void> setEnabled(String sourceId, bool enabled) async {
    final source = await getById(sourceId);
    if (source == null) throw StateError('信息源不存在或已被删除');
    await updateSource(source.source.copyWith(enabled: enabled));
  }

  Future<void> addEndpoint(String sourceId, SourceEndpoint endpoint) async {
    await AppLog.trace(Layers.db, 'SourceRepository.addEndpoint', () async {
      await _db.transaction((txn) async {
        await _insertEndpoint(txn, endpoint, sourceId);
        await txn.update(
          'source_registry',
          {'updated_at': DateTime.now().toIso8601String()},
          where: 'source_id = ?',
          whereArgs: [sourceId],
        );
      });
    }, detail: sourceId);
  }

  Future<void> updateEndpoint(SourceEndpoint endpoint) async {
    await _db.update(
      'source_endpoints',
      endpoint.toMap(),
      where: 'endpoint_id = ?',
      whereArgs: [endpoint.endpointId],
    );
  }

  Future<void> setEndpointEnabled(String endpointId, bool enabled) async {
    await _db.update(
      'source_endpoints',
      {'enabled': enabled ? 1 : 0},
      where: 'endpoint_id = ?',
      whereArgs: [endpointId],
    );
  }

  Future<void> deleteEndpoint(String endpointId) async {
    await _db.delete(
      'source_endpoints',
      where: 'endpoint_id = ?',
      whereArgs: [endpointId],
    );
  }

  /// 删除前由调用方展示 [SourceDeleteImpact]；这里在事务中再次保证关联一致。
  Future<void> deleteSource(String sourceId) async {
    await AppLog.trace(Layers.db, 'SourceRepository.deleteSource', () async {
      await _db.transaction((txn) async {
        await txn.delete(
          'source_endpoints',
          where: 'source_id = ?',
          whereArgs: [sourceId],
        );
        final changed = await txn.delete(
          'source_registry',
          where: 'source_id = ?',
          whereArgs: [sourceId],
        );
        if (changed == 0) throw StateError('信息源不存在或已被删除');
      });
    }, detail: sourceId);
  }

  Future<SourceDeleteImpact> getDeleteImpact(String sourceId) async {
    final source = await getById(sourceId);
    if (source == null) throw StateError('信息源不存在或已被删除');
    final rows = await _db.rawQuery(
      '''
      SELECT p.subscription_id, p.name FROM subscription_profiles p
      JOIN subscription_sources ss ON ss.subscription_id = p.subscription_id
      WHERE ss.source_id = ? ORDER BY p.name
    ''',
      [sourceId],
    );
    return SourceDeleteImpact(
      sourceName: source.source.name,
      endpointCount: source.endpoints.length,
      subscriptions: [
        for (final row in rows)
          SubscriptionReference(
            row['subscription_id'] as String,
            row['name'] as String,
          ),
      ],
    );
  }

  Future<void> _insertEndpoint(
    DatabaseExecutor txn,
    SourceEndpoint endpoint,
    String sourceId,
  ) async {
    final exists = await txn.query(
      'source_registry',
      columns: ['source_id'],
      where: 'source_id = ?',
      whereArgs: [sourceId],
    );
    if (exists.isEmpty) throw StateError('信息源不存在或已被删除');
    final normalized = endpoint.copyWith(endpointUrl: endpoint.endpointUrl);
    await txn.insert('source_endpoints', {
      ...normalized.toMap(),
      'source_id': sourceId,
    });
  }
}

class SubscriptionReference {
  const SubscriptionReference(this.subscriptionId, this.name);
  final String subscriptionId;
  final String name;
}

class SourceDeleteImpact {
  const SourceDeleteImpact({
    required this.sourceName,
    required this.endpointCount,
    required this.subscriptions,
  });

  final String sourceName;
  final int endpointCount;
  final List<SubscriptionReference> subscriptions;
}

import 'package:daily_news/core/ids.dart';
import 'package:daily_news/models/source_endpoint.dart';
import 'package:daily_news/services/db_migrations.dart';
import 'package:daily_news/services/repositories/source_repository.dart';
import 'package:daily_news/services/repositories/subscription_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('全新安装可回放 v1-v6 并执行 P0 CRUD', () async {
    final db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: kDbVersion,
        onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
        onCreate: (db, version) async {
          for (var v = 1; v <= version; v++) {
            for (final sql in kMigrations[v]!) {
              await db.execute(sql);
            }
          }
        },
      ),
    );
    final sources = SourceRepository(db);
    final subscriptions = SubscriptionRepository(db, sources);
    for (var i = 0; i < 10; i++) {
      await sources.create(
        name: '来源 $i',
        baseDomain: 'site$i.example',
        sourceType: 'mixed',
        endpoints: [
          SourceEndpoint(
            endpointId: newLocalId('ep'),
            sourceId: '',
            endpointUrl: 'https://site$i.example/feed.xml',
            endpointType: 'rss',
          ),
          SourceEndpoint(
            endpointId: newLocalId('ep'),
            sourceId: '',
            endpointUrl: 'https://site$i.example/blog',
            endpointType: 'webpage',
          ),
        ],
      );
    }
    expect(await sources.getAll(), hasLength(10));
    final source = (await sources.getAll()).first;
    expect(source.endpoints, hasLength(2));
    await sources.setEndpointEnabled(source.endpoints.first.endpointId, false);
    expect(
      (await sources.getById(source.source.sourceId))!.enabledEndpointCount,
      1,
    );
    await sources.setEnabled(source.source.sourceId, false);
    expect(await sources.getAll(includeDisabled: false), hasLength(9));
    expect(
      (await sources.getById(source.source.sourceId))!.source.enabled,
      isFalse,
    );
    await subscriptions.create(
      name: '订阅 A',
      sourceIds: [source.source.sourceId],
    );
    await subscriptions.create(
      name: '订阅 B',
      sourceIds: [source.source.sourceId],
    );
    final impact = await sources.getDeleteImpact(source.source.sourceId);
    expect(impact.endpointCount, 2);
    expect(
      impact.subscriptions.map((e) => e.name),
      containsAll(['订阅 A', '订阅 B']),
    );
    await subscriptions.delete(
      (await subscriptions.getAll()).first.profile.subscriptionId,
    );
    expect(
      (await sources.getDeleteImpact(source.source.sourceId)).subscriptions,
      hasLength(1),
    );
    expect(await sources.getAll(), hasLength(10));
    await sources.deleteSource(source.source.sourceId);
    expect(
      (await subscriptions.getAll()).every((s) => s.sources.isEmpty),
      isTrue,
    );
    await db.close();
  });

  test('重复 URL 写入失败并回滚，不留下部分来源', () async {
    final db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: kDbVersion,
        onCreate: (db, version) async {
          for (var v = 1; v <= version; v++) {
            for (final sql in kMigrations[v]!) {
              await db.execute(sql);
            }
          }
        },
      ),
    );
    final repo = SourceRepository(db);
    await repo.create(
      name: '已有来源',
      baseDomain: 'one.example',
      sourceType: 'rss',
      endpoints: [
        SourceEndpoint(
          endpointId: newLocalId('ep'),
          sourceId: '',
          endpointUrl: 'https://one.example/feed',
          endpointType: 'rss',
        ),
      ],
    );
    await expectLater(
      repo.create(
        name: '不应保存',
        baseDomain: 'two.example',
        sourceType: 'rss',
        endpoints: [
          SourceEndpoint(
            endpointId: newLocalId('ep'),
            sourceId: '',
            endpointUrl: 'https://one.example/feed',
            endpointType: 'rss',
          ),
        ],
      ),
      throwsA(isA<DatabaseException>()),
    );
    expect(await repo.getAll(), hasLength(1));
    await db.close();
  });

  test('来源、入口与订阅在关闭数据库后仍可恢复', () async {
    final dir = await databaseFactory.getDatabasesPath();
    final path = p.join(dir, 'source_persistence_test.db');
    await databaseFactory.deleteDatabase(path);
    Future<Database> open() => databaseFactory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: kDbVersion,
        onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
        onCreate: (db, version) async {
          for (var v = 1; v <= version; v++) {
            for (final sql in kMigrations[v]!) {
              await db.execute(sql);
            }
          }
        },
      ),
    );
    var db = await open();
    var sources = SourceRepository(db);
    final created = await sources.create(
      name: '持久来源',
      baseDomain: 'persist.example',
      sourceType: 'rss',
      endpoints: [
        SourceEndpoint(
          endpointId: newLocalId('ep'),
          sourceId: '',
          endpointUrl: 'https://persist.example/rss',
          endpointType: 'rss',
        ),
      ],
    );
    var subscriptions = SubscriptionRepository(db, sources);
    await subscriptions.create(
      name: '持久订阅',
      sourceIds: [created.source.sourceId],
    );
    await db.close();
    db = await open();
    sources = SourceRepository(db);
    subscriptions = SubscriptionRepository(db, sources);
    expect(
      (await sources.getById(created.source.sourceId))!.endpoints,
      hasLength(1),
    );
    expect(
      (await subscriptions.getAll()).single.sources.single.source.name,
      '持久来源',
    );
    await db.close();
    await databaseFactory.deleteDatabase(path);
  });

  test('订阅更新只改变关联，不删除共享来源', () async {
    final db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: kDbVersion,
        onCreate: (db, version) async {
          for (var v = 1; v <= version; v++) {
            for (final sql in kMigrations[v]!) {
              await db.execute(sql);
            }
          }
        },
      ),
    );
    final sources = SourceRepository(db);
    final first = await sources.create(
      name: '共享来源',
      baseDomain: 'shared.example',
      sourceType: 'webpage',
    );
    final second = await sources.create(
      name: '另一个来源',
      baseDomain: 'other.example',
      sourceType: 'webpage',
    );
    final subs = SubscriptionRepository(db, sources);
    final sub = await subs.create(
      name: '共享订阅',
      sourceIds: [first.source.sourceId],
    );
    await subs.update(
      sub.profile,
      sourceIds: [first.source.sourceId, second.source.sourceId],
    );
    expect(
      (await subs.getById(sub.profile.subscriptionId))!.sources,
      hasLength(2),
    );
    expect(await sources.getAll(), hasLength(2));
    expect(sub.profile.configVersion, 1);
    await db.close();
  });
}

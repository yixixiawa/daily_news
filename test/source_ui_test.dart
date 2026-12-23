import 'package:daily_news/providers/source_state.dart';
import 'package:daily_news/providers/subscription_state.dart';
import 'package:daily_news/screens/source_detail_screen.dart';
import 'package:daily_news/screens/source_management_screen.dart';
import 'package:daily_news/screens/subscription_management_screen.dart';
import 'package:daily_news/services/db_migrations.dart';
import 'package:daily_news/services/discovery/endpoint_inspector.dart';
import 'package:daily_news/services/repositories/source_repository.dart';
import 'package:daily_news/services/repositories/subscription_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<void> pumpUi(WidgetTester tester) async {
  // sqflite FFI 的响应来自真实 isolate；给事件循环执行时间，不等待虚假的动画稳定。
  for (var i = 0; i < 16; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

class _Inspector extends EndpointInspector {
  @override
  Future<EndpointInspection> inspect(String url) async => EndpointInspection(
    url: url,
    detectedType: 'rss',
    parserType: 'feed',
    statusCode: 200,
    contentType: 'application/rss+xml',
    sampledBytes: 128,
  );
}

void main() {
  late Database db;
  late SourceRepository sourceRepo;
  late SourceState sourceState;
  late SubscriptionState subscriptionState;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    db = await databaseFactory.openDatabase(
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
    sourceRepo = SourceRepository(db);
    sourceState = SourceState(repository: sourceRepo, inspector: _Inspector());
    subscriptionState = SubscriptionState(
      repository: SubscriptionRepository(db, sourceRepo),
    );
  });

  tearDown(() async {
    sourceState.dispose();
    subscriptionState.dispose();
    await db.close();
  });

  Widget hosts(Widget child) => MultiProvider(
    providers: [
      ChangeNotifierProvider.value(value: sourceState),
      ChangeNotifierProvider.value(value: subscriptionState),
    ],
    child: MaterialApp(home: child),
  );

  testWidgets('可从界面添加信息源并在详情检测入口', (tester) async {
    await tester.pumpWidget(hosts(const SourceManagementScreen()));
    await pumpUi(tester);
    expect(find.text('还没有信息源'), findsOneWidget);

    await tester.tap(find.text('添加信息源'));
    await pumpUi(tester);
    expect(find.text('添加信息源'), findsNWidgets(2));
    await tester.enterText(find.byType(TextFormField).at(0), '示例技术站');
    await tester.enterText(
      find.byType(TextFormField).at(1),
      'https://example.com/feed.xml',
    );
    await tester.tap(find.text('保存'));
    await pumpUi(tester);
    expect(find.text('示例技术站'), findsOneWidget);
    expect(sourceState.sources.single.endpoints.single.endpointType, 'rss');

    await tester.tap(find.text('示例技术站'));
    await pumpUi(tester);
    expect(find.text('采集入口'), findsOneWidget);
    await tester.tap(find.text('测试连通性'));
    await pumpUi(tester);
    expect(
      sourceState.sources.single.endpoints.single.lastSuccessAt,
      isNotNull,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('订阅可选择共享来源且删除订阅不删除来源', (tester) async {
    await tester.runAsync(() async {
      await sourceState.createSource(
        name: '共享来源',
        url: 'https://example.com/feed',
        endpointType: 'rss',
      );
      await subscriptionState.create(
        name: '订阅 A',
        sourceIds: [sourceState.sources.single.source.sourceId],
      );
      await subscriptionState.create(
        name: '订阅 B',
        sourceIds: [sourceState.sources.single.source.sourceId],
      );
    });
    await tester.pumpWidget(hosts(const SubscriptionManagementScreen()));
    await pumpUi(tester);
    expect(find.text('订阅 A'), findsOneWidget);
    expect(find.text('订阅 B'), findsOneWidget);
    expect(
      subscriptionState.subscriptions.every((s) => s.sources.length == 1),
      isTrue,
    );

    await tester.tap(find.byTooltip('订阅操作').first);
    await pumpUi(tester);
    await tester.tap(find.text('删除'));
    await pumpUi(tester);
    expect(find.textContaining('信息源会保留'), findsOneWidget);
    await tester.tap(find.text('确认删除'));
    await pumpUi(tester);
    expect(subscriptionState.subscriptions, hasLength(1));
    expect(sourceState.sources, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('删除来源前展示关联订阅及入口数量', (tester) async {
    final source = (await tester.runAsync(() async {
      await sourceState.createSource(
        name: '待删除来源',
        url: 'https://example.com/feed',
        endpointType: 'rss',
      );
      final created = sourceState.sources.single;
      await subscriptionState.create(
        name: '关联订阅',
        sourceIds: [created.source.sourceId],
      );
      return created;
    }))!;
    await tester.pumpWidget(
      hosts(SourceDetailScreen(sourceId: source.source.sourceId)),
    );
    await pumpUi(tester);
    await tester.tap(find.byTooltip('删除信息源'));
    await pumpUi(tester);
    expect(find.text('将删除“待删除来源”及其 1 个入口，此操作不可撤销。'), findsOneWidget);
    expect(find.textContaining('关联订阅'), findsOneWidget);
    await tester.tap(find.text('确认删除'));
    await pumpUi(tester);
    expect(await tester.runAsync(() => sourceRepo.getAll()) ?? [], isEmpty);
    expect(sourceState.sources, isEmpty);
    expect(subscriptionState.subscriptions.single.sources, isEmpty);
    expect(tester.takeException(), isNull);
  });
}

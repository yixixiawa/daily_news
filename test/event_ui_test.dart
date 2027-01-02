import 'package:daily_news/providers/event_state.dart';
import 'package:daily_news/screens/events/event_screen.dart';
import 'package:daily_news/services/events/event_aggregation_service.dart';
import 'package:daily_news/services/repositories/event_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite/sqflite.dart';

import 'helpers/migration_test_db.dart';

Future<void> pumpUi(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  setUpAll(initTestFfi);

  late Database db;
  late EventState state;

  setUp(() async {
    db = await openMigratedTestDb();
    const ts = '2026-12-25T12:00:00.000Z';
    await db.insert('source_registry', {
      'source_id': 'src_ui',
      'name': 'UI 来源',
      'base_domain': 'ui.example.com',
      'source_type': 'rss',
      'created_at': ts,
      'updated_at': ts,
    });
    await db.insert('source_endpoints', {
      'endpoint_id': 'ep_src_ui',
      'source_id': 'src_ui',
      'endpoint_url': 'https://ui.example.com/feed.xml',
      'endpoint_type': 'rss',
    });
    await db.insert('raw_articles', {
      'article_id': 'art_ui',
      'canonical_url': 'https://ui.example.com/a',
      'title': 'AI 模型发布事件报道',
      'content': '这是一段足够长的正文内容，用于验证事件融合与质量评分在页面上的展示效果，包含主题相关关键词与背景信息。' * 4,
      'summary': '摘要',
      'published_at': '2026-12-25T08:00:00.000Z',
      'fetched_at': ts,
      'content_hash': 'hash_art_ui',
      'extraction_status': 'success',
    });
    await db.insert('article_sources', {
      'article_id': 'art_ui',
      'source_id': 'src_ui',
      'endpoint_id': 'ep_src_ui',
      'original_url': 'https://ui.example.com/a',
      'first_seen_at': ts,
      'last_seen_at': ts,
    });
    final repo = EventRepository(db);
    state = EventState(
      repository: repo,
      aggregation: EventAggregationService(db: db, repository: repo),
    );
  });

  tearDown(() async {
    await db.close();
  });

  testWidgets('事件页可融合并展示事件、报道与评分版本', (tester) async {
    await tester.pumpWidget(
      ChangeNotifierProvider<EventState>.value(
        value: state,
        child: const MaterialApp(home: EventScreen()),
      ),
    );
    await pumpUi(tester);
    expect(find.text('新闻事件'), findsOneWidget);
    expect(find.text('融合并评分'), findsOneWidget);
    await tester.runAsync(() => state.aggregate());
    await pumpUi(tester);
    expect(state.events, isNotEmpty);
    expect(find.textContaining('AI 模型发布事件报道'), findsWidgets);
    await tester.runAsync(
        () => state.selectEvent(state.events.first['event_id'] as String));
    await pumpUi(tester);
    expect(find.text('合并 / 拆分审计'), findsOneWidget);
    expect(state.selectedEventArticles, isNotEmpty);
  });
}

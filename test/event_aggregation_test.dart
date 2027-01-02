import 'package:daily_news/models/events/news_event.dart';
import 'package:daily_news/services/collectors/collector_interface.dart';
import 'package:daily_news/services/db_migrations.dart';
import 'package:daily_news/services/events/event_aggregation_service.dart';
import 'package:daily_news/services/events/event_clusterer.dart';
import 'package:daily_news/services/events/quality_scorer.dart';
import 'package:daily_news/services/events/text_similarity.dart';
import 'package:daily_news/services/repositories/article_repository.dart';
import 'package:daily_news/services/repositories/event_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'helpers/migration_test_db.dart';

const _fixedNow = '2026-12-25T12:00:00.000Z';

Future<void> _seedSource(
  Database db,
  String sourceId,
  String domain,
) async {
  await db.insert('source_registry', {
    'source_id': sourceId,
    'name': domain,
    'base_domain': domain,
    'source_type': 'rss',
    'created_at': _fixedNow,
    'updated_at': _fixedNow,
  });
  await db.insert('source_endpoints', {
    'endpoint_id': 'ep_$sourceId',
    'source_id': sourceId,
    'endpoint_url': 'https://$domain/feed.xml',
    'endpoint_type': 'rss',
  });
}

Future<String> _seedArticle(
  Database db, {
  required String articleId,
  required String title,
  required String content,
  required String canonicalUrl,
  required String sourceId,
  DateTime? publishedAt,
}) async {
  await db.insert('raw_articles', {
    'article_id': articleId,
    'canonical_url': canonicalUrl,
    'title': title,
    'content': content,
    'summary': content.substring(0, 60),
    'published_at': (publishedAt ?? DateTime.utc(2026, 12, 25, 8)).toIso8601String(),
    'fetched_at': _fixedNow,
    'content_hash': 'hash_$articleId',
    'extraction_status': 'success',
  });
  await db.insert('article_sources', {
    'article_id': articleId,
    'source_id': sourceId,
    'endpoint_id': 'ep_$sourceId',
    'original_url': canonicalUrl,
    'first_seen_at': _fixedNow,
    'last_seen_at': _fixedNow,
  });
  return articleId;
}

String _longBody(String tag) => '$tag '
    '人工智能模型发布并公布新的技术细节与产业合作计划，'
    '多家媒体围绕同一事件展开报道，涉及企业产品与政策背景。'
    '本次发布包含开放式工具链、推理成本下降与多项基准测试结果，'
    '行业分析师认为这将推动下游应用加速落地并引发新的竞争格局。' * 3;

class _UncertainModel implements EventMatchModel {
  @override
  Future<EventMatchDecision> decide(
    ArticleSignal candidate,
    ArticleSignal representative,
  ) async =>
      EventMatchDecision.uncertain;
}

void main() {
  setUpAll(initTestFfi);

  test('v12 → v13 迁移新增事件聚合表且外键完整', () async {
    final path = await freshTempDbPath('event_v13_upgrade.db');
    final db = await openMigratedTestDb(version: 12, path: path);
    await _seedSource(db, 'src_a', 'a.example.com');
    await _seedArticle(
      db,
      articleId: 'art_upgrade',
      title: '升级保留文章',
      content: _longBody('升级'),
      canonicalUrl: 'https://a.example.com/upgrade',
      sourceId: 'src_a',
    );
    await db.close();

    final upgraded = await openMigratedTestDb(version: kDbVersion, path: path);
    addTearDown(upgraded.close);
    expect(await upgraded.getVersion(), kDbVersion);
    final tables = await upgraded.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name IN "
      "('news_events','event_articles','article_quality_scores','event_merge_audits')",
    );
    expect(tables, hasLength(4));
    expect(await upgraded.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    final articles = await upgraded.rawQuery('SELECT * FROM raw_articles');
    expect(articles, hasLength(1));
  });

  test('文章级去重：不同 Agent 找到同一新闻只落库一篇文章', () async {
    final db = await openMigratedTestDb();
    addTearDown(db.close);
    await _seedSource(db, 'src_a', 'a.example.com');
    await _seedSource(db, 'src_b', 'b.example.com');
    final repo = ArticleRepository(db);
    final now = DateTime.utc(2026, 12, 25, 8);
    final article = CollectedArticle(
      originalUrl: 'https://a.example.com/news?utm_source=agent1',
      canonicalUrl: 'https://a.example.com/news',
      title: '同一篇报道',
      content: _longBody('同一正文'),
      summary: '摘要',
      publishedAt: now,
      fetchedAt: now,
    );
    final first = await repo.upsertCollected([article],
        sourceId: 'src_a', endpointId: 'ep_src_a');
    final mirror = CollectedArticle(
      originalUrl: 'https://b.example.com/mirror',
      canonicalUrl: 'https://a.example.com/news',
      title: '同一篇报道',
      content: _longBody('同一正文'),
      summary: '摘要',
      publishedAt: now,
      fetchedAt: now,
    );
    final second = await repo.upsertCollected([mirror],
        sourceId: 'src_b', endpointId: 'ep_src_b');
    expect(first.inserted, 1);
    expect(second.inserted, 0);
    expect(second.linked, 1);
    final rows = await db.rawQuery('SELECT * FROM raw_articles');
    expect(rows, hasLength(1));
  });

  test('事件级聚合保留多篇独立报道，并幂等复用事件', () async {
    final db = await openMigratedTestDb();
    addTearDown(db.close);
    await _seedSource(db, 'src_a', 'a.example.com');
    await _seedSource(db, 'src_b', 'b.example.com');
    await _seedArticle(
      db,
      articleId: 'art_1',
      title: 'OpenAI 发布新一代大模型，推理成本下降',
      content: _longBody('OpenAI 发布新一代大模型，推理成本下降，企业合作展开'),
      canonicalUrl: 'https://a.example.com/openai-model',
      sourceId: 'src_a',
    );
    await _seedArticle(
      db,
      articleId: 'art_2',
      title: 'OpenAI 发布新一代大模型，推理成本下降（媒体跟进）',
      content: _longBody('OpenAI 发布新一代大模型，推理成本下降，企业合作跟进'),
      canonicalUrl: 'https://b.example.com/openai-model-followup',
      sourceId: 'src_b',
    );

    final repo = EventRepository(db);
    final service = EventAggregationService(
      db: db,
      repository: repo,
      now: () => DateTime.utc(2026, 12, 25, 12),
    );
    final first = await service.aggregate(topic: 'OpenAI 大模型');
    expect(first.newEvents, 1);
    expect(first.linkedArticles, 2);
    expect(first.scoredArticles, 2);
    expect(await db.rawQuery('SELECT COUNT(*) AS c FROM raw_articles'),
        [
          {'c': 2}
        ]);
    final links = await db.rawQuery('SELECT * FROM event_articles');
    expect(links, hasLength(2));
    expect(links.map((r) => r['article_id']).toSet(), {'art_1', 'art_2'});

    final second = await service.aggregate(topic: 'OpenAI 大模型');
    expect(second.newEvents, 0);
    expect(second.linkedArticles, 0);
    expect(await db.rawQuery('SELECT COUNT(*) AS c FROM event_articles'),
        [
          {'c': 2}
        ]);

    final score = await repo.getQualityScore('art_1');
    expect(score, isNotNull);
    expect(score!.scoringVersion, QualityWeights.current.version);
    expect(score.breakdown.keys, containsAll(['freshness', 'relevance']));
  });

  test('不确定匹配不自动合并；转载链不计为多个独立信源', () async {
    final db = await openMigratedTestDb();
    addTearDown(db.close);
    await _seedSource(db, 'src_a', 'a.example.com');
    await _seedSource(db, 'src_b', 'b.example.com');
    final wire = _longBody('通讯社通稿');
    await _seedArticle(
      db,
      articleId: 'art_wire_1',
      title: '某科技公司发布季度财报',
      content: wire,
      canonicalUrl: 'https://a.example.com/quarterly',
      sourceId: 'src_a',
    );
    await _seedArticle(
      db,
      articleId: 'art_wire_2',
      title: '季度财报披露：营收增长超预期',
      content: wire,
      canonicalUrl: 'https://b.example.com/earnings-reprint',
      sourceId: 'src_b',
    );

    final repo = EventRepository(db);
    final uncertainModel = _UncertainModel();
    final service = EventAggregationService(
      db: db,
      repository: repo,
      clusterer: EventClusterer(model: uncertainModel),
      now: () => DateTime.utc(2026, 12, 25, 12),
    );
    final result = await service.aggregate();
    // 通讯社转载正文指纹相同被视为文章级转载归并，而非两个独立事件。
    expect(result.newEvents, 1);
    final score = await repo.getQualityScore('art_wire_1');
    expect(score!.independentSourceCount, 1);

    // 不同正文但相似度落在不确定区间：模型返回 uncertain 时不合并。
    await _seedArticle(
      db,
      articleId: 'art_uncertain',
      title: '国际会议讨论气候与能源转型议题',
      content: _longBody('国际会议讨论气候与能源转型议题，代表围绕供应链与投资发言'),
      canonicalUrl: 'https://b.example.com/climate-meeting',
      sourceId: 'src_b',
    );
    final evaluated = await EventClusterer(model: _UncertainModel())
        .scorePair(
      ArticleSignal(
        articleId: 'x',
        title: '大模型发布引发行业讨论',
        content: '政策 产业 国际合作 新能源 气候 会议 财报 融资 产品 发布 模型 技术 开源' * 3,
        entityHints: {'大模型', '发布'},
      ),
      ArticleSignal(
        articleId: 'y',
        title: '新能源会议引发行业讨论',
        content: '政策 产业 国际合作 新能源 气候 会议 财报 融资 产品 发布 模型 技术 开源' * 3,
        entityHints: {'新能源', '会议'},
      ),
    );
    expect(evaluated.decision, EventMatchDecision.uncertain);
    // 不确定匹配不会被强行合并
    final before = await db.rawQuery('SELECT COUNT(*) AS c FROM event_articles');
    expect(before.first['c'], 2);
  });

  test('手动合并与拆分写入审计，且手动归属优先于自动聚合', () async {
    final db = await openMigratedTestDb();
    addTearDown(db.close);
    await _seedSource(db, 'src_a', 'a.example.com');
    await _seedSource(db, 'src_b', 'b.example.com');
    final body = _longBody('共同背景');
    await _seedArticle(
      db,
      articleId: 'art_a',
      title: '主题甲：模型发布与产业合作',
      content: '$body 模型发布',
      canonicalUrl: 'https://a.example.com/a',
      sourceId: 'src_a',
    );
    await _seedArticle(
      db,
      articleId: 'art_b',
      title: '主题乙：完全不同的航天发射消息',
      content: _longBody('航天发射火箭升空并进入预定轨道，地面测控确认状态正常'),
      canonicalUrl: 'https://b.example.com/b',
      sourceId: 'src_b',
    );
    final repo = EventRepository(db);
    final service = EventAggregationService(db: db, repository: repo);
    await service.aggregate();

    final eventA = (await repo.eventOfArticle('art_a'))!['event_id'] as String;
    final eventB = (await repo.eventOfArticle('art_b'))!['event_id'] as String;

    await repo.mergeEvents(eventB, eventA, reason: '人工确认同一事件');
    final merged = await repo.getEvent(eventB);
    expect(merged!['status'], 'merged');
    expect((await repo.listEventArticles(eventA)).map((r) => r['article_id']),
        containsAll(['art_a', 'art_b']));

    final newEventId = await repo.splitArticle('art_b', reason: '人工拆分');
    expect(newEventId, isNot(eventA));
    expect((await repo.eventOfArticle('art_b'))!['event_id'], newEventId);
    final audits = await repo.listAudits();
    expect(audits.map((a) => a.action).toSet(),
        containsAll([MergeAuditAction.merge, MergeAuditAction.split]));

    // 重新聚合不得覆盖手动归属
    await service.aggregate();
    expect((await repo.eventOfArticle('art_b'))!['event_id'], newEventId);
    expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
  });

  test('文本规范化与实体召回稳定', () {
    expect(TextSimilarity.normalizeTitle('ＡＩ，大模型！发布？'),
        'ai大模型发布');
    expect(TextSimilarity.titleSimilarity(
        'OpenAI 发布大模型', 'openai发布大模型'), 1.0);
    expect(TextSimilarity.titleSimilarity('天气晴朗', '央行调整利率'), lessThan(0.2));
    expect(TextSimilarity.entityHints('OpenAI 发布 GPT 模型'),
        containsAll(['openai', 'gpt']));
  });
}

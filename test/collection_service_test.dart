import 'package:daily_news/models/source_endpoint.dart';
import 'package:daily_news/services/collectors/collection_service.dart';
import 'package:daily_news/services/repositories/article_repository.dart';
import 'package:daily_news/services/repositories/source_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'collector_test.dart' as fixtures;
import 'helpers/migration_test_db.dart';

Future<SourceEndpoint> seedEndpoint(
  Database db,
  String url,
  String type,
) async {
  await db.insert('source_registry', {
    'source_id': 's1',
    'name': '测试来源',
    'base_domain': 'blog.example.com',
    'source_type': type,
    'created_at': '2026-12-23T00:00:00Z',
    'updated_at': '2026-12-23T00:00:00Z',
  });
  final endpoint = SourceEndpoint(
    endpointId: 'e1',
    sourceId: 's1',
    endpointUrl: url,
    endpointType: type,
  );
  await db.insert('source_endpoints', endpoint.toMap());
  return endpoint;
}

void main() {
  setUpAll(initTestFfi);

  test('Sitemap 发现页面后由独立的网页提取器采集正文并落库', () async {
    final db = await openMigratedTestDb();
    final sources = SourceRepository(db);
    final articles = ArticleRepository(db);
    final fetcher = fixtures.FixtureFetcher({
      'https://blog.example.com/sitemap.xml': fixtures.sitemapSample,
      'https://blog.example.com/p/1': fixtures.articleHtml,
      'https://blog.example.com/p/2': fixtures.articleHtml.replaceAll(
        '网页正文标题',
        '第二篇网页标题',
      ),
    });
    final service = CollectionService(
      sources: sources,
      articles: articles,
      fetcher: fetcher,
    );
    final endpoint = await seedEndpoint(
      db,
      'https://blog.example.com/sitemap.xml',
      'sitemap',
    );

    final result = await service.collectEndpoint(endpoint, sourceId: 's1');
    expect(result.status, CollectionJobStatus.completed);
    expect(result.discovered, 2);
    expect(result.inserted, 2);
    expect(result.failedArticles, 0);
    expect(fetcher.requests, 3); // sitemap + 2 个页面

    final stored = await articles.query(sourceId: 's1');
    expect(stored, hasLength(2));
    expect(
      stored.map((e) => e.article.title),
      containsAll(['网页正文标题', '第二篇网页标题']),
    );
    expect(stored.every((e) => e.sources.single.endpointId == 'e1'), isTrue);

    final health = (await sources.getById('s1'))!.endpoints.single;
    expect(health.lastCheckedAt, isNotNull);
    expect(health.lastSuccessAt, isNotNull);
    expect(health.lastError, isNull);
    await db.close();
  });

  test('采集上限在业务服务层生效，不超额请求', () async {
    final db = await openMigratedTestDb();
    final sources = SourceRepository(db);
    final articles = ArticleRepository(db);
    final fetcher = fixtures.FixtureFetcher({
      'https://news.example.com/feed.xml': fixtures.rssSample,
      'https://news.example.com/a/2': fixtures.articleHtml,
    });
    final service = CollectionService(
      sources: sources,
      articles: articles,
      fetcher: fetcher,
      maxItemsPerEndpoint: 1,
    );
    final endpoint = await seedEndpoint(
      db,
      'https://news.example.com/feed.xml',
      'rss',
    );
    final result = await service.collectEndpoint(endpoint, sourceId: 's1');
    expect(result.status, CollectionJobStatus.completed);
    expect(result.inserted, 1);
    expect(fetcher.requests, 1); // 仅读取 feed，未补抓第二篇原文
    await db.close();
  });

  test('网络失败不造成数据库部分写入，入口记录明确错误', () async {
    final db = await openMigratedTestDb();
    final sources = SourceRepository(db);
    final articles = ArticleRepository(db);
    final fetcher = fixtures.FixtureFetcher({});
    final service = CollectionService(
      sources: sources,
      articles: articles,
      fetcher: fetcher,
    );
    final endpoint = await seedEndpoint(
      db,
      'https://news.example.com/feed.xml',
      'rss',
    );
    final result = await service.collectEndpoint(endpoint, sourceId: 's1');
    expect(result.status, CollectionJobStatus.failed);
    expect(result.error, contains('样本中不存在该地址'));
    expect(result.inserted, 0);
    expect(await articles.query(), isEmpty);
    expect(await db.query('article_sources'), isEmpty);

    final health = (await sources.getById('s1'))!.endpoints.single;
    expect(health.lastCheckedAt, isNotNull);
    expect(health.lastSuccessAt, isNull);
    expect(health.lastError, contains('样本中不存在该地址'));
    await db.close();
  });

  test('部分文章提取失败时返回 partial_success 并记录错误原因', () async {
    final db = await openMigratedTestDb();
    final sources = SourceRepository(db);
    final articles = ArticleRepository(db);
    final fetcher = fixtures.FixtureFetcher({
      'https://news.example.com/feed.xml': fixtures.rssSample,
      // 第二篇原文缺失 → 仅有短摘要，状态 partial
    });
    final service = CollectionService(
      sources: sources,
      articles: articles,
      fetcher: fetcher,
    );
    final endpoint = await seedEndpoint(
      db,
      'https://news.example.com/feed.xml',
      'rss',
    );
    final result = await service.collectEndpoint(endpoint, sourceId: 's1');
    expect(result.status, CollectionJobStatus.partialSuccess);
    expect(result.inserted, 2);
    expect(result.error, contains('原文抓取失败'));
    final stored = await articles.query();
    expect(
      stored.map((e) => e.article.extractionStatus.name),
      containsAll(['success', 'partial']),
    );
    await db.close();
  });
}

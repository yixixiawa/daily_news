import 'package:daily_news/models/raw_article.dart';
import 'package:daily_news/services/collectors/collector_interface.dart';
import 'package:daily_news/services/repositories/article_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'helpers/migration_test_db.dart';

CollectedArticle collected({
  required String url,
  required String title,
  required String content,
  ExtractionStatus status = ExtractionStatus.success,
  String? error,
  DateTime? publishedAt,
}) => CollectedArticle(
  originalUrl: url,
  canonicalUrl: url,
  title: title,
  content: content,
  summary: '摘要：$title',
  fetchedAt: DateTime.utc(2026, 12, 23, 10),
  publishedAt: publishedAt,
  extractionStatus: status,
  extractionError: error,
);

void main() {
  setUpAll(initTestFfi);

  test('同一文章重复采集不重复入库，多来源关系全部保留', () async {
    final db = await openMigratedTestDb();
    await db.insert('source_registry', {
      'source_id': 's1',
      'name': '来源一',
      'base_domain': 'a.example',
      'source_type': 'rss',
      'created_at': '2026-12-23T00:00:00Z',
      'updated_at': '2026-12-23T00:00:00Z',
    });
    await db.insert('source_registry', {
      'source_id': 's2',
      'name': '来源二',
      'base_domain': 'b.example',
      'source_type': 'rss',
      'created_at': '2026-12-23T00:00:00Z',
      'updated_at': '2026-12-23T00:00:00Z',
    });
    for (final pair in [
      ['e1', 's1'],
      ['e2', 's2'],
    ]) {
      await db.insert('source_endpoints', {
        'endpoint_id': pair[0],
        'source_id': pair[1],
        'endpoint_url': 'https://${pair[1]}.example/feed',
        'endpoint_type': 'rss',
        'parser_type': 'feed',
        'enabled': 1,
      });
    }
    final repo = ArticleRepository(db);
    final article = collected(
      url: 'https://a.example/story',
      title: '共同报道',
      content: '这是一段足够长的相同正文内容，两个不同信息源采集到同一篇文章。',
      publishedAt: DateTime.utc(2026, 12, 22, 8),
    );
    final first = await repo.upsertCollected(
      [article],
      sourceId: 's1',
      endpointId: 'e1',
    );
    expect(first.inserted, 1);
    expect(first.linked, 1);

    final second = await repo.upsertCollected(
      [
        collected(
          url: 'https://b.example/story-copy',
          title: '共同报道',
          content: '这是一段足够长的相同正文内容，两个不同信息源采集到同一篇文章。',
          publishedAt: DateTime.utc(2026, 12, 22, 8),
        ),
      ],
      sourceId: 's2',
      endpointId: 'e2',
    );
    expect(second.inserted, 0);
    expect(second.linked, 1);
    expect(await repo.count(), 1);
    expect(await repo.count(sourceId: 's1'), 1);
    expect(await repo.count(sourceId: 's2'), 1);

    final found = await repo.getById(
      (await repo.query()).single.article.articleId,
    );
    expect(found, isNotNull);
    expect(found!.sources.map((s) => s.sourceId), containsAll(['s1', 's2']));
    expect(found.article.publishedAt, DateTime.utc(2026, 12, 22, 8));
    expect(found.article.fetchedAt, DateTime.utc(2026, 12, 23, 10));

    final bySource = await repo.query(sourceId: 's2', keyword: '共同报道');
    expect(bySource, hasLength(1));
    expect(bySource.single.sources, hasLength(2));
    await db.close();
  });

  test('失败提取有明确状态与错误，后续成功抓取会补全正文', () async {
    final db = await openMigratedTestDb();
    await db.insert('source_registry', {
      'source_id': 's1',
      'name': '来源',
      'base_domain': 'a.example',
      'source_type': 'webpage',
      'created_at': '2026-12-23T00:00:00Z',
      'updated_at': '2026-12-23T00:00:00Z',
    });
    await db.insert('source_endpoints', {
      'endpoint_id': 'e1',
      'source_id': 's1',
      'endpoint_url': 'https://a.example/p',
      'endpoint_type': 'webpage',
      'parser_type': 'html',
      'enabled': 1,
    });
    final repo = ArticleRepository(db);
    final failed = collected(
      url: 'https://a.example/p',
      title: '暂时无法解析',
      content: '',
      status: ExtractionStatus.failed,
      error: '正文内容过短或页面结构无法识别',
    );
    await repo.upsertCollected([failed], sourceId: 's1', endpointId: 'e1');
    var stored = (await repo.query()).single.article;
    expect(stored.extractionStatus, ExtractionStatus.failed);
    expect(stored.extractionError, contains('页面结构无法识别'));
    expect(stored.content, isEmpty);

    await repo.upsertCollected(
      [
        collected(
          url: 'https://a.example/p',
          title: '暂时无法解析',
          content: '后来成功提取到的真实正文内容，长度足以通过正文有效性校验。',
        ),
      ],
      sourceId: 's1',
      endpointId: 'e1',
    );
    stored = (await repo.query()).single.article;
    expect(await repo.count(), 1);
    expect(stored.extractionStatus, ExtractionStatus.success);
    expect(stored.extractionError, isNull);
    expect(stored.content, contains('后来成功提取'));
    await db.close();
  });

  test('事务异常整批回滚，不留下部分文章或来源关联', () async {
    final db = await openMigratedTestDb();
    final repo = ArticleRepository(db);
    await expectLater(
      repo.upsertCollected(
        [
          collected(
            url: 'https://a.example/1',
            title: '不应保存一',
            content: '第一段足够长的正文内容，验证事务在失败时全部回滚。',
          ),
          collected(
            url: 'https://a.example/2',
            title: '不应保存二',
            content: '第二段足够长的正文内容，验证事务在失败时全部回滚。',
          ),
        ],
        sourceId: 'not_exist',
        endpointId: 'not_exist',
      ),
      throwsA(isA<DatabaseException>()),
    );
    expect(await repo.count(), 0);
    expect(await db.query('article_sources'), isEmpty);
    await db.close();
  });

  test('原始文章持久化与日报独立，关闭重开后可单独查询', () async {
    final path = await freshTempDbPath('article_persistence_test.db');
    var db = await openMigratedTestDb(path: path);
    await db.insert('source_registry', {
      'source_id': 's1',
      'name': '来源',
      'base_domain': 'a.example',
      'source_type': 'rss',
      'created_at': '2026-12-23T00:00:00Z',
      'updated_at': '2026-12-23T00:00:00Z',
    });
    await db.insert('source_endpoints', {
      'endpoint_id': 'e1',
      'source_id': 's1',
      'endpoint_url': 'https://a.example/rss',
      'endpoint_type': 'rss',
      'parser_type': 'feed',
      'enabled': 1,
    });
    await ArticleRepository(db).upsertCollected(
      [
        collected(
          url: 'https://a.example/a',
          title: '持久化文章',
          content: '这是一段用于验证重启应用后仍可独立查询的原始文章内容。',
        ),
      ],
      sourceId: 's1',
      endpointId: 'e1',
    );
    await db.close();

    db = await openMigratedTestDb(path: path);
    final rows = await ArticleRepository(db).query(sourceId: 's1');
    expect(rows.single.article.title, '持久化文章');
    expect(await db.query('daily_reports'), isEmpty);
    await db.close();
    await databaseFactory.deleteDatabase(path);
  });
}

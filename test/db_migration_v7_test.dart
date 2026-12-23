import 'package:daily_news/services/db_migrations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'helpers/migration_test_db.dart';

void main() {
  setUpAll(initTestFfi);

  test('v6 老用户升级 v7 保留 P0 信息与原有日报', () async {
    final path = await freshTempDbPath('migration_v7_test.db');
    final old = await openMigratedTestDb(version: 6, path: path);
    await old.insert('source_registry', {
      'source_id': 'src_v6',
      'name': '老来源',
      'base_domain': 'old.example',
      'source_type': 'rss',
      'created_at': '2026-12-20T00:00:00Z',
      'updated_at': '2026-12-20T00:00:00Z',
    });
    await old.insert('source_endpoints', {
      'endpoint_id': 'ep_v6',
      'source_id': 'src_v6',
      'endpoint_url': 'https://old.example/feed.xml',
      'endpoint_type': 'rss',
      'parser_type': 'feed',
      'enabled': 1,
    });
    await old.insert('daily_reports', {
      'id': 1,
      'report_date': '2026-12-20',
      'title': '旧日报',
      'content': '旧内容',
    });
    await old.close();

    final upgraded = await openMigratedTestDb(path: path);
    expect(await upgraded.getVersion(), kDbVersion);
    expect((await upgraded.query('daily_reports')).single['title'], '旧日报');
    expect((await upgraded.query('source_registry')).single['name'], '老来源');
    for (final table in ['raw_articles', 'article_sources']) {
      expect(
        await upgraded.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table' AND name=?",
          [table],
        ),
        hasLength(1),
        reason: table,
      );
    }
    await upgraded.close();
    await databaseFactory.deleteDatabase(path);
  });

  test('全新安装与 v6 升级后的 v7 表结构一致，外键级联正确', () async {
    final fresh = await openMigratedTestDb();
    final columns = await fresh.rawQuery('PRAGMA table_info(raw_articles)');
    expect(
      columns.map((row) => row['name']),
      containsAll([
        'article_id',
        'canonical_url',
        'title',
        'content',
        'summary',
        'author',
        'published_at',
        'fetched_at',
        'content_hash',
        'language',
        'content_type',
        'extraction_status',
        'extraction_error',
      ]),
    );
    final unique = columns.where((row) => row['name'] == 'content_hash').single;
    expect(unique['notnull'], 1);

    final fk = await fresh.rawQuery('PRAGMA foreign_key_list(article_sources)');
    expect(
      fk.where((row) => row['table'] == 'source_registry').single['on_delete'],
      'CASCADE',
    );
    expect(
      fk.where((row) => row['table'] == 'source_endpoints').single['on_delete'],
      'CASCADE',
    );

    // 删除信息源只清理关联，不删除共享原始文章
    await fresh.insert('source_registry', {
      'source_id': 's1',
      'name': 'S1',
      'base_domain': 's1.example',
      'source_type': 'rss',
      'created_at': '2026-12-20T00:00:00Z',
      'updated_at': '2026-12-20T00:00:00Z',
    });
    await fresh.insert('source_endpoints', {
      'endpoint_id': 'e1',
      'source_id': 's1',
      'endpoint_url': 'https://s1.example/rss',
      'endpoint_type': 'rss',
      'parser_type': 'feed',
      'enabled': 1,
    });
    await fresh.insert('raw_articles', {
      'article_id': 'a1',
      'canonical_url': 'https://s1.example/a',
      'title': '真实文章',
      'content': '真实正文',
      'summary': '摘要',
      'content_hash': 'hash-a1',
      'fetched_at': '2026-12-23T00:00:00Z',
      'extraction_status': 'success',
    });
    await fresh.insert('article_sources', {
      'article_id': 'a1',
      'source_id': 's1',
      'endpoint_id': 'e1',
      'original_url': 'https://s1.example/a',
      'first_seen_at': '2026-12-23T00:00:00Z',
      'last_seen_at': '2026-12-23T00:00:00Z',
    });
    await fresh.delete(
      'source_registry',
      where: 'source_id = ?',
      whereArgs: ['s1'],
    );
    expect(await fresh.query('article_sources'), isEmpty);
    expect(await fresh.query('raw_articles'), hasLength(1));
    await fresh.close();
  });
}

import 'package:sqflite/sqflite.dart';

import '../../core/log.dart';
import '../../models/raw_article.dart';
import '../collectors/collector_interface.dart';

/// 一次文章入库的结果统计
class ArticleUpsertResult {
  const ArticleUpsertResult({
    this.inserted = 0,
    this.updated = 0,
    this.linked = 0,
  });

  /// 新增的原始文章数
  final int inserted;

  /// 已有文章被补全正文/状态更新的次数（不产生新文章）
  final int updated;

  /// 新增或刷新的「文章—来源」关联数
  final int linked;
}

/// 原始文章 Repository。
/// 只负责原始文章与来源关联的持久化，不生成任何文章内容。
/// 全部写入在单个事务中完成：网络失败或约束异常不会留下部分文章。
class ArticleRepository {
  ArticleRepository(this._db);

  final Database _db;

  Future<ArticleUpsertResult> upsertCollected(
    List<CollectedArticle> articles, {
    required String sourceId,
    required String endpointId,
  }) async {
    if (articles.isEmpty) return const ArticleUpsertResult();
    return AppLog.trace(
      Layers.article,
      'ArticleRepository.upsertCollected',
      () => _db.transaction((txn) async {
        var inserted = 0;
        var updated = 0;
        var linked = 0;
        final now = DateTime.now().toUtc().toIso8601String();

        for (final collected in articles) {
          final raw = collected.toRawArticle();
          var existing = await txn.query(
            'raw_articles',
            where: 'content_hash = ?',
            whereArgs: [raw.contentHash],
            limit: 1,
          );
          // 采集失败时内容为空、指纹回退到 URL；后续成功抓到正文后指纹会变化。
          // 按同一 canonical_url 找回失败记录并原地补全，避免产生重复文章。
          if (existing.isEmpty &&
              raw.extractionStatus != ExtractionStatus.failed) {
            final byUrl = await txn.query(
              'raw_articles',
              where: 'canonical_url = ?',
              whereArgs: [raw.canonicalUrl],
              limit: 1,
            );
            if (byUrl.isNotEmpty) {
              final candidate = byUrl.first;
              final oldStatus = ExtractionStatus.from(
                candidate['extraction_status'] as String?,
              );
              final oldContent = (candidate['content'] as String?) ?? '';
              if (oldStatus == ExtractionStatus.failed ||
                  raw.content.length > oldContent.length) {
                existing = byUrl;
              }
            }
          }
          String articleId;
          if (existing.isEmpty) {
            articleId = raw.articleId;
            await txn.insert('raw_articles', {
              ...raw.toMap(),
              'article_id': articleId,
            });
            inserted++;
          } else {
            final row = existing.first;
            articleId = row['article_id'] as String;
            final oldStatus = ExtractionStatus.from(
              row['extraction_status'] as String?,
            );
            final oldContent = (row['content'] as String?) ?? '';
            final shouldUpgrade =
                raw.extractionStatus != ExtractionStatus.failed &&
                (oldStatus == ExtractionStatus.failed ||
                    raw.content.length > oldContent.length);
            if (shouldUpgrade) {
              await txn.update(
                'raw_articles',
                {
                  'content': raw.content,
                  'content_hash': raw.contentHash,
                  'summary': raw.summary,
                  'author': raw.author ?? row['author'] as String?,
                  'published_at':
                      raw.publishedAt?.toIso8601String() ??
                      row['published_at'] as String?,
                  'extraction_status': raw.extractionStatus.value,
                  'extraction_error': raw.extractionError,
                },
                where: 'article_id = ?',
                whereArgs: [articleId],
              );
              updated++;
            }
          }

          final link = await txn.query(
            'article_sources',
            where: 'article_id = ? AND source_id = ? AND endpoint_id = ?',
            whereArgs: [articleId, sourceId, endpointId],
            limit: 1,
          );
          if (link.isEmpty) {
            await txn.insert('article_sources', {
              'article_id': articleId,
              'source_id': sourceId,
              'endpoint_id': endpointId,
              'original_url': collected.originalUrl,
              'first_seen_at': now,
              'last_seen_at': now,
            });
          } else {
            await txn.update(
              'article_sources',
              {'original_url': collected.originalUrl, 'last_seen_at': now},
              where: 'article_id = ? AND source_id = ? AND endpoint_id = ?',
              whereArgs: [articleId, sourceId, endpointId],
            );
          }
          linked++;
        }
        return ArticleUpsertResult(
          inserted: inserted,
          updated: updated,
          linked: linked,
        );
      }),
      detail: '$sourceId / $endpointId · ${articles.length} 篇',
    );
  }

  /// 独立于日报查询原始文章，支持来源、入口、关键词、状态与时间范围筛选。
  Future<List<RawArticleWithSources>> query({
    String? sourceId,
    String? endpointId,
    String? keyword,
    ExtractionStatus? status,
    DateTime? since,
    DateTime? until,
    int limit = 50,
    int offset = 0,
  }) async {
    final joinSource = sourceId != null || endpointId != null;
    final conditions = <String>[];
    final args = <Object?>[];
    if (sourceId != null) {
      conditions.add('asrc.source_id = ?');
      args.add(sourceId);
    }
    if (endpointId != null) {
      conditions.add('asrc.endpoint_id = ?');
      args.add(endpointId);
    }
    final kw = keyword?.trim();
    if (kw != null && kw.isNotEmpty) {
      conditions.add(
        '(a.title LIKE ? OR a.summary LIKE ? OR a.content LIKE ?)',
      );
      args.addAll(['%$kw%', '%$kw%', '%$kw%']);
    }
    if (status != null) {
      conditions.add('a.extraction_status = ?');
      args.add(status.value);
    }
    if (since != null) {
      conditions.add('a.fetched_at >= ?');
      args.add(since.toUtc().toIso8601String());
    }
    if (until != null) {
      conditions.add('a.fetched_at <= ?');
      args.add(until.toUtc().toIso8601String());
    }
    final where = conditions.isEmpty ? '' : 'WHERE ${conditions.join(' AND ')}';
    final sql = joinSource
        ? '''
          SELECT DISTINCT a.* FROM raw_articles a
          JOIN article_sources asrc ON asrc.article_id = a.article_id
          $where
          ORDER BY a.fetched_at DESC, a.published_at DESC
          LIMIT ? OFFSET ?'''
        : '''
          SELECT a.* FROM raw_articles a
          $where
          ORDER BY a.fetched_at DESC, a.published_at DESC
          LIMIT ? OFFSET ?''';
    final rows = await _db.rawQuery(sql, [...args, limit, offset]);
    if (rows.isEmpty) return const [];
    final articles = rows.map(RawArticle.fromMap).toList();
    final sourceMap = await _sourcesOf(
      articles.map((a) => a.articleId).toList(),
    );
    return [
      for (final article in articles)
        RawArticleWithSources(
          article,
          sourceMap[article.articleId] ?? const [],
        ),
    ];
  }

  Future<RawArticleWithSources?> getById(String articleId) async {
    final rows = await _db.query(
      'raw_articles',
      where: 'article_id = ?',
      whereArgs: [articleId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final article = RawArticle.fromMap(rows.first);
    final sources = await _sourcesOf([articleId]);
    return RawArticleWithSources(article, sources[articleId] ?? const []);
  }

  Future<int> count({String? sourceId}) async {
    if (sourceId == null) {
      return Sqflite.firstIntValue(
            await _db.rawQuery('SELECT COUNT(*) AS c FROM raw_articles'),
          ) ??
          0;
    }
    return Sqflite.firstIntValue(
          await _db.rawQuery(
            'SELECT COUNT(*) AS c FROM article_sources WHERE source_id = ?',
            [sourceId],
          ),
        ) ??
        0;
  }

  Future<int> delete(String articleId) async {
    return _db.delete(
      'raw_articles',
      where: 'article_id = ?',
      whereArgs: [articleId],
    );
  }

  Future<Map<String, List<ArticleSource>>> _sourcesOf(List<String> ids) async {
    final map = <String, List<ArticleSource>>{};
    const chunkSize = 400;
    for (var i = 0; i < ids.length; i += chunkSize) {
      final chunk = ids.sublist(
        i,
        i + chunkSize > ids.length ? ids.length : i + chunkSize,
      );
      final placeholders = List.filled(chunk.length, '?').join(',');
      final rows = await _db.rawQuery(
        'SELECT * FROM article_sources WHERE article_id IN ($placeholders) '
        'ORDER BY first_seen_at ASC',
        chunk,
      );
      for (final row in rows) {
        final source = ArticleSource.fromMap(row);
        (map[source.articleId] ??= []).add(source);
      }
    }
    return map;
  }
}

import 'package:sqflite/sqflite.dart';

import '../../core/ids.dart';
import '../../models/events/news_event.dart';
import '../events/event_clusterer.dart';
import '../events/text_similarity.dart';

/// 事件聚合与质量评分 Repository（§6.3–§6.6）。
///
/// 所有事件写入均在事务中完成，且只操作 news_events / event_articles /
/// article_quality_scores / event_merge_audits，绝不改写 raw_articles。
/// event_articles 主键 + ConflictAlgorithm.ignore 保证并发写入不重复。
class EventRepository {
  EventRepository(this._db);

  final Database _db;

  Future<String> createEvent(NewsEvent event) async {
    await _db.insert('news_events', event.toMap(),
        conflictAlgorithm: ConflictAlgorithm.ignore);
    return event.eventId;
  }

  Future<void> updateEvent(
    String eventId, {
    String? title,
    String? summary,
    NewsEventStatus? status,
    String? mergeVersion,
    DateTime? eventTime,
    DateTime? now,
  }) async {
    final map = <String, Object?>{
      'updated_at': (now ?? DateTime.now().toUtc()).toIso8601String(),
    };
    if (title != null) map['title'] = title;
    if (summary != null) map['summary'] = summary;
    if (status != null) map['status'] = status.value;
    if (mergeVersion != null) map['merge_version'] = mergeVersion;
    if (eventTime != null) map['event_time'] = eventTime.toIso8601String();
    await _db.update('news_events', map, where: 'event_id = ?', whereArgs: [eventId]);
  }

  Future<List<Map<String, Object?>>> listEvents({
    int limit = 30,
    int offset = 0,
    NewsEventStatus? status,
  }) =>
      _db.query(
        'news_events',
        where: status == null ? null : 'status = ?',
        whereArgs: status == null ? null : [status.value],
        orderBy: 'last_seen_at DESC',
        limit: limit,
        offset: offset,
      );

  Future<Map<String, Object?>?> getEvent(String eventId) async {
    final rows = await _db.query('news_events',
        where: 'event_id = ?', whereArgs: [eventId], limit: 1);
    return rows.isEmpty ? null : rows.first;
  }

  /// 查询文章当前所属事件（用于手动归属优先与拆分）。
  Future<Map<String, Object?>?> eventOfArticle(String articleId) async {
    final rows = await _db.rawQuery(
      '''
      SELECT ea.*, e.title AS event_title, e.status AS event_status
      FROM event_articles ea
      JOIN news_events e ON e.event_id = ea.event_id
      WHERE ea.article_id = ? AND e.status = 'active'
      LIMIT 1''',
      [articleId],
    );
    return rows.isEmpty ? null : rows.first;
  }

  /// 幂等写入事件—文章关联；返回 true 表示新增关联。
  Future<bool> linkArticle(EventArticle link) async {
    final inserted = await _db.insert(
      'event_articles',
      link.toMap(),
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
    return inserted > 0;
  }

  Future<int> unlinkArticle(String eventId, String articleId) => _db.delete(
        'event_articles',
        where: 'event_id = ? AND article_id = ?',
        whereArgs: [eventId, articleId],
      );

  Future<List<Map<String, Object?>>> listEventArticles(String eventId) =>
      _db.rawQuery(
        '''
        SELECT ea.*, a.title, a.canonical_url, a.published_at,
               a.extraction_status, q.quality_score, q.scoring_version
        FROM event_articles ea
        JOIN raw_articles a ON a.article_id = ea.article_id
        LEFT JOIN article_quality_scores q ON q.article_id = ea.article_id
        WHERE ea.event_id = ?
        ORDER BY q.quality_score DESC, ea.created_at ASC''',
        [eventId],
      );

  Future<void> saveQualityScore(ArticleQualityScore score) => _db.insert(
        'article_quality_scores',
        score.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

  Future<ArticleQualityScore?> getQualityScore(String articleId) async {
    final rows = await _db.query('article_quality_scores',
        where: 'article_id = ?', whereArgs: [articleId], limit: 1);
    return rows.isEmpty ? null : ArticleQualityScore.fromMap(rows.first);
  }

  Future<List<ArticleQualityScore>> listQualityScores({
    int limit = 30,
    int offset = 0,
  }) async {
    final rows = await _db.query('article_quality_scores',
        orderBy: 'quality_score DESC', limit: limit, offset: offset);
    return rows.map(ArticleQualityScore.fromMap).toList();
  }

  Future<void> addAudit(EventMergeAudit audit) async {
    await _db.insert('event_merge_audits', audit.toMap(),
        conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  Future<List<EventMergeAudit>> listAudits({int limit = 50}) async {
    final rows = await _db.query('event_merge_audits',
        orderBy: 'created_at DESC', limit: limit);
    return rows
        .map((m) => EventMergeAudit(
              auditId: m['audit_id'] as String,
              sourceEventId: m['source_event_id'] as String,
              targetEventId: m['target_event_id'] as String,
              action: MergeAuditAction.from(m['action'] as String?),
              reason: m['reason'] as String?,
              actor: MergeAuditActor.from(m['actor'] as String?),
              createdAt: DateTime.parse(m['created_at'] as String).toUtc(),
            ))
        .toList();
  }

  /// 合并两个事件：迁移成员、标记 source 为 merged、记录审计。
  /// 重复关联使用 INSERT OR IGNORE，并发执行也不会产生重复行。
  Future<void> mergeEvents(
    String sourceEventId,
    String targetEventId, {
    String? reason,
    MergeAuditActor actor = MergeAuditActor.user,
    DateTime? now,
  }) async {
    if (sourceEventId == targetEventId) return;
    final ts = (now ?? DateTime.now().toUtc()).toIso8601String();
    await _db.transaction((txn) async {
      final source = await txn.query('news_events',
          where: 'event_id = ?', whereArgs: [sourceEventId], limit: 1);
      final target = await txn.query('news_events',
          where: 'event_id = ?', whereArgs: [targetEventId], limit: 1);
      if (source.isEmpty || target.isEmpty) {
        throw StateError('事件不存在，无法合并');
      }
      if ((source.first['status'] as String) != 'active' ||
          (target.first['status'] as String) != 'active') {
        throw StateError('只能合并 active 事件');
      }
      final members = await txn.query('event_articles',
          where: 'event_id = ?', whereArgs: [sourceEventId]);
      for (final member in members) {
        await txn.insert(
          'event_articles',
          {
            'event_id': targetEventId,
            'article_id': member['article_id'],
            'relation_type': member['relation_type'] ?? 'coverage',
            'match_confidence': member['match_confidence'],
            'match_source': actor.value,
            'created_at': ts,
          },
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }
      await txn.update(
        'news_events',
        {'status': 'merged', 'updated_at': ts},
        where: 'event_id = ?',
        whereArgs: [sourceEventId],
      );
      await txn.update(
        'news_events',
        {'last_seen_at': ts, 'updated_at': ts},
        where: 'event_id = ?',
        whereArgs: [targetEventId],
      );
      await txn.insert(
        'event_merge_audits',
        EventMergeAudit(
          auditId: newLocalId('audit'),
          sourceEventId: sourceEventId,
          targetEventId: targetEventId,
          action: MergeAuditAction.merge,
          reason: reason,
          actor: actor,
          createdAt: DateTime.parse(ts),
        ).toMap(),
      );
    });
  }

  /// 拆分一篇文章到新事件（或指定已有事件），保留审计。
  Future<String> splitArticle(
    String articleId, {
    String? targetEventId,
    String? newEventTitle,
    String? reason,
    MergeAuditActor actor = MergeAuditActor.user,
    DateTime? now,
  }) async {
    final ts = (now ?? DateTime.now().toUtc()).toIso8601String();
    return _db.transaction((txn) async {
      final links = await txn.rawQuery('''
        SELECT ea.event_id FROM event_articles ea
        JOIN news_events e ON e.event_id = ea.event_id
        WHERE ea.article_id = ? AND e.status = 'active' ''', [articleId]);
      if (links.isEmpty) throw StateError('文章尚未关联任何事件');
      final sourceEventId = links.first['event_id'] as String;
      String destination = targetEventId ?? '';
      if (destination.isEmpty) {
        final articleRows = await txn.query('raw_articles',
            where: 'article_id = ?', whereArgs: [articleId], limit: 1);
        final title = newEventTitle ??
            (articleRows.isEmpty ? '拆分事件' : articleRows.first['title'] as String);
        destination = 'evt_${newLocalId('split')}';
        await txn.insert('news_events', {
          'event_id': destination,
          'title': title,
          'status': 'active',
          'merge_version': 'v1',
          'first_seen_at': ts,
          'last_seen_at': ts,
          'created_at': ts,
          'updated_at': ts,
        });
      } else {
        final exists = await txn.query('news_events',
            where: 'event_id = ?', whereArgs: [destination], limit: 1);
        if (exists.isEmpty) throw StateError('目标事件不存在');
      }
      // 清除文章在所有 active 事件中的旧关联，避免合并后再拆分残留旧归属。
      for (final link in links) {
        await txn.delete('event_articles',
            where: 'event_id = ? AND article_id = ?',
            whereArgs: [link['event_id'], articleId]);
      }
      await txn.insert(
        'event_articles',
        {
          'event_id': destination,
          'article_id': articleId,
          'relation_type': 'coverage',
          'match_source': actor.value,
          'created_at': ts,
        },
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
      await txn.insert(
        'event_merge_audits',
        EventMergeAudit(
          auditId: newLocalId('audit'),
          sourceEventId: sourceEventId,
          targetEventId: destination,
          action: MergeAuditAction.split,
          reason: reason,
          actor: actor,
          createdAt: DateTime.parse(ts),
        ).toMap(),
      );
      return destination;
    });
  }

  /// 读取全部可聚合文章及其来源、分类与手动事件归属。
  Future<List<ArticleSignal>> loadArticleSignals({int limit = 200}) async {
    final rows = await _db.query('raw_articles',
        columns: [
          'article_id',
          'title',
          'content',
          'published_at',
          'canonical_url',
          'content_hash',
        ],
        orderBy: 'published_at DESC',
        limit: limit);
    if (rows.isEmpty) return const [];

    final ids = rows.map((r) => r['article_id'] as String).toList();
    final domains = <String, Set<String>>{};
    final manual = <String, String>{};
    final categoryConfidence = <String, double>{};

    // 分块查询避免 SQLite 变量上限。
    for (var i = 0; i < ids.length; i += 200) {
      final chunk = ids.sublist(i, mathMin(i + 200, ids.length));
      final placeholders = List.filled(chunk.length, '?').join(',');
      final sourceRows = await _db.rawQuery(
        '''
        SELECT asrc.article_id, sr.base_domain
        FROM article_sources asrc
        JOIN source_registry sr ON sr.source_id = asrc.source_id
        WHERE asrc.article_id IN ($placeholders)''',
        chunk,
      );
      for (final row in sourceRows) {
        domains
            .putIfAbsent(row['article_id'] as String, () => <String>{})
            .add((row['base_domain'] as String?) ?? '');
      }
      final manualRows = await _db.rawQuery(
        '''
        SELECT article_id, event_id FROM event_articles
        WHERE match_source = 'user' AND article_id IN ($placeholders)''',
        chunk,
      );
      for (final row in manualRows) {
        manual[row['article_id'] as String] = row['event_id'] as String;
      }
      final catRows = await _db.rawQuery(
        '''
        SELECT article_id, MAX(confidence) AS confidence FROM article_categories
        WHERE article_id IN ($placeholders) GROUP BY article_id''',
        chunk,
      );
      for (final row in catRows) {
        categoryConfidence[row['article_id'] as String] =
            (row['confidence'] as num?)?.toDouble() ?? 0;
      }
    }

    return [
      for (final row in rows)
        ArticleSignal(
          articleId: row['article_id'] as String,
          title: row['title'] as String,
          content: (row['content'] as String?) ?? '',
          publishedAt: row['published_at'] == null
              ? null
              : DateTime.parse(row['published_at'] as String).toUtc(),
          canonicalUrl: (row['canonical_url'] as String?) ?? '',
          contentHash: (row['content_hash'] as String?) ?? '',
          sourceDomains: domains[row['article_id'] as String]?.toList() ?? const [],
          entityHints: TextSimilarity.entityHints(row['title'] as String),
          syndicationFingerprint: TextSimilarity.syndicationFingerprint(
              (row['content'] as String?) ?? ''),
          manualEventId: manual[row['article_id'] as String],
          categoryConfidence:
              categoryConfidence[row['article_id'] as String] ?? 0,
        ),
    ];
  }
}

int mathMin(int a, int b) => a < b ? a : b;

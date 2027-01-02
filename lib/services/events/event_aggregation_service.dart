import 'package:sqflite/sqflite.dart';

import '../../models/events/news_event.dart';
import '../repositories/event_repository.dart';
import 'event_clusterer.dart';
import 'quality_scorer.dart';

/// 一次融合聚合的结果统计（用于可观测性 §7.2 E）。
class AggregationResult {
  const AggregationResult({
    this.newEvents = 0,
    this.reusedEvents = 0,
    this.linkedArticles = 0,
    this.articleDuplicates = 0,
    this.uncertainPairs = const [],
    this.scoredArticles = 0,
    this.eventIds = const [],
  });

  final int newEvents;
  final int reusedEvents;
  final int linkedArticles;
  final int articleDuplicates;
  final List<UncertainEventPair> uncertainPairs;
  final int scoredArticles;
  final List<String> eventIds;
}

/// 多 Agent / RSS / 网页采集结果的统一融合入口（§6.1–§6.6）。
///
/// 严格约束：
/// - 文章级去重由 ArticleRepository 的 canonical_url / content_hash 保证；
/// - 本服务只写事件、关联、质量评分表，不删除或改写 raw_articles；
/// - 不确定匹配不自动合并，留待模型确认或用户处理；
/// - 重复执行幂等，不产生重复 Event-Article 关系。
class EventAggregationService {
  EventAggregationService({
    required this.db,
    required this.repository,
    this.clusterer = const EventClusterer(),
    this.scorer = const QualityScorer(),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final Database db;
  final EventRepository repository;
  final EventClusterer clusterer;
  final QualityScorer scorer;
  final DateTime Function() _now;

  Future<AggregationResult> aggregate({
    String topic = '',
    int limit = 200,
  }) async {
    final now = _now().toUtc();
    final signals = await repository.loadArticleSignals(limit: limit);
    if (signals.isEmpty) return const AggregationResult();

    final clustered = await clusterer.cluster(signals);
    var newEvents = 0;
    var reusedEvents = 0;
    var linkedArticles = 0;
    final clusterEventIds = <String>[];

    await db.transaction((txn) async {
      final existingByArticle = <String, String>{};
      final rows = await txn.rawQuery('''
        SELECT ea.article_id, ea.event_id FROM event_articles ea
        JOIN news_events e ON e.event_id = ea.event_id
        WHERE e.status = 'active' ''');
      for (final row in rows) {
        existingByArticle[row['article_id'] as String] =
            row['event_id'] as String;
      }

      for (final cluster in clustered.clusters) {
        String? eventId = cluster.existingEventId;
        if (eventId == null) {
          for (final article in cluster.articles) {
            final found = existingByArticle[article.articleId];
            if (found != null) {
              eventId = found;
              break;
            }
          }
        }
        if (eventId != null) {
          final exists = await txn.query('news_events',
              columns: ['event_id'],
              where: 'event_id = ? AND status = ?',
              whereArgs: [eventId, 'active'],
              limit: 1);
          if (exists.isEmpty) eventId = null;
        }

        if (eventId == null) {
          final first = cluster.articles.first;
          eventId = 'evt_${now.microsecondsSinceEpoch}_${newEvents}_'
              '${first.articleId}';
          await txn.insert('news_events', {
            'event_id': eventId,
            'title': first.title,
            'summary': first.content.length > 200
                ? first.content.substring(0, 200)
                : first.content,
            'event_time': first.publishedAt?.toUtc().toIso8601String(),
            'first_seen_at': now.toIso8601String(),
            'last_seen_at': now.toIso8601String(),
            'status': 'active',
            'merge_version': 'v1',
            'created_at': now.toIso8601String(),
            'updated_at': now.toIso8601String(),
          });
          newEvents++;
        } else {
          reusedEvents++;
        }
        clusterEventIds.add(eventId);

        for (var i = 0; i < cluster.articles.length; i++) {
          final article = cluster.articles[i];
          final inserted = await txn.insert(
            'event_articles',
            EventArticle(
              eventId: eventId,
              articleId: article.articleId,
              relationType: i == 0
                  ? EventRelationType.primary
                  : EventRelationType.coverage,
              matchConfidence: cluster.confidence,
              matchSource: cluster.matchSource,
              createdAt: now,
            ).toMap(),
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
          if (inserted > 0) linkedArticles++;
          existingByArticle[article.articleId] = eventId;
        }
        await txn.update(
          'news_events',
          {'last_seen_at': now.toIso8601String()},
          where: 'event_id = ?',
          whereArgs: [eventId],
        );
      }
    });

    // 质量评分：剔除转载链的重复信源后再计数，保证可解释性。
    for (var i = 0; i < clustered.clusters.length; i++) {
      final cluster = clustered.clusters[i];
      for (final article in cluster.articles) {
        final domains = _independentDomains(article, cluster.articles);
        final score = scorer.score(
          article.copyWith(sourceDomains: domains),
          now: now,
          topic: topic,
          eventArticleCount: cluster.articles.length,
        );
        await repository.saveQualityScore(score);
      }
    }

    return AggregationResult(
      newEvents: newEvents,
      reusedEvents: reusedEvents,
      linkedArticles: linkedArticles,
      articleDuplicates: clustered.articleDuplicates,
      uncertainPairs: clustered.uncertainPairs,
      scoredArticles: signals.length,
      eventIds: clusterEventIds,
    );
  }

  /// 同一通讯社稿件（相同正文指纹）被多个站点转载时，只保留一个独立信源域名。
  static List<String> _independentDomains(
    ArticleSignal article,
    List<ArticleSignal> members,
  ) {
    final syndicationSources = <String>{};
    if (article.syndicationFingerprint.isNotEmpty) {
      for (final other in members) {
        if (other.articleId != article.articleId &&
            other.syndicationFingerprint == article.syndicationFingerprint) {
          syndicationSources.addAll(other.sourceDomains);
        }
      }
    }
    final unique = <String>{};
    for (final domain in article.sourceDomains) {
      final normalized = QualityScorer.normalizeDomain(domain);
      if (normalized.isEmpty || syndicationSources.contains(normalized)) continue;
      unique.add(normalized);
    }
    return unique.isEmpty ? const ['unknown'] : unique.toList();
  }
}

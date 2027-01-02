import '../../models/events/news_event.dart';
import 'text_similarity.dart';

/// 参与事件聚合的文章输入信号（来自 raw_articles + article_sources + 分类）。
class ArticleSignal {
  const ArticleSignal({
    required this.articleId,
    required this.title,
    this.content = '',
    this.publishedAt,
    this.canonicalUrl = '',
    this.contentHash = '',
    this.sourceDomains = const [],
    this.entityHints = const {},
    this.syndicationFingerprint = '',
    this.manualEventId,
    this.categoryConfidence = 0,
    this.userFeedbackScore = 0,
  });

  final String articleId;
  final String title;
  final String content;
  final DateTime? publishedAt;
  final String canonicalUrl;
  final String contentHash;
  final List<String> sourceDomains;
  final Set<String> entityHints;
  final String syndicationFingerprint;
  final String? manualEventId;
  final double categoryConfidence;
  final double userFeedbackScore;

  ArticleSignal copyWith({
    List<String>? sourceDomains,
    double? categoryConfidence,
    double? userFeedbackScore,
  }) =>
      ArticleSignal(
        articleId: articleId,
        title: title,
        content: content,
        publishedAt: publishedAt,
        canonicalUrl: canonicalUrl,
        contentHash: contentHash,
        sourceDomains: sourceDomains ?? this.sourceDomains,
        entityHints: entityHints,
        syndicationFingerprint: syndicationFingerprint,
        manualEventId: manualEventId,
        categoryConfidence: categoryConfidence ?? this.categoryConfidence,
        userFeedbackScore: userFeedbackScore ?? this.userFeedbackScore,
      );
}

enum EventMatchDecision { match, noMatch, uncertain }

/// 可选模型辅助确认接口（§6.3 规则预筛 + 模型辅助）。
/// 实现方只需给出 match / no_match / uncertain，不直接写数据库。
abstract class EventMatchModel {
  Future<EventMatchDecision> decide(
    ArticleSignal candidate,
    ArticleSignal representative,
  );
}

/// 一个事件簇：多篇报道保留为独立文章，统一挂到同一事件。
class EventCluster {
  const EventCluster({
    required this.articles,
    required this.confidence,
    required this.matchSource,
    this.existingEventId,
  });

  final List<ArticleSignal> articles;
  final double confidence;
  final EventMatchSource matchSource;
  final String? existingEventId;

  String get title => articles.first.title;
}

/// 不确定匹配对：保留供人工确认，绝不自动合并。
class UncertainEventPair {
  const UncertainEventPair({
    required this.candidateArticleId,
    required this.existingArticleId,
    required this.score,
  });

  final String candidateArticleId;
  final String existingArticleId;
  final double score;
}

class ClusterResult {
  const ClusterResult({
    required this.clusters,
    required this.uncertainPairs,
    this.articleDuplicates = 0,
  });

  final List<EventCluster> clusters;
  final List<UncertainEventPair> uncertainPairs;

  /// 文章级重复数（规范化标题完全一致或相同内容指纹），仅统计不删除原文。
  final int articleDuplicates;
}

/// 事件聚合规则预筛（§6.2 / §6.3）。
class EventClusterer {
  const EventClusterer({
    this.timeWindow = const Duration(hours: 48),
    this.matchThreshold = 0.52,
    this.uncertainThreshold = 0.34,
    this.model,
  });

  final Duration timeWindow;
  final double matchThreshold;
  final double uncertainThreshold;
  final EventMatchModel? model;

  /// 计算两篇文章属于同一事件的匹配分数与建议决策。
  Future<({double score, EventMatchDecision decision})> scorePair(
    ArticleSignal a,
    ArticleSignal b,
  ) async {
    // 完全相同 canonical URL / 内容指纹属于文章级重复，不是两个独立事件。
    if ((a.canonicalUrl.isNotEmpty && a.canonicalUrl == b.canonicalUrl) ||
        (a.contentHash.isNotEmpty && a.contentHash == b.contentHash)) {
      return (score: 1.0, decision: EventMatchDecision.match);
    }
    final title = TextSimilarity.titleSimilarity(a.title, b.title);
    final content = TextSimilarity.contentSimilarity(a.content, b.content);
    final entityOverlap = _entityOverlap(a.entityHints, b.entityHints);
    var score = 0.55 * title + 0.25 * content + 0.20 * entityOverlap;

    // 同一通讯社稿件的转载：正文指纹相同但标题不同，归并但不计为独立信源。
    if (a.syndicationFingerprint.isNotEmpty &&
        a.syndicationFingerprint == b.syndicationFingerprint) {
      score = score > 0.9 ? score : 0.9;
    }

    // 时间窗口筛选：发布时间相差过大且非同源转载，直接排除。
    if (a.publishedAt != null &&
        b.publishedAt != null &&
        a.syndicationFingerprint != b.syndicationFingerprint &&
        a.publishedAt!.difference(b.publishedAt!).abs() > timeWindow) {
      score *= 0.5;
    }

    if (score >= matchThreshold) {
      return (score: score, decision: EventMatchDecision.match);
    }
    if (score >= uncertainThreshold && model != null) {
      final decision = await model!.decide(a, b);
      return (score: score, decision: decision);
    }
    if (score >= uncertainThreshold) {
      return (score: score, decision: EventMatchDecision.uncertain);
    }
    return (score: score, decision: EventMatchDecision.noMatch);
  }

  Future<ClusterResult> cluster(List<ArticleSignal> articles) async {
    final clusters = <EventCluster>[];
    final uncertain = <UncertainEventPair>[];
    var duplicates = 0;
    final seenCanonical = <String>{};
    final seenHashes = <String>{};

    for (final article in articles) {
      if (article.canonicalUrl.isNotEmpty &&
          !seenCanonical.add(article.canonicalUrl)) {
        duplicates++;
      }
      if (article.contentHash.isNotEmpty && !seenHashes.add(article.contentHash)) {
        duplicates++;
      }
      final manualId = article.manualEventId;
      if (manualId != null) {
        final existing = clusters.indexWhere((c) => c.existingEventId == manualId);
        if (existing >= 0) {
          clusters[existing].articles.add(article);
          continue;
        }
        clusters.add(EventCluster(
          articles: [article],
          confidence: 1.0,
          matchSource: EventMatchSource.user,
          existingEventId: manualId,
        ));
        continue;
      }

      var bestIndex = -1;
      var bestScore = 0.0;
      var bestDecision = EventMatchDecision.noMatch;
      for (var i = 0; i < clusters.length; i++) {
        final representative = clusters[i].articles.first;
        final evaluated = await scorePair(article, representative);
        if (evaluated.decision == EventMatchDecision.match &&
            evaluated.score > bestScore) {
          bestIndex = i;
          bestScore = evaluated.score;
          bestDecision = evaluated.decision;
        } else if (evaluated.decision == EventMatchDecision.uncertain &&
            bestIndex < 0) {
          uncertain.add(UncertainEventPair(
            candidateArticleId: article.articleId,
            existingArticleId: representative.articleId,
            score: evaluated.score,
          ));
          bestDecision = evaluated.decision;
        }
      }
      if (bestIndex >= 0 && bestDecision == EventMatchDecision.match) {
        final current = clusters[bestIndex];
        clusters[bestIndex] = EventCluster(
          articles: [...current.articles, article],
          confidence: bestScore,
          matchSource: bestScore >= 0.9
              ? current.matchSource
              : EventMatchSource.rule,
          existingEventId: current.existingEventId,
        );
      } else {
        clusters.add(EventCluster(
          articles: [article],
          confidence: 1.0,
          matchSource: EventMatchSource.rule,
        ));
      }
    }
    return ClusterResult(
      clusters: clusters,
      uncertainPairs: uncertain,
      articleDuplicates: duplicates,
    );
  }

  static double _entityOverlap(Set<String> a, Set<String> b) {
    if (a.isEmpty || b.isEmpty) return 0;
    return a.intersection(b).length / a.union(b).length;
  }
}

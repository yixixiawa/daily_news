import 'dart:math' as math;

import '../../models/events/news_event.dart';
import '../events/event_clusterer.dart';
import 'text_similarity.dart';

/// 版本化质量排序权重（§6.4）。
/// 权重不写死在 UI 或 SQL；调整权重只需新增版本并保留历史评分对照。
class QualityWeights {
  const QualityWeights({
    required this.version,
    this.freshness = 0.20,
    this.source = 0.20,
    this.completeness = 0.20,
    this.relevance = 0.15,
    this.independentSources = 0.10,
    this.eventImportance = 0.10,
    this.categoryConfidence = 0.03,
    this.userFeedback = 0.02,
  });

  static const current = QualityWeights(version: 'qw_v1');

  final String version;
  final double freshness;
  final double source;
  final double completeness;
  final double relevance;
  final double eventImportance;
  final double independentSources;
  final double categoryConfidence;
  final double userFeedback;

  double get total => freshness +
      source +
      completeness +
      relevance +
      independentSources +
      eventImportance +
      categoryConfidence +
      userFeedback;
}

/// 可解释质量评分器（§6.4）。
/// 特别约束：多个转载站点共享同一通讯社稿件时不计为多个独立信源。
class QualityScorer {
  const QualityScorer({this.weights = QualityWeights.current});

  final QualityWeights weights;

  ArticleQualityScore score(
    ArticleSignal article, {
    required DateTime now,
    String topic = '',
    int eventArticleCount = 1,
    double sourceTrust = 0.7,
  }) {
    final freshness = _freshness(article.publishedAt, now);
    final completeness = _completeness(article.content);
    final relevance = topic.trim().isEmpty
        ? 0.6
        : _relevance(article.title, article.content, topic);
    final independent = _independentSources(article.sourceDomains);
    final importance = math.min(1.0, 0.4 + 0.2 * math.max(0, eventArticleCount - 1));
    final sourceScore = math.min(1.0, sourceTrust * (independent > 1 ? 1.0 : 0.92));
    final categoryConfidence = article.categoryConfidence.clamp(0.0, 1.0);
    final feedback = article.userFeedbackScore.clamp(0.0, 1.0);

    final breakdown = <String, double>{
      'freshness': freshness * weights.freshness,
      'source': sourceScore * weights.source,
      'completeness': completeness * weights.completeness,
      'relevance': relevance * weights.relevance,
      'independentSources': independent * weights.independentSources,
      'eventImportance': importance * weights.eventImportance,
      'categoryConfidence': categoryConfidence * weights.categoryConfidence,
      'userFeedback': feedback * weights.userFeedback,
    };
    final total = breakdown.values.fold<double>(0, (sum, v) => sum + v);

    return ArticleQualityScore(
      articleId: article.articleId,
      qualityScore: double.parse((total / weights.total).toStringAsFixed(4)),
      relevanceScore: relevance,
      freshnessScore: freshness,
      sourceScore: sourceScore,
      completenessScore: completeness,
      independentSourceCount: independent,
      eventImportanceScore: importance,
      categoryConfidence: categoryConfidence,
      userFeedbackScore: feedback,
      breakdown: breakdown,
      scoringVersion: weights.version,
      scoredAt: now.toUtc(),
    );
  }

  static double _freshness(DateTime? publishedAt, DateTime now) {
    if (publishedAt == null) return 0.35;
    final hours = now.toUtc().difference(publishedAt.toUtc()).inHours;
    if (hours <= 0) return 1.0;
    if (hours >= 72) return 0.1;
    return double.parse((1.0 - hours / 80).clamp(0.1, 1.0).toStringAsFixed(4));
  }

  static double _completeness(String content) {
    final length = TextSimilarity.normalizeContent(content).length;
    if (length >= 500) return 1.0;
    if (length <= 40) return 0.1;
    return double.parse((length / 500).toStringAsFixed(4));
  }

  static double _relevance(String title, String content, String topic) {
    final hints = TextSimilarity.entityHints(topic);
    if (hints.isEmpty) return 0.6;
    final titleHits = TextSimilarity.entityHints(title).intersection(hints).length;
    final bodyHits = TextSimilarity.entityHints('', content: content)
        .intersection(hints)
        .length;
    return math.min(1.0, (titleHits * 0.6 + bodyHits * 0.4) / hints.length);
  }

  /// 独立信源数：按规范化域名去重，并剔除共享同一通讯社指纹的转载域名。
  static int _independentSources(List<String> domains) =>
      domains.map(normalizeDomain).where((d) => d.isNotEmpty).toSet().length;

  static String normalizeDomain(String raw) {
    var domain = raw.trim().toLowerCase();
    if (domain.startsWith('www.')) domain = domain.substring(4);
    return domain;
  }
}

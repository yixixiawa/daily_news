import '../../models/raw_article.dart';
import 'article_deduplicator.dart';

class RankedCluster {
  const RankedCluster({
    required this.cluster,
    required this.score,
    required this.matchedKeywords,
  });

  final ArticleCluster cluster;
  final double score;
  final List<String> matchedKeywords;
}

/// 文章排序：在筛选与事件合并之后，按「用户关注关键词 + 时效 + 多来源印证」打分。
/// 只调整展示/输入优先级，不删除任何文章；超出 Token 预算时由 PromptBuilder
/// 按此顺序从尾部裁剪，保证重要内容优先进入 AI 输入。
class ArticleRanker {
  ArticleRanker._();

  static List<RankedCluster> rankClusters(
    List<ArticleCluster> clusters, {
    List<String> keywords = const [],
    Map<String, int> feedbackContext = const {},
    DateTime? now,
  }) {
    final moment = (now ?? DateTime.now()).toUtc();
    final normalizedKeywords = <String, double>{};
    for (final kw in keywords) {
      final k = kw.trim().toLowerCase();
      if (k.isEmpty) continue;
      final feedback = feedbackContext[kw.trim()] ?? feedbackContext[kw] ?? 0;
      // 反馈热度作为温和加权：权重范围收敛在 1.0 ~ 2.0，避免热度压过时效
      final weight = 1.0 + (feedback.clamp(0, 10) / 10.0);
      normalizedKeywords[k] = weight;
    }

    final ranked = <RankedCluster>[];
    for (final cluster in clusters) {
      final haystackTitle = [for (final a in cluster.articles) a.title]
          .join(' ')
          .toLowerCase();
      final haystackBody = [
        for (final a in cluster.articles) '${a.summary} ${a.content}',
      ].join(' ').toLowerCase();

      var keywordScore = 0.0;
      final matched = <String>[];
      for (final entry in normalizedKeywords.entries) {
        final titleHit = haystackTitle.contains(entry.key);
        final bodyHit = haystackBody.contains(entry.key);
        if (titleHit || bodyHit) {
          keywordScore +=
              ((titleHit ? 3.0 : 0.0) + (bodyHit ? 1.0 : 0.0)) * entry.value;
          matched.add(entry.key);
        }
      }

      final ageHours = moment.difference(cluster.effectiveTime).inMinutes / 60;
      // 时效分：24 小时内接近 1，随时间衰减，7 天后接近 0
      final recency = ageHours <= 0 ? 1.0 : 1.0 / (1.0 + ageHours / 24.0);

      // 多来源印证加分：同一事件被多个独立来源报道时可信度更高
      final corroboration = cluster.sourceIds.length > 1 ? 0.75 : 0.0;

      // 正文完整度轻微加权，避免只有标题的空壳文章占优
      final completeness = cluster.primary.content.length >= 200 ? 0.2 : 0.0;

      final score = keywordScore + recency * 2.0 + corroboration + completeness;
      ranked.add(
        RankedCluster(cluster: cluster, score: score, matchedKeywords: matched),
      );
    }

    ranked.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      final byTime = b.cluster.effectiveTime.compareTo(a.cluster.effectiveTime);
      if (byTime != 0) return byTime;
      return a.cluster.primary.articleId.compareTo(b.cluster.primary.articleId);
    });
    return ranked;
  }

  /// 生成稳定的文章集合指纹：文章 ID + 内容指纹 + 来源关联，
  /// 用于缓存键，文章集合或来源关系变化即视为不同输入。
  static String fingerprintClusters(List<ArticleCluster> clusters) {
    final parts = <String>[];
    final sorted = [...clusters]
      ..sort((a, b) => a.primary.articleId.compareTo(b.primary.articleId));
    for (final c in sorted) {
      final ids = [for (final a in c.articles) a.articleId]..sort();
      final urls = [...c.sourceUrls]..sort();
      final hashes = [for (final a in c.articles) a.contentHash]..sort();
      parts.add('${ids.join(',')}:${hashes.join(',')}:${urls.join(',')}');
    }
    return parts.join('|');
  }

  /// 便捷方法：仅对原始文章列表打分（测试/独立使用）
  static List<RawArticle> rankArticles(
    List<RawArticle> articles, {
    List<String> keywords = const [],
    Map<String, int> feedbackContext = const {},
    DateTime? now,
  }) {
    final ranked = rankClusters(
      [
        for (final a in articles)
          ArticleCluster(primary: a, articles: [a], sources: const []),
      ],
      keywords: keywords,
      feedbackContext: feedbackContext,
      now: now,
    );
    return [for (final r in ranked) r.cluster.primary];
  }
}

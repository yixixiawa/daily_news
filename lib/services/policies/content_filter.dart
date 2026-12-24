import '../../models/collection_policy.dart';
import '../../models/raw_article.dart';
import '../collectors/collector_interface.dart';

/// 供筛选器读取的文章字段（不绑定具体数据库模型）
class FilterSubject {
  const FilterSubject({
    required this.title,
    required this.content,
    required this.summary,
    required this.url,
    required this.fetchedAt,
    this.publishedAt,
    this.language,
    this.contentType = 'article',
  });

  final String title;
  final String content;
  final String summary;
  final String url;
  final DateTime fetchedAt;
  final DateTime? publishedAt;
  final String? language;
  final String contentType;

  String get haystack => '$title\n$summary\n$content\n$url'.toLowerCase();
  DateTime get effectiveTime => publishedAt ?? fetchedAt;

  factory FilterSubject.fromCollected(CollectedArticle a) => FilterSubject(
    title: a.title,
    content: a.content,
    summary: a.summary,
    url: a.canonicalUrl,
    fetchedAt: a.fetchedAt,
    publishedAt: a.publishedAt,
    language: a.language,
    contentType: a.contentType,
  );

  factory FilterSubject.fromRaw(RawArticle a) => FilterSubject(
    title: a.title,
    content: a.content,
    summary: a.summary,
    url: a.canonicalUrl,
    fetchedAt: a.fetchedAt,
    publishedAt: a.publishedAt,
    language: a.language,
    contentType: a.contentType,
  );
}

class FilterDecision {
  const FilterDecision({
    required this.allowed,
    this.relevance = 1,
    this.reason,
  });

  final bool allowed;
  final double relevance;
  final String? reason;
}

/// 内容筛选：包含/排除关键词（AND / OR / NOT）、URL 与正文正则、
/// 内容类型、语言、时间窗口与最低相关度。纯 Dart，可离线单测。
class ContentFilter {
  ContentFilter._();

  static FilterDecision evaluate(
    FilterSubject subject,
    CollectionPolicy policy, {
    DateTime? now,
  }) {
    if (!policy.enabled) {
      return const FilterDecision(allowed: true);
    }
    final text = subject.haystack;
    final title = subject.title.toLowerCase();

    for (final word in policy.excludeKeywords) {
      final kw = word.trim().toLowerCase();
      if (kw.isNotEmpty && text.contains(kw)) {
        return FilterDecision(allowed: false, reason: '命中排除关键词「$kw」');
      }
    }
    for (final expr in policy.excludePatterns) {
      if (RegExp(expr, caseSensitive: false).hasMatch(text)) {
        return FilterDecision(allowed: false, reason: '命中排除模式「$expr」');
      }
    }
    if (policy.includePatterns.isNotEmpty) {
      final matched = policy.includePatterns.where(
        (expr) => RegExp(expr, caseSensitive: false).hasMatch(text),
      );
      if (matched.isEmpty) {
        return const FilterDecision(allowed: false, reason: '未命中包含模式');
      }
    }

    var relevance = 1.0;
    final includes = policy.includeKeywords
        .map((e) => e.trim().toLowerCase())
        .where((e) => e.isNotEmpty)
        .toList();
    if (includes.isNotEmpty) {
      final hits = includes.where((kw) => text.contains(kw)).toList();
      final ok = policy.keywordMode == KeywordMode.and
          ? hits.length == includes.length
          : hits.isNotEmpty;
      if (!ok) {
        return FilterDecision(
          allowed: false,
          relevance: 0,
          reason: policy.keywordMode == KeywordMode.and
              ? '未同时命中全部包含关键词'
              : '未命中包含关键词',
        );
      }
      final titleHits = hits.where((kw) => title.contains(kw)).length;
      relevance = hits.length / includes.length + titleHits * 0.15;
    }

    if (policy.contentTypes.isNotEmpty &&
        !policy.contentTypes
            .map((e) => e.toLowerCase())
            .contains(subject.contentType.toLowerCase())) {
      return FilterDecision(
        allowed: false,
        relevance: relevance,
        reason: '内容类型「${subject.contentType}」不在允许范围',
      );
    }
    if (policy.language != null && policy.language!.trim().isNotEmpty) {
      final expected = policy.language!.trim().toLowerCase();
      if (subject.language != null &&
          subject.language!.toLowerCase() != expected) {
        return FilterDecision(
          allowed: false,
          relevance: relevance,
          reason: '语言「${subject.language}」不匹配「$expected」',
        );
      }
    }

    final moment = subject.effectiveTime.toUtc();
    final reference = (now ?? DateTime.now()).toUtc();
    if (policy.timeWindowHours != null) {
      final cutoff = reference.subtract(
        Duration(hours: policy.timeWindowHours!),
      );
      if (moment.isBefore(cutoff)) {
        return FilterDecision(
          allowed: false,
          relevance: relevance,
          reason: '早于最近 ${policy.timeWindowHours} 小时的时间窗口',
        );
      }
    }
    if (policy.customSince != null &&
        moment.isBefore(policy.customSince!.toUtc())) {
      return const FilterDecision(allowed: false, reason: '早于自定义起始时间');
    }
    if (policy.customUntil != null &&
        moment.isAfter(policy.customUntil!.toUtc())) {
      return const FilterDecision(allowed: false, reason: '晚于自定义结束时间');
    }
    if (relevance < policy.minRelevance) {
      return FilterDecision(
        allowed: false,
        relevance: relevance,
        reason:
            '相关度 ${relevance.toStringAsFixed(2)} 低于阈值 ${policy.minRelevance}',
      );
    }
    return FilterDecision(allowed: true, relevance: relevance);
  }

  /// 从 URL 与标题推断内容类型，供 contentTypes 筛选使用。
  /// 仅做结构分类，不编造文章事实。
  static String classifyContentType(String url, String title) {
    final text = '$url $title'.toLowerCase();
    if (text.contains('/release') ||
        text.contains('release ') ||
        text.contains('发布说明')) {
      return 'release';
    }
    if (text.contains('/issues/') || text.contains('issue #')) return 'issue';
    if (text.contains('/docs/') || text.contains('文档更新')) return 'docs';
    if (text.contains('report') ||
        text.contains('研究报告') ||
        text.contains('白皮书')) {
      return 'report';
    }
    if (text.contains('/blog/') ||
        text.contains('技术文章') ||
        text.contains('教程')) {
      return 'tech_article';
    }
    if (text.contains('公告') || text.contains('announcement')) {
      return 'announcement';
    }
    return 'news';
  }
}

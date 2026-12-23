import '../core/ids.dart';

/// 正文提取状态：
/// - success：完整提取到标题与正文；
/// - partial：有标题但正文较短或仅拿到摘要（如实标记，不补写）；
/// - failed：解析/提取失败，[extractionError] 记录明确原因。
enum ExtractionStatus {
  success('success'),
  partial('partial'),
  failed('failed');

  const ExtractionStatus(this.value);
  final String value;

  static ExtractionStatus from(String? value) => switch (value) {
    'partial' => ExtractionStatus.partial,
    'failed' => ExtractionStatus.failed,
    _ => ExtractionStatus.success,
  };

  String get label => switch (this) {
    ExtractionStatus.success => '已提取',
    ExtractionStatus.partial => '部分提取',
    ExtractionStatus.failed => '提取失败',
  };
}

/// 真实采集得到的原始文章。与 AI 编译后的 DailyReport / NewsItem 完全分离。
class RawArticle {
  RawArticle({
    String? articleId,
    required this.canonicalUrl,
    required this.title,
    required this.content,
    required this.summary,
    required this.contentHash,
    required this.fetchedAt,
    this.author,
    this.publishedAt,
    this.language,
    this.contentType = 'article',
    this.extractionStatus = ExtractionStatus.success,
    this.extractionError,
  }) : articleId = articleId ?? newLocalId('art');

  final String articleId;

  /// 规范化后的原始文章地址（保留真实 URL，不编造）
  final String canonicalUrl;
  final String title;
  final String content;
  final String summary;
  final String? author;

  /// 原始发布时间（来自 RSS/Atom/网页元数据；未知为 null）
  final DateTime? publishedAt;

  /// 实际采集时间（与原始发布时间分开保存）
  final DateTime fetchedAt;

  /// 内容指纹（SHA-256），跨来源去重依据
  final String contentHash;
  final String? language;
  final String contentType;
  final ExtractionStatus extractionStatus;
  final String? extractionError;

  Map<String, Object?> toMap() => {
    'article_id': articleId,
    'canonical_url': canonicalUrl,
    'title': title,
    'content': content,
    'summary': summary,
    'author': author,
    'published_at': publishedAt?.toIso8601String(),
    'fetched_at': fetchedAt.toIso8601String(),
    'content_hash': contentHash,
    'language': language,
    'content_type': contentType,
    'extraction_status': extractionStatus.value,
    'extraction_error': extractionError,
  };

  factory RawArticle.fromMap(Map<String, Object?> map) => RawArticle(
    articleId: map['article_id'] as String,
    canonicalUrl: map['canonical_url'] as String,
    title: map['title'] as String? ?? '',
    content: map['content'] as String? ?? '',
    summary: map['summary'] as String? ?? '',
    author: map['author'] as String?,
    publishedAt: parseArticleDate(map['published_at']),
    fetchedAt:
        parseArticleDate(map['fetched_at']) ??
        DateTime.fromMillisecondsSinceEpoch(0),
    contentHash: map['content_hash'] as String,
    language: map['language'] as String?,
    contentType: map['content_type'] as String? ?? 'article',
    extractionStatus: ExtractionStatus.from(
      map['extraction_status'] as String?,
    ),
    extractionError: map['extraction_error'] as String?,
  );

  static DateTime? parseArticleDate(Object? value) {
    if (value == null) return null;
    if (value is DateTime) return value.toUtc();
    final text = value.toString().trim();
    if (text.isEmpty) return null;
    return DateTime.tryParse(text)?.toUtc();
  }
}

/// 一篇文章被发现来源的关联记录。同一文章可来自多个信息源/入口。
class ArticleSource {
  const ArticleSource({
    required this.articleId,
    required this.sourceId,
    required this.endpointId,
    required this.originalUrl,
    required this.firstSeenAt,
    required this.lastSeenAt,
  });

  final String articleId;
  final String sourceId;
  final String endpointId;

  /// 该来源/入口实际提供的链接（规范化前保留原始发现地址）
  final String originalUrl;
  final DateTime firstSeenAt;
  final DateTime lastSeenAt;

  Map<String, Object?> toMap() => {
    'article_id': articleId,
    'source_id': sourceId,
    'endpoint_id': endpointId,
    'original_url': originalUrl,
    'first_seen_at': firstSeenAt.toIso8601String(),
    'last_seen_at': lastSeenAt.toIso8601String(),
  };

  factory ArticleSource.fromMap(Map<String, Object?> map) => ArticleSource(
    articleId: map['article_id'] as String,
    sourceId: map['source_id'] as String,
    endpointId: map['endpoint_id'] as String,
    originalUrl: map['original_url'] as String,
    firstSeenAt:
        RawArticle.parseArticleDate(map['first_seen_at']) ??
        DateTime.fromMillisecondsSinceEpoch(0),
    lastSeenAt:
        RawArticle.parseArticleDate(map['last_seen_at']) ??
        DateTime.fromMillisecondsSinceEpoch(0),
  );
}

/// 原始文章及其全部来源关系（查询视图）
class RawArticleWithSources {
  const RawArticleWithSources(this.article, this.sources);

  final RawArticle article;
  final List<ArticleSource> sources;
}

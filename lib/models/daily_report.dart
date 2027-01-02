import 'dart:convert';

/// 日报模型 - 对应 daily_reports 表
///
/// P4 起额外保存编译关联：`editorialRunId`（editorial_runs 主键）、
/// `subscriptionId`（订阅方案）与 `templateId`（编译模板）。
/// 旧数据 / 缓存表没有这些列时为 null，保持向后兼容。
class DailyReport {
  final int? id;
  final String reportDate; // 格式 yyyy-MM-dd
  final String title;
  final String content; // Markdown 格式
  final String summary;
  final List<String> sources; // 来源链接
  final List<String> keywords; // 涉及的关键词
  final bool isFavorite;
  final DateTime createdAt;

  /// 本次日报对应的 AI 编译运行记录 ID（可为 null：旧数据 / 离线回顾）
  final String? editorialRunId;
  final String? subscriptionId;
  final String? templateId;

  DailyReport({
    this.id,
    required this.reportDate,
    required this.title,
    required this.content,
    required this.summary,
    this.sources = const [],
    this.keywords = const [],
    this.isFavorite = false,
    DateTime? createdAt,
    this.editorialRunId,
    this.subscriptionId,
    this.templateId,
  }) : createdAt = createdAt ?? DateTime.now();

  Map<String, Object?> toMap() => {
    if (id != null) 'id': id,
    'report_date': reportDate,
    'title': title,
    'content': content,
    'summary': summary,
    'sources': jsonEncode(sources),
    'keywords': jsonEncode(keywords),
    'is_favorite': isFavorite ? 1 : 0,
    'created_at': createdAt.toIso8601String(),
    'editorial_run_id': editorialRunId,
    'subscription_id': subscriptionId,
    'template_id': templateId,
  };

  factory DailyReport.fromMap(Map<String, Object?> map) => DailyReport(
    id: map['id'] as int?,
    reportDate: map['report_date'] as String,
    title: map['title'] as String? ?? '',
    content: map['content'] as String? ?? '',
    summary: map['summary'] as String? ?? '',
    sources: (map['sources'] == null || (map['sources'] as String).isEmpty)
        ? <String>[]
        : List<String>.from(jsonDecode(map['sources'] as String) as List),
    keywords: (map['keywords'] == null || (map['keywords'] as String).isEmpty)
        ? <String>[]
        : List<String>.from(jsonDecode(map['keywords'] as String) as List),
    isFavorite: (map['is_favorite'] as int? ?? 0) == 1,
    createdAt: DateTime.parse(map['created_at'] as String),
    editorialRunId: map['editorial_run_id'] as String?,
    subscriptionId: map['subscription_id'] as String?,
    templateId: map['template_id'] as String?,
  );

  DailyReport copyWith({
    bool? isFavorite,
    String? editorialRunId,
    String? subscriptionId,
    String? templateId,
  }) => DailyReport(
    id: id,
    reportDate: reportDate,
    title: title,
    content: content,
    summary: summary,
    sources: sources,
    keywords: keywords,
    isFavorite: isFavorite ?? this.isFavorite,
    createdAt: createdAt,
    editorialRunId: editorialRunId ?? this.editorialRunId,
    subscriptionId: subscriptionId ?? this.subscriptionId,
    templateId: templateId ?? this.templateId,
  );

  /// 仅更新数据库自增 id（插入后回填）
  DailyReport copyWithId(int id) => DailyReport(
    id: id,
    reportDate: reportDate,
    title: title,
    content: content,
    summary: summary,
    sources: sources,
    keywords: keywords,
    isFavorite: isFavorite,
    createdAt: createdAt,
    editorialRunId: editorialRunId,
    subscriptionId: subscriptionId,
    templateId: templateId,
  );
}

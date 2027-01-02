// P7 事件聚合与质量评分模型（§6.3–§6.5）。

enum NewsEventStatus {
  active('active'),
  merged('merged'),
  archived('archived');

  const NewsEventStatus(this.value);
  final String value;

  static NewsEventStatus from(String? value) => NewsEventStatus.values
      .firstWhere((s) => s.value == value, orElse: () => NewsEventStatus.active);
}

enum EventRelationType {
  primary('primary'),
  coverage('coverage'),
  related('related'),
  duplicate('duplicate');

  const EventRelationType(this.value);
  final String value;

  static EventRelationType from(String? value) => EventRelationType.values
      .firstWhere((s) => s.value == value,
          orElse: () => EventRelationType.coverage);
}

enum EventMatchSource {
  rule('rule'),
  model('model'),
  user('user');

  const EventMatchSource(this.value);
  final String value;
}

enum MergeAuditAction {
  merge('merge'),
  split('split'),
  undo('undo');

  const MergeAuditAction(this.value);
  final String value;

  static MergeAuditAction from(String? value) => MergeAuditAction.values
      .firstWhere((a) => a.value == value, orElse: () => MergeAuditAction.merge);
}

enum MergeAuditActor {
  user('user'),
  system('system'),
  model('model');

  const MergeAuditActor(this.value);
  final String value;

  static MergeAuditActor from(String? value) => MergeAuditActor.values
      .firstWhere((a) => a.value == value, orElse: () => MergeAuditActor.system);
}

/// 新闻事件：多篇不同媒体的报道挂到同一个 Event，不删除原文章。
class NewsEvent {
  NewsEvent({
    String? eventId,
    required this.title,
    this.summary = '',
    this.eventTime,
    DateTime? firstSeenAt,
    DateTime? lastSeenAt,
    this.status = NewsEventStatus.active,
    this.mergeVersion = 'v1',
    DateTime? createdAt,
    DateTime? updatedAt,
  })  : eventId = eventId ?? 'evt_${DateTime.now().microsecondsSinceEpoch}',
        firstSeenAt = firstSeenAt ?? DateTime.now().toUtc(),
        lastSeenAt = lastSeenAt ?? firstSeenAt ?? DateTime.now().toUtc(),
        createdAt = createdAt ?? DateTime.now().toUtc(),
        updatedAt = updatedAt ?? DateTime.now().toUtc();

  final String eventId;
  final String title;
  final String summary;
  final DateTime? eventTime;
  final NewsEventStatus status;
  final String mergeVersion;
  final DateTime firstSeenAt;
  final DateTime lastSeenAt;
  final DateTime createdAt;
  final DateTime updatedAt;

  Map<String, Object?> toMap() => {
        'event_id': eventId,
        'title': title,
        'summary': summary,
        'event_time': eventTime?.toUtc().toIso8601String(),
        'first_seen_at': firstSeenAt.toUtc().toIso8601String(),
        'last_seen_at': lastSeenAt.toUtc().toIso8601String(),
        'status': status.value,
        'merge_version': mergeVersion,
        'created_at': createdAt.toUtc().toIso8601String(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
      };

  factory NewsEvent.fromMap(Map<String, Object?> m) => NewsEvent(
        eventId: m['event_id'] as String,
        title: m['title'] as String,
        summary: (m['summary'] as String?) ?? '',
        eventTime: m['event_time'] == null
            ? null
            : DateTime.parse(m['event_time'] as String).toUtc(),
        firstSeenAt: DateTime.parse(m['first_seen_at'] as String).toUtc(),
        lastSeenAt: DateTime.parse(m['last_seen_at'] as String).toUtc(),
        status: NewsEventStatus.from(m['status'] as String?),
        mergeVersion: (m['merge_version'] as String?) ?? 'v1',
        createdAt: DateTime.parse(m['created_at'] as String).toUtc(),
        updatedAt: DateTime.parse(m['updated_at'] as String).toUtc(),
      );
}

/// 事件与文章关联：保留匹配来源与置信度，支持手动优先。
class EventArticle {
  EventArticle({
    required this.eventId,
    required this.articleId,
    this.relationType = EventRelationType.coverage,
    this.matchConfidence,
    this.matchSource = EventMatchSource.rule,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now().toUtc();

  final String eventId;
  final String articleId;
  final EventRelationType relationType;
  final double? matchConfidence;
  final EventMatchSource matchSource;
  final DateTime createdAt;

  Map<String, Object?> toMap() => {
        'event_id': eventId,
        'article_id': articleId,
        'relation_type': relationType.value,
        'match_confidence': matchConfidence,
        'match_source': matchSource.value,
        'created_at': createdAt.toUtc().toIso8601String(),
      };
}

/// 可解释文章质量评分（各维度 + 权重版本）。
class ArticleQualityScore {
  const ArticleQualityScore({
    required this.articleId,
    required this.qualityScore,
    this.relevanceScore = 0,
    this.freshnessScore = 0,
    this.sourceScore = 0,
    this.completenessScore = 0,
    this.independentSourceCount = 0,
    this.eventImportanceScore = 0,
    this.categoryConfidence = 0,
    this.userFeedbackScore = 0,
    this.breakdown = const {},
    required this.scoringVersion,
    required this.scoredAt,
  });

  final String articleId;
  final double qualityScore;
  final double relevanceScore;
  final double freshnessScore;
  final double sourceScore;
  final double completenessScore;
  final int independentSourceCount;
  final double eventImportanceScore;
  final double categoryConfidence;
  final double userFeedbackScore;
  final Map<String, double> breakdown;
  final String scoringVersion;
  final DateTime scoredAt;

  Map<String, Object?> toMap() => {
        'article_id': articleId,
        'quality_score': qualityScore,
        'relevance_score': relevanceScore,
        'freshness_score': freshnessScore,
        'source_score': sourceScore,
        'completeness_score': completenessScore,
        'independent_source_count': independentSourceCount,
        'event_importance_score': eventImportanceScore,
        'category_confidence': categoryConfidence,
        'user_feedback_score': userFeedbackScore,
        'breakdown_json': _encodeBreakdown(breakdown),
        'scoring_version': scoringVersion,
        'scored_at': scoredAt.toUtc().toIso8601String(),
      };

  factory ArticleQualityScore.fromMap(Map<String, Object?> m) =>
      ArticleQualityScore(
        articleId: m['article_id'] as String,
        qualityScore: (m['quality_score'] as num).toDouble(),
        relevanceScore: (m['relevance_score'] as num?)?.toDouble() ?? 0,
        freshnessScore: (m['freshness_score'] as num?)?.toDouble() ?? 0,
        sourceScore: (m['source_score'] as num?)?.toDouble() ?? 0,
        completenessScore: (m['completeness_score'] as num?)?.toDouble() ?? 0,
        independentSourceCount:
            (m['independent_source_count'] as num?)?.toInt() ?? 0,
        eventImportanceScore:
            (m['event_importance_score'] as num?)?.toDouble() ?? 0,
        categoryConfidence: (m['category_confidence'] as num?)?.toDouble() ?? 0,
        userFeedbackScore: (m['user_feedback_score'] as num?)?.toDouble() ?? 0,
        breakdown: _decodeBreakdown(m['breakdown_json'] as String?),
        scoringVersion: (m['scoring_version'] as String?) ?? 'unknown',
        scoredAt: DateTime.parse(m['scored_at'] as String).toUtc(),
      );
}

String _encodeBreakdown(Map<String, double> breakdown) {
  final buffer = StringBuffer('{');
  var first = true;
  for (final entry in breakdown.entries) {
    if (!first) buffer.write(',');
    first = false;
    buffer.write('"${entry.key}":${entry.value.toStringAsFixed(4)}');
  }
  return '$buffer}';
}

Map<String, double> _decodeBreakdown(String? raw) {
  if (raw == null || raw.isEmpty) return const {};
  // 只承载本模块写出的简单数值字典，避免为可解释明细引入额外解析依赖。
  final matches = RegExp(r'"([^"]+)":(-?[0-9.]+)').allMatches(raw);
  return {
    for (final m in matches) m.group(1)!: double.parse(m.group(2)!),
  };
}

/// 事件合并 / 拆分 / 撤销审计记录。
class EventMergeAudit {
  EventMergeAudit({
    String? auditId,
    required this.sourceEventId,
    required this.targetEventId,
    required this.action,
    this.reason,
    required this.actor,
    DateTime? createdAt,
  })  : auditId = auditId ?? 'audit_${DateTime.now().microsecondsSinceEpoch}',
        createdAt = createdAt ?? DateTime.now().toUtc();

  final String auditId;
  final String sourceEventId;
  final String targetEventId;
  final MergeAuditAction action;
  final String? reason;
  final MergeAuditActor actor;
  final DateTime createdAt;

  Map<String, Object?> toMap() => {
        'audit_id': auditId,
        'source_event_id': sourceEventId,
        'target_event_id': targetEventId,
        'action': action.value,
        'reason': reason,
        'actor': actor.value,
        'created_at': createdAt.toUtc().toIso8601String(),
      };
}

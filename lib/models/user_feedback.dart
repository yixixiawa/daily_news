/// 用户反馈类型
enum FeedbackType {
  like('like', 1),
  dislike('dislike', -1),
  more('more', 2),
  less('less', -2);

  final String value;
  final int weightDelta; // 对关键词权重的影响
  const FeedbackType(this.value, this.weightDelta);

  static FeedbackType fromString(String v) => values.firstWhere(
        (e) => e.value == v,
        orElse: () => like,
      );
}

/// 用户反馈模型 - 对应 user_feedback 表
class UserFeedback {
  final int? id;
  final int reportId;
  final String keyword;
  final FeedbackType feedbackType;
  final DateTime createdAt;

  UserFeedback({
    this.id,
    required this.reportId,
    required this.keyword,
    required this.feedbackType,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  Map<String, Object?> toMap() => {
        if (id != null) 'id': id,
        'report_id': reportId,
        'keyword': keyword,
        'feedback_type': feedbackType.value,
        'created_at': createdAt.toIso8601String(),
      };

  factory UserFeedback.fromMap(Map<String, Object?> map) => UserFeedback(
        id: map['id'] as int?,
        reportId: map['report_id'] as int,
        keyword: map['keyword'] as String,
        feedbackType: FeedbackType.fromString(map['feedback_type'] as String),
        createdAt: DateTime.parse(map['created_at'] as String),
      );
}

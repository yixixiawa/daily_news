/// 基于阅读历史自动发现的关键词推荐
class KeywordSuggestion {
  final int? id;
  final String keyword;
  final String reason; // 推荐理由，例如「近期与「健康饮食」常一起出现」
  final double score; // 推荐强度 0-1
  final DateTime createdAt;

  KeywordSuggestion({
    this.id,
    required this.keyword,
    this.reason = '',
    this.score = 0,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  Map<String, Object?> toMap() => {
        if (id != null) 'id': id,
        'keyword': keyword,
        'reason': reason,
        'score': score,
        'created_at': createdAt.toIso8601String(),
      };

  factory KeywordSuggestion.fromMap(Map<String, Object?> map) => KeywordSuggestion(
        id: map['id'] as int?,
        keyword: map['keyword'] as String,
        reason: (map['reason'] as String?) ?? '',
        score: (map['score'] as num?)?.toDouble() ?? 0,
        createdAt: DateTime.parse(map['created_at'] as String),
      );
}

/// 用户关键词模型 - 对应 user_keywords 表
class UserKeyword {
  final int? id;
  final String keyword;
  final int weight; // 权重，基于用户反馈动态调整
  final DateTime createdAt;

  UserKeyword({
    this.id,
    required this.keyword,
    this.weight = 0,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  Map<String, Object?> toMap() => {
        if (id != null) 'id': id,
        'keyword': keyword,
        'weight': weight,
        'created_at': createdAt.toIso8601String(),
      };

  factory UserKeyword.fromMap(Map<String, Object?> map) => UserKeyword(
        id: map['id'] as int?,
        keyword: map['keyword'] as String,
        weight: map['weight'] as int? ?? 0,
        createdAt: DateTime.parse(map['created_at'] as String),
      );

  UserKeyword copyWith({int? weight}) => UserKeyword(
        id: id,
        keyword: keyword,
        weight: weight ?? this.weight,
        createdAt: createdAt,
      );
}

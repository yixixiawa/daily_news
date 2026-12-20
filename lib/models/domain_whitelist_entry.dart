/// 域名白名单条目 - 对应 domain_whitelist 表
///
/// [domainPattern] 支持两种形式：
/// 1. 普通域名后缀，如 `gov.cn`、`people.com.cn`
/// 2. 正则表达式（以 `re:` 前缀标识），如 `re:^(www\.)?xinhuanet\.com$`
///
/// 自动学习（v5）：条目额外记录「从哪来的」「被引用多少次」「可信度多少」，
/// 供学习算法决定是否自动放行，以及供用户在「数据与安全」页审查。
class DomainWhitelistEntry {
  DomainWhitelistEntry({
    this.id,
    required this.domainPattern,
    this.isActive = true,
    this.source = WhitelistSource.builtin,
    this.status = WhitelistStatus.active,
    this.hitCount = 0,
    this.trustScore = 0,
    this.createdAt,
    this.lastSeenAt,
  });

  final int? id;
  final String domainPattern;
  final bool isActive;

  /// 规则来源：内置 / 手动添加 / 自动学习
  final String source;
  /// 状态：已放行 / 待用户确认 / 已拒绝
  final String status;
  /// 被日报引用（命中）的次数，作为自动放行的统计依据
  final int hitCount;
  /// 可信度评分（越高越可信，详见 WhitelistLearningService 的打分模型）
  final double trustScore;
  final DateTime? createdAt;
  final DateTime? lastSeenAt;

  bool get isRegex => domainPattern.startsWith('re:');

  /// 获取真正的正则表达式部分
  String get regexBody => domainPattern.substring(3);

  /// 是否处于「待用户确认」状态（学习算法无法自行决断）
  bool get isPending => status == WhitelistStatus.pending;
  bool get isRejected => status == WhitelistStatus.rejected;
  bool get isLearned => source == WhitelistSource.learned;

  /// 来源的展示文案
  String get sourceLabel => switch (source) {
        WhitelistSource.builtin => '内置',
        WhitelistSource.manual => '手动添加',
        WhitelistSource.learned => '自动学习',
        _ => source,
      };

  /// 状态的展示文案
  String get statusLabel => switch (status) {
        WhitelistStatus.pending => '待确认',
        WhitelistStatus.rejected => '已拒绝',
        _ => isActive ? '已启用' : '已停用',
      };

  Map<String, Object?> toMap() => {
        if (id != null) 'id': id,
        'domain_pattern': domainPattern,
        'is_active': isActive ? 1 : 0,
        'source': source,
        'status': status,
        'hit_count': hitCount,
        'trust_score': trustScore,
        'created_at': createdAt?.toIso8601String(),
        'last_seen_at': lastSeenAt?.toIso8601String(),
      };

  factory DomainWhitelistEntry.fromMap(Map<String, Object?> map) =>
      DomainWhitelistEntry(
        id: map['id'] as int?,
        domainPattern: map['domain_pattern'] as String,
        isActive: (map['is_active'] as int? ?? 1) == 1,
        source: (map['source'] as String?) ?? WhitelistSource.builtin,
        status: (map['status'] as String?) ?? WhitelistStatus.active,
        hitCount: (map['hit_count'] as int?) ?? 0,
        trustScore: (map['trust_score'] as num?)?.toDouble() ?? 0,
        createdAt: map['created_at'] == null
            ? null
            : DateTime.tryParse(map['created_at'] as String),
        lastSeenAt: map['last_seen_at'] == null
            ? null
            : DateTime.tryParse(map['last_seen_at'] as String),
      );

  DomainWhitelistEntry copyWith({
    bool? isActive,
    String? status,
    int? hitCount,
    double? trustScore,
    DateTime? lastSeenAt,
  }) =>
      DomainWhitelistEntry(
        id: id,
        domainPattern: domainPattern,
        isActive: isActive ?? this.isActive,
        source: source,
        status: status ?? this.status,
        hitCount: hitCount ?? this.hitCount,
        trustScore: trustScore ?? this.trustScore,
        createdAt: createdAt,
        lastSeenAt: lastSeenAt ?? this.lastSeenAt,
      );
}

/// 规则来源
class WhitelistSource {
  /// 应用预置
  static const String builtin = 'builtin';
  /// 用户手动添加 / AI 服务商自动登记
  static const String manual = 'manual';
  /// 从日报来源中自动学习得到
  static const String learned = 'learned';
}

/// 规则状态
class WhitelistStatus {
  /// 放行的（学习算法或用户已确认）
  static const String active = 'active';
  /// 待用户确认（学习算法无法自行决断）
  static const String pending = 'pending';
  /// 被拒绝 / 命中一票否决规则，不再重复建议
  static const String rejected = 'rejected';
}

/// 自动学习模式
class WhitelistLearnMode {
  /// 关闭：不做任何学习
  static const String off = 'off';
  /// 确认模式（默认）：学习到的域名一律进入待确认，由用户决定
  static const String confirm = 'confirm';
  /// 自动模式：达到可信阈值自动放行，未达阈值仍进待确认
  static const String auto = 'auto';

  static const List<String> values = [off, confirm, auto];

  static String normalize(String v) => values.contains(v) ? v : confirm;

  static String label(String v) => switch (normalize(v)) {
        off => '关闭',
        auto => '自动放行（达阈值）',
        _ => '仅提示我确认',
      };

  static String description(String v) => switch (normalize(v)) {
        off => '不学习任何新域名，仅使用现有规则',
        auto => 'AI 日报中出现的域名，可信度达标后自动放行，其余待你确认',
        _ => 'AI 日报中出现的新域名会先放入待确认列表，由你决定是否放行',
      };
}

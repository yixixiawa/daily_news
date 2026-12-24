import 'dart:convert';

import '../core/ids.dart';

/// 关键词组合模式：AND 表示包含关键词全部命中；OR 表示任一命中。
/// 排除关键词与排除模式一律按 NOT 处理（命中即拒绝）。
enum KeywordMode {
  and('AND'),
  or('OR');

  const KeywordMode(this.value);
  final String value;

  static KeywordMode from(String? value) =>
      value == 'AND' ? KeywordMode.and : KeywordMode.or;
}

/// 采集规则：描述「从哪些入口、按什么条件获取哪些内容」。
/// 一条规则可绑定订阅 + 可选来源 + 可选入口；未绑定来源/入口时对该订阅全局生效。
class CollectionPolicy {
  CollectionPolicy({
    String? policyId,
    required this.subscriptionId,
    this.sourceId,
    this.endpointId,
    this.includeKeywords = const [],
    this.excludeKeywords = const [],
    this.keywordMode = KeywordMode.or,
    this.includePatterns = const [],
    this.excludePatterns = const [],
    this.contentTypes = const [],
    this.language,
    this.timeWindowHours,
    this.customSince,
    this.customUntil,
    this.minRelevance = 0,
    this.priority = 0,
    this.enabled = true,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) : policyId = policyId ?? newLocalId('pol'),
       createdAt = createdAt ?? DateTime.now().toUtc(),
       updatedAt = updatedAt ?? DateTime.now().toUtc();

  final String policyId;
  final String subscriptionId;
  final String? sourceId;
  final String? endpointId;
  final List<String> includeKeywords;
  final List<String> excludeKeywords;
  final KeywordMode keywordMode;
  final List<String> includePatterns;
  final List<String> excludePatterns;
  final List<String> contentTypes;
  final String? language;
  final int? timeWindowHours;
  final DateTime? customSince;
  final DateTime? customUntil;
  final double minRelevance;
  final int priority;
  final bool enabled;
  final DateTime createdAt;
  final DateTime updatedAt;

  /// 约束 specificity：入口级 > 来源级 > 订阅级，同级再按 priority。
  int get specificity => endpointId != null
      ? 2
      : sourceId != null
      ? 1
      : 0;

  CollectionPolicy copyWith({
    String? sourceId,
    String? endpointId,
    bool clearSource = false,
    bool clearEndpoint = false,
    List<String>? includeKeywords,
    List<String>? excludeKeywords,
    KeywordMode? keywordMode,
    List<String>? includePatterns,
    List<String>? excludePatterns,
    List<String>? contentTypes,
    String? language,
    int? timeWindowHours,
    DateTime? customSince,
    DateTime? customUntil,
    double? minRelevance,
    int? priority,
    bool? enabled,
  }) => CollectionPolicy(
    policyId: policyId,
    subscriptionId: subscriptionId,
    sourceId: clearSource ? null : (sourceId ?? this.sourceId),
    endpointId: clearEndpoint ? null : (endpointId ?? this.endpointId),
    includeKeywords: includeKeywords ?? this.includeKeywords,
    excludeKeywords: excludeKeywords ?? this.excludeKeywords,
    keywordMode: keywordMode ?? this.keywordMode,
    includePatterns: includePatterns ?? this.includePatterns,
    excludePatterns: excludePatterns ?? this.excludePatterns,
    contentTypes: contentTypes ?? this.contentTypes,
    language: language ?? this.language,
    timeWindowHours: timeWindowHours ?? this.timeWindowHours,
    customSince: customSince ?? this.customSince,
    customUntil: customUntil ?? this.customUntil,
    minRelevance: minRelevance ?? this.minRelevance,
    priority: priority ?? this.priority,
    enabled: enabled ?? this.enabled,
    createdAt: createdAt,
    updatedAt: DateTime.now().toUtc(),
  );

  /// 校验全部正则，非法表达式立即报错，不让坏规则进入采集流程。
  void validate() {
    for (final pattern in [...includePatterns, ...excludePatterns]) {
      try {
        RegExp(pattern, caseSensitive: false);
      } catch (e) {
        throw FormatException('正则表达式「$pattern」不合法：$e');
      }
    }
    if (timeWindowHours != null && timeWindowHours! <= 0) {
      throw const FormatException('时间窗口必须大于 0 小时');
    }
    if (customSince != null &&
        customUntil != null &&
        customUntil!.isBefore(customSince!)) {
      throw const FormatException('自定义时间范围的结束时间不能早于开始时间');
    }
  }

  Map<String, Object?> toMap() => {
    'policy_id': policyId,
    'subscription_id': subscriptionId,
    'source_id': sourceId,
    'endpoint_id': endpointId,
    'include_keywords': jsonEncode(includeKeywords),
    'exclude_keywords': jsonEncode(excludeKeywords),
    'keyword_mode': keywordMode.value,
    'include_patterns': jsonEncode(includePatterns),
    'exclude_patterns': jsonEncode(excludePatterns),
    'content_types': jsonEncode(contentTypes),
    'language': language,
    'time_window_hours': timeWindowHours,
    'custom_since': customSince?.toIso8601String(),
    'custom_until': customUntil?.toIso8601String(),
    'min_relevance': minRelevance,
    'priority': priority,
    'enabled': enabled ? 1 : 0,
    'created_at': createdAt.toIso8601String(),
    'updated_at': updatedAt.toIso8601String(),
  };

  factory CollectionPolicy.fromMap(Map<String, Object?> map) =>
      CollectionPolicy(
        policyId: map['policy_id'] as String,
        subscriptionId: map['subscription_id'] as String,
        sourceId: map['source_id'] as String?,
        endpointId: map['endpoint_id'] as String?,
        includeKeywords: _decodeList(map['include_keywords']),
        excludeKeywords: _decodeList(map['exclude_keywords']),
        keywordMode: KeywordMode.from(map['keyword_mode'] as String?),
        includePatterns: _decodeList(map['include_patterns']),
        excludePatterns: _decodeList(map['exclude_patterns']),
        contentTypes: _decodeList(map['content_types']),
        language: map['language'] as String?,
        timeWindowHours: map['time_window_hours'] as int?,
        customSince: DateTime.tryParse(map['custom_since'] as String? ?? ''),
        customUntil: DateTime.tryParse(map['custom_until'] as String? ?? ''),
        minRelevance: (map['min_relevance'] as num?)?.toDouble() ?? 0,
        priority: map['priority'] as int? ?? 0,
        enabled: (map['enabled'] as int? ?? 1) == 1,
        createdAt: DateTime.parse(map['created_at'] as String),
        updatedAt: DateTime.parse(map['updated_at'] as String),
      );

  static List<String> _decodeList(Object? raw) {
    if (raw == null) return const [];
    if (raw is List) return raw.map((e) => e.toString()).toList();
    try {
      final decoded = jsonDecode(raw as String);
      if (decoded is List) return decoded.map((e) => e.toString()).toList();
    } catch (_) {}
    return const [];
  }
}

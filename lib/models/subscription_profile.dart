import 'dart:convert';

/// 订阅方案：独立命名、启停、来源关联与调度配置，可被多个方案复用来源。
///
/// `collectionPolicyIds` / `resourceBudgetId` / `editorialTemplateId`
/// 是 P3 起持久化的方案级引用；具体规则与预算仍分别由各自 Repository 管理。
class SubscriptionProfile {
  const SubscriptionProfile({
    required this.subscriptionId,
    required this.name,
    required this.createdAt,
    required this.updatedAt,
    this.description = '',
    this.enabled = true,
    this.schedule = 'manual',
    this.collectionPolicyIds = const [],
    this.resourceBudgetId,
    this.editorialTemplateId,
    this.configVersion = 1,
  });

  final String subscriptionId;
  final String name;
  final String description;
  final bool enabled;

  /// 方案主调度摘要：manual / daily / weekly；详细调度在 subscription_schedules。
  final String schedule;
  final List<String> collectionPolicyIds;
  final String? resourceBudgetId;
  final String? editorialTemplateId;
  final int configVersion;
  final DateTime createdAt;
  final DateTime updatedAt;

  SubscriptionProfile copyWith({
    String? name,
    String? description,
    bool? enabled,
    String? schedule,
    List<String>? collectionPolicyIds,
    String? resourceBudgetId,
    String? editorialTemplateId,
    DateTime? updatedAt,
  }) => SubscriptionProfile(
    subscriptionId: subscriptionId,
    name: name ?? this.name,
    description: description ?? this.description,
    enabled: enabled ?? this.enabled,
    schedule: schedule ?? this.schedule,
    collectionPolicyIds: collectionPolicyIds ?? this.collectionPolicyIds,
    resourceBudgetId: resourceBudgetId ?? this.resourceBudgetId,
    editorialTemplateId: editorialTemplateId ?? this.editorialTemplateId,
    configVersion: configVersion + 1,
    createdAt: createdAt,
    updatedAt: updatedAt ?? DateTime.now(),
  );

  Map<String, Object?> toMap() => {
    'subscription_id': subscriptionId,
    'name': name,
    'description': description,
    'enabled': enabled ? 1 : 0,
    'schedule': schedule,
    'collection_policy_ids': jsonEncode(collectionPolicyIds),
    'resource_budget_id': resourceBudgetId,
    'editorial_template_id': editorialTemplateId,
    'config_version': configVersion,
    'created_at': createdAt.toIso8601String(),
    'updated_at': updatedAt.toIso8601String(),
  };

  factory SubscriptionProfile.fromMap(Map<String, Object?> map) =>
      SubscriptionProfile(
        subscriptionId: map['subscription_id'] as String,
        name: map['name'] as String,
        description: map['description'] as String? ?? '',
        enabled: (map['enabled'] as int? ?? 1) == 1,
        schedule: map['schedule'] as String? ?? 'manual',
        collectionPolicyIds: _decodeIds(map['collection_policy_ids']),
        resourceBudgetId: map['resource_budget_id'] as String?,
        editorialTemplateId: map['editorial_template_id'] as String?,
        configVersion: map['config_version'] as int? ?? 1,
        createdAt: DateTime.parse(map['created_at'] as String),
        updatedAt: DateTime.parse(map['updated_at'] as String),
      );

  static List<String> _decodeIds(Object? raw) {
    if (raw is! String || raw.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return [
          for (final item in decoded)
            if (item is String && item.trim().isNotEmpty) item,
        ];
      }
    } on FormatException {
      // 旧数据或损坏字段按空引用处理，不阻断订阅加载。
    }
    return const [];
  }
}

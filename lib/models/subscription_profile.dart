/// P0 订阅方案：独立命名、启停和来源关联，可被多个方案复用。
///
/// 采集规则、资源预算和编译模板属于后续阶段，本阶段不创建空配置占位。
class SubscriptionProfile {
  const SubscriptionProfile({
    required this.subscriptionId,
    required this.name,
    required this.createdAt,
    required this.updatedAt,
    this.description = '',
    this.enabled = true,
    this.schedule = 'manual',
    this.configVersion = 1,
  });

  final String subscriptionId;
  final String name;
  final String description;
  final bool enabled;

  /// P0 仅支持手动执行；daily / weekly 由后续调度阶段实现。
  final String schedule;
  final int configVersion;
  final DateTime createdAt;
  final DateTime updatedAt;

  SubscriptionProfile copyWith({
    String? name,
    String? description,
    bool? enabled,
    DateTime? updatedAt,
  }) => SubscriptionProfile(
    subscriptionId: subscriptionId,
    name: name ?? this.name,
    description: description ?? this.description,
    enabled: enabled ?? this.enabled,
    schedule: schedule,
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
        configVersion: map['config_version'] as int? ?? 1,
        createdAt: DateTime.parse(map['created_at'] as String),
        updatedAt: DateTime.parse(map['updated_at'] as String),
      );
}

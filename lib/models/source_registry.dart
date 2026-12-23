import 'source_endpoint.dart';

/// 用户自定义信息源。与域名安全白名单完全独立。
class SourceRegistry {
  const SourceRegistry({
    required this.sourceId,
    required this.name,
    required this.baseDomain,
    required this.sourceType,
    required this.createdAt,
    required this.updatedAt,
    this.description = '',
    this.enabled = true,
  });

  final String sourceId;
  final String name;
  final String baseDomain;
  final String description;
  final String sourceType;
  final bool enabled;
  final DateTime createdAt;
  final DateTime updatedAt;

  SourceRegistry copyWith({
    String? name,
    String? baseDomain,
    String? description,
    String? sourceType,
    bool? enabled,
    DateTime? updatedAt,
  }) => SourceRegistry(
    sourceId: sourceId,
    name: name ?? this.name,
    baseDomain: baseDomain ?? this.baseDomain,
    description: description ?? this.description,
    sourceType: sourceType ?? this.sourceType,
    enabled: enabled ?? this.enabled,
    createdAt: createdAt,
    updatedAt: updatedAt ?? DateTime.now(),
  );

  Map<String, Object?> toMap() => {
    'source_id': sourceId,
    'name': name,
    'base_domain': baseDomain,
    'description': description,
    'source_type': sourceType,
    'enabled': enabled ? 1 : 0,
    'created_at': createdAt.toIso8601String(),
    'updated_at': updatedAt.toIso8601String(),
  };

  factory SourceRegistry.fromMap(Map<String, Object?> map) => SourceRegistry(
    sourceId: map['source_id'] as String,
    name: map['name'] as String,
    baseDomain: map['base_domain'] as String,
    description: map['description'] as String? ?? '',
    sourceType: map['source_type'] as String,
    enabled: (map['enabled'] as int? ?? 1) == 1,
    createdAt: DateTime.parse(map['created_at'] as String),
    updatedAt: DateTime.parse(map['updated_at'] as String),
  );
}

/// 来源与入口的聚合读取结果，不建立重复的入口副本。
class SourceWithEndpoints {
  const SourceWithEndpoints(this.source, this.endpoints);

  final SourceRegistry source;
  final List<SourceEndpoint> endpoints;

  int get enabledEndpointCount =>
      endpoints.where((endpoint) => endpoint.enabled).length;
}

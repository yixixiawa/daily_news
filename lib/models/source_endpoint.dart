/// 信息源的独立采集入口。一个来源可包含多个入口。
class SourceEndpoint {
  const SourceEndpoint({
    required this.endpointId,
    required this.sourceId,
    required this.endpointUrl,
    required this.endpointType,
    this.parserType = 'auto',
    this.enabled = true,
    this.lastCheckedAt,
    this.lastSuccessAt,
    this.lastError,
  });

  final String endpointId;
  final String sourceId;
  final String endpointUrl;

  /// rss / atom / webpage / sitemap
  final String endpointType;

  /// auto / feed / html / sitemap，仅保存解析配置，实际解析属于后续采集阶段。
  final String parserType;
  final bool enabled;
  final DateTime? lastCheckedAt;
  final DateTime? lastSuccessAt;
  final String? lastError;

  SourceEndpoint copyWith({
    String? endpointUrl,
    String? endpointType,
    String? parserType,
    bool? enabled,
    DateTime? lastCheckedAt,
    DateTime? lastSuccessAt,
    String? lastError,
    bool clearError = false,
  }) => SourceEndpoint(
    endpointId: endpointId,
    sourceId: sourceId,
    endpointUrl: endpointUrl ?? this.endpointUrl,
    endpointType: endpointType ?? this.endpointType,
    parserType: parserType ?? this.parserType,
    enabled: enabled ?? this.enabled,
    lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
    lastSuccessAt: lastSuccessAt ?? this.lastSuccessAt,
    lastError: clearError ? null : (lastError ?? this.lastError),
  );

  Map<String, Object?> toMap() => {
    'endpoint_id': endpointId,
    'source_id': sourceId,
    'endpoint_url': endpointUrl,
    'endpoint_type': endpointType,
    'parser_type': parserType,
    'enabled': enabled ? 1 : 0,
    'last_checked_at': lastCheckedAt?.toIso8601String(),
    'last_success_at': lastSuccessAt?.toIso8601String(),
    'last_error': lastError,
  };

  factory SourceEndpoint.fromMap(Map<String, Object?> map) => SourceEndpoint(
    endpointId: map['endpoint_id'] as String,
    sourceId: map['source_id'] as String,
    endpointUrl: map['endpoint_url'] as String,
    endpointType: map['endpoint_type'] as String,
    parserType: map['parser_type'] as String? ?? 'auto',
    enabled: (map['enabled'] as int? ?? 1) == 1,
    lastCheckedAt: _date(map['last_checked_at']),
    lastSuccessAt: _date(map['last_success_at']),
    lastError: map['last_error'] as String?,
  );

  static DateTime? _date(Object? value) =>
      value == null ? null : DateTime.parse(value as String);
}

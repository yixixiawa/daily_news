import 'dart:convert';

/// P8 Agent 运行配置（§7.2 B）。
/// 第一版使用内置常量 + 本地偏好持久化，不引入过早数据库化；
/// 所有可变上限均受硬性安全上限约束，用户设置不能绕过。
class AgentConfig {
  const AgentConfig({
    this.enabledAngleIndices = const [0, 1, 2, 3, 4],
    this.enabledProviderIds = const [],
    this.maxRequestsPerWorker = 5,
    this.maxConcurrentWorkers = 3,
    this.maxWorkers = 5,
    this.maxCostUnits = 25,
    this.retryMaxAttempts = 2,
    this.workerTimeoutMs = 15000,
    this.batchTimeoutSeconds = 180,
  });

  static const hardMaxRequestsPerWorker = 5;
  static const hardMaxConcurrentWorkers = 3;
  static const hardMaxWorkers = 5;
  static const hardMaxCostUnits = 25;
  static const hardMaxRetryAttempts = 2;
  static const hardMaxWorkerTimeoutMs = 30000;
  static const hardMaxBatchTimeoutSeconds = 300;
  static const angleCount = 5;

  /// 启用的搜索角度下标（对应 AgentPlanBuilder.defaultAngles）。
  final List<int> enabledAngleIndices;

  /// 空列表表示启用注册表中所有已启用的供应商。
  final List<String> enabledProviderIds;
  final int maxRequestsPerWorker;
  final int maxConcurrentWorkers;
  final int maxWorkers;
  final int maxCostUnits;
  final int retryMaxAttempts;
  final int workerTimeoutMs;
  final int batchTimeoutSeconds;

  static const defaults = AgentConfig();

  AgentConfig copyWith({
    List<int>? enabledAngleIndices,
    List<String>? enabledProviderIds,
    int? maxRequestsPerWorker,
    int? maxConcurrentWorkers,
    int? maxWorkers,
    int? maxCostUnits,
    int? retryMaxAttempts,
    int? workerTimeoutMs,
    int? batchTimeoutSeconds,
  }) =>
      AgentConfig(
        enabledAngleIndices: enabledAngleIndices ?? this.enabledAngleIndices,
        enabledProviderIds: enabledProviderIds ?? this.enabledProviderIds,
        maxRequestsPerWorker: maxRequestsPerWorker ?? this.maxRequestsPerWorker,
        maxConcurrentWorkers: maxConcurrentWorkers ?? this.maxConcurrentWorkers,
        maxWorkers: maxWorkers ?? this.maxWorkers,
        maxCostUnits: maxCostUnits ?? this.maxCostUnits,
        retryMaxAttempts: retryMaxAttempts ?? this.retryMaxAttempts,
        workerTimeoutMs: workerTimeoutMs ?? this.workerTimeoutMs,
        batchTimeoutSeconds: batchTimeoutSeconds ?? this.batchTimeoutSeconds,
      );

  /// 强制夹取到硬上限，返回规范化配置。
  AgentConfig normalize() => AgentConfig(
        enabledAngleIndices: enabledAngleIndices
            .where((i) => i >= 0 && i < angleCount)
            .toSet()
            .toList()
          ..sort(),
        enabledProviderIds: enabledProviderIds.toSet().toList(),
        maxRequestsPerWorker:
            maxRequestsPerWorker.clamp(1, hardMaxRequestsPerWorker),
        maxConcurrentWorkers:
            maxConcurrentWorkers.clamp(1, hardMaxConcurrentWorkers),
        maxWorkers: maxWorkers.clamp(1, hardMaxWorkers),
        maxCostUnits: maxCostUnits.clamp(1, hardMaxCostUnits),
        retryMaxAttempts: retryMaxAttempts.clamp(1, hardMaxRetryAttempts),
        workerTimeoutMs: workerTimeoutMs.clamp(1000, hardMaxWorkerTimeoutMs),
        batchTimeoutSeconds:
            batchTimeoutSeconds.clamp(10, hardMaxBatchTimeoutSeconds),
      );

  String toJson() => jsonEncode({
        'enabledAngleIndices': enabledAngleIndices,
        'enabledProviderIds': enabledProviderIds,
        'maxRequestsPerWorker': maxRequestsPerWorker,
        'maxConcurrentWorkers': maxConcurrentWorkers,
        'maxWorkers': maxWorkers,
        'maxCostUnits': maxCostUnits,
        'retryMaxAttempts': retryMaxAttempts,
        'workerTimeoutMs': workerTimeoutMs,
        'batchTimeoutSeconds': batchTimeoutSeconds,
      });

  factory AgentConfig.fromJson(String raw) {
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      return AgentConfig(
        enabledAngleIndices: (map['enabledAngleIndices'] as List?)
                ?.map((e) => (e as num).toInt())
                .toList() ??
            const [0, 1, 2, 3, 4],
        enabledProviderIds: (map['enabledProviderIds'] as List?)
                ?.map((e) => e.toString())
                .toList() ??
            const [],
        maxRequestsPerWorker:
            (map['maxRequestsPerWorker'] as num?)?.toInt() ?? 5,
        maxConcurrentWorkers:
            (map['maxConcurrentWorkers'] as num?)?.toInt() ?? 3,
        maxWorkers: (map['maxWorkers'] as num?)?.toInt() ?? 5,
        maxCostUnits: (map['maxCostUnits'] as num?)?.toInt() ?? 25,
        retryMaxAttempts: (map['retryMaxAttempts'] as num?)?.toInt() ?? 2,
        workerTimeoutMs: (map['workerTimeoutMs'] as num?)?.toInt() ?? 15000,
        batchTimeoutSeconds:
            (map['batchTimeoutSeconds'] as num?)?.toInt() ?? 180,
      ).normalize();
    } catch (_) {
      return defaults;
    }
  }
}

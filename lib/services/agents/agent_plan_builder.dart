import '../../models/agent/agent_models.dart';

/// 搜索计划拆分器（§5.4 / §5.6）。
///
/// 按主题、分类与角度生成差异化的 Worker 子任务；拆分总量不超过批次最大候选数，
/// 硬性安全上限不能被用户设置绕过（最多 5 Worker、单 Worker ≤ 10、批次 ≤ 30）。
class AgentPlanBuilder {
  const AgentPlanBuilder({
    this.hardMaxWorkers = 5,
    this.hardMaxPerWorker = 10,
    this.hardMaxResults = 30,
    this.enabledAngles = defaultAngles,
  });

  final int hardMaxWorkers;
  final int hardMaxPerWorker;
  final int hardMaxResults;

  /// 启用的搜索角度模板；为空时回退到内置角度。
  final List<String> enabledAngles;

  static const List<String> defaultAngles = [
    '技术进展 模型 发布',
    '企业动态 融资 合作',
    '产品发布 开源 工具',
    '政策 产业 国际',
    '最新报道',
  ];

  List<AgentTaskPlan> build(
    String query, {
    SearchScope scope = const SearchScope(),
  }) {
    final topic = query.trim();
    if (topic.isEmpty) return const [];
    final workerCap = scope.maxWorkers.clamp(1, hardMaxWorkers);
    final resultCap = scope.maxResults.clamp(1, hardMaxResults);
    final angleTemplates =
        enabledAngles.isEmpty ? defaultAngles : enabledAngles;
    final angles = <String>[
      for (final c in scope.categories) '$topic $c 最新',
      ...angleTemplates.map((a) => '$topic $a'),
    ];
    final plans = <AgentTaskPlan>[];
    // 将总候选预算均匀分给各角度 Worker，避免首个 Worker 吃光配额导致其余空转，
    // 同时保证总候选数不超过 resultCap 与单 Worker 硬上限。
    final perWorkerCap = (resultCap / workerCap).ceil().clamp(1, hardMaxPerWorker);
    var remaining = resultCap;
    for (var i = 0;
        i < workerCap && remaining > 0 && i < angles.length;
        i++) {
      final limit = remaining < perWorkerCap ? remaining : perWorkerCap;
      plans.add(
        AgentTaskPlan(
          workerKey: 'w${i + 1}',
          query: angles[i],
          resultLimit: limit,
          label: '搜索角度 ${i + 1}',
        ),
      );
      remaining -= limit;
    }
    return plans;
  }
}

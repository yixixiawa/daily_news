import '../core/ids.dart';

/// 超限策略：stop 立即停止；truncate 保留优先级最高内容；warn 仅提示。
/// 安全限制与硬性预算不能通过 warn 绕过。
enum BudgetOverflowPolicy {
  stop('stop'),
  truncate('truncate'),
  warn('warn');

  const BudgetOverflowPolicy(this.value);
  final String value;

  static BudgetOverflowPolicy from(String? value) => switch (value) {
    'truncate' => BudgetOverflowPolicy.truncate,
    'warn' => BudgetOverflowPolicy.warn,
    _ => BudgetOverflowPolicy.stop,
  };
}

/// 资源预算：采集数量、Token 消耗与最终输出是三个独立维度。
class ResourceBudget {
  ResourceBudget({
    String? budgetId,
    required this.name,
    this.subscriptionId,
    this.perEndpointMaxArticles = 20,
    this.perEndpointDailyMaxArticles = 100,
    this.perSourceDailyMaxArticles = 100,
    this.maxRequestsPerSource = 10,
    this.sourceRequestIntervalSeconds = 1,
    this.maxArticlesPerJob = 50,
    this.maxArticlesPerDay = 300,
    this.maxRequestsPerJob = 30,
    this.maxConcurrency = 2,
    this.maxArticleBytes = 1024 * 1024,
    this.maxDownloadBytesPerJob = 4 * 1024 * 1024,
    this.maxInputTokens = 16000,
    this.maxOutputTokens = 2000,
    this.maxDailyTokens = 80000,
    this.maxDailyAiCalls = 20,
    this.dailyCostBudget,
    this.maxOutputItems = 15,
    this.maxItemsPerCategory = 5,
    this.maxItemsPerSource = 5,
    this.minRelevance = 0,
    this.mergeDuplicateEvents = true,
    this.overLimitPolicy = BudgetOverflowPolicy.stop,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) : budgetId = budgetId ?? newLocalId('bud'),
       createdAt = createdAt ?? DateTime.now().toUtc(),
       updatedAt = updatedAt ?? DateTime.now().toUtc();

  final String budgetId;
  final String name;
  final String? subscriptionId;

  // A. 单来源限制
  final int perEndpointMaxArticles;

  /// 每个 Endpoint 每日最大文章数
  final int perEndpointDailyMaxArticles;
  final int perSourceDailyMaxArticles;
  final int maxRequestsPerSource;
  final int sourceRequestIntervalSeconds;

  // B. 全局采集限制
  final int maxArticlesPerJob;
  final int maxArticlesPerDay;
  final int maxRequestsPerJob;
  final int maxConcurrency;
  final int maxArticleBytes;
  final int maxDownloadBytesPerJob;

  // C. AI 编译限制
  final int maxInputTokens;
  final int maxOutputTokens;
  final int maxDailyTokens;
  final int maxDailyAiCalls;
  final double? dailyCostBudget;

  // D. 最终日报限制（不得当成采集上限）
  final int maxOutputItems;
  final int maxItemsPerCategory;
  final int maxItemsPerSource;
  final double minRelevance;
  final bool mergeDuplicateEvents;

  final BudgetOverflowPolicy overLimitPolicy;
  final DateTime createdAt;
  final DateTime updatedAt;

  ResourceBudget copyWith({
    String? name,
    int? perEndpointMaxArticles,
    int? perEndpointDailyMaxArticles,
    int? perSourceDailyMaxArticles,
    int? maxRequestsPerSource,
    int? sourceRequestIntervalSeconds,
    int? maxArticlesPerJob,
    int? maxArticlesPerDay,
    int? maxRequestsPerJob,
    int? maxConcurrency,
    int? maxArticleBytes,
    int? maxDownloadBytesPerJob,
    int? maxInputTokens,
    int? maxOutputTokens,
    int? maxDailyTokens,
    int? maxDailyAiCalls,
    double? dailyCostBudget,
    int? maxOutputItems,
    int? maxItemsPerCategory,
    int? maxItemsPerSource,
    double? minRelevance,
    bool? mergeDuplicateEvents,
    BudgetOverflowPolicy? overLimitPolicy,
  }) => ResourceBudget(
    budgetId: budgetId,
    name: name ?? this.name,
    subscriptionId: subscriptionId,
    perEndpointMaxArticles:
        perEndpointMaxArticles ?? this.perEndpointMaxArticles,
    perEndpointDailyMaxArticles:
        perEndpointDailyMaxArticles ?? this.perEndpointDailyMaxArticles,
    perSourceDailyMaxArticles:
        perSourceDailyMaxArticles ?? this.perSourceDailyMaxArticles,
    maxRequestsPerSource: maxRequestsPerSource ?? this.maxRequestsPerSource,
    sourceRequestIntervalSeconds:
        sourceRequestIntervalSeconds ?? this.sourceRequestIntervalSeconds,
    maxArticlesPerJob: maxArticlesPerJob ?? this.maxArticlesPerJob,
    maxArticlesPerDay: maxArticlesPerDay ?? this.maxArticlesPerDay,
    maxRequestsPerJob: maxRequestsPerJob ?? this.maxRequestsPerJob,
    maxConcurrency: maxConcurrency ?? this.maxConcurrency,
    maxArticleBytes: maxArticleBytes ?? this.maxArticleBytes,
    maxDownloadBytesPerJob:
        maxDownloadBytesPerJob ?? this.maxDownloadBytesPerJob,
    maxInputTokens: maxInputTokens ?? this.maxInputTokens,
    maxOutputTokens: maxOutputTokens ?? this.maxOutputTokens,
    maxDailyTokens: maxDailyTokens ?? this.maxDailyTokens,
    maxDailyAiCalls: maxDailyAiCalls ?? this.maxDailyAiCalls,
    dailyCostBudget: dailyCostBudget ?? this.dailyCostBudget,
    maxOutputItems: maxOutputItems ?? this.maxOutputItems,
    maxItemsPerCategory: maxItemsPerCategory ?? this.maxItemsPerCategory,
    maxItemsPerSource: maxItemsPerSource ?? this.maxItemsPerSource,
    minRelevance: minRelevance ?? this.minRelevance,
    mergeDuplicateEvents: mergeDuplicateEvents ?? this.mergeDuplicateEvents,
    overLimitPolicy: overLimitPolicy ?? this.overLimitPolicy,
    createdAt: createdAt,
    updatedAt: DateTime.now().toUtc(),
  );

  /// 校验预算数值：所有数量/Token/字节与费用上限必须为非负数，
  /// 最大并发至少为 1，相关度阈值位于 0~1。
  void validate() {
    final nonNegative = <String, num>{
      '每个入口每次最大文章数': perEndpointMaxArticles,
      '每个入口每日最大文章数': perEndpointDailyMaxArticles,
      '单来源每日最大文章数': perSourceDailyMaxArticles,
      '单来源最大请求次数': maxRequestsPerSource,
      '单来源请求间隔': sourceRequestIntervalSeconds,
      '单次任务最大文章数': maxArticlesPerJob,
      '每日最大文章数': maxArticlesPerDay,
      '单次任务最大请求次数': maxRequestsPerJob,
      '最大并发数': maxConcurrency,
      '单篇正文最大字节数': maxArticleBytes,
      '单次任务最大下载字节数': maxDownloadBytesPerJob,
      '单次最大输入 Token': maxInputTokens,
      '单次最大输出 Token': maxOutputTokens,
      '每日最大 Token': maxDailyTokens,
      '每日 AI 调用次数': maxDailyAiCalls,
      '最多输出条数': maxOutputItems,
      '每分类最多条数': maxItemsPerCategory,
      '每来源最多展示条数': maxItemsPerSource,
    };
    for (final entry in nonNegative.entries) {
      if (entry.value < 0) {
        throw FormatException('资源预算「${entry.key}」不能为负数');
      }
    }
    if (maxConcurrency < 1) {
      throw const FormatException('最大并发数必须大于 0');
    }
    if (dailyCostBudget != null && dailyCostBudget! < 0) {
      throw const FormatException('每日费用预算不能为负数');
    }
    if (minRelevance < 0 || minRelevance > 1) {
      throw const FormatException('最低相关度必须在 0 到 1 之间');
    }
  }

  /// 创建任务前生成的预算快照；用户后续修改预算不会篡改历史任务。
  BudgetSnapshot snapshot() => BudgetSnapshot(
    budgetId: budgetId,
    perEndpointMaxArticles: perEndpointMaxArticles,
    perEndpointDailyMaxArticles: perEndpointDailyMaxArticles,
    perSourceDailyMaxArticles: perSourceDailyMaxArticles,
    maxRequestsPerSource: maxRequestsPerSource,
    sourceRequestIntervalSeconds: sourceRequestIntervalSeconds,
    maxArticlesPerJob: maxArticlesPerJob,
    maxArticlesPerDay: maxArticlesPerDay,
    maxRequestsPerJob: maxRequestsPerJob,
    maxConcurrency: maxConcurrency,
    maxArticleBytes: maxArticleBytes,
    maxDownloadBytesPerJob: maxDownloadBytesPerJob,
    maxInputTokens: maxInputTokens,
    maxOutputTokens: maxOutputTokens,
    maxDailyTokens: maxDailyTokens,
    maxDailyAiCalls: maxDailyAiCalls,
    dailyCostBudget: dailyCostBudget,
    maxOutputItems: maxOutputItems,
    maxItemsPerCategory: maxItemsPerCategory,
    maxItemsPerSource: maxItemsPerSource,
    minRelevance: minRelevance,
    mergeDuplicateEvents: mergeDuplicateEvents,
    overLimitPolicy: overLimitPolicy,
    createdAt: DateTime.now().toUtc(),
  );

  Map<String, Object?> toMap() => {
    'budget_id': budgetId,
    'name': name,
    'subscription_id': subscriptionId,
    'per_endpoint_max_articles': perEndpointMaxArticles,
    'per_endpoint_daily_max_articles': perEndpointDailyMaxArticles,
    'per_source_daily_max_articles': perSourceDailyMaxArticles,
    'max_requests_per_source': maxRequestsPerSource,
    'source_request_interval_seconds': sourceRequestIntervalSeconds,
    'max_articles_per_job': maxArticlesPerJob,
    'max_articles_per_day': maxArticlesPerDay,
    'max_requests_per_job': maxRequestsPerJob,
    'max_concurrency': maxConcurrency,
    'max_article_bytes': maxArticleBytes,
    'max_download_bytes_per_job': maxDownloadBytesPerJob,
    'max_input_tokens': maxInputTokens,
    'max_output_tokens': maxOutputTokens,
    'max_daily_tokens': maxDailyTokens,
    'max_daily_ai_calls': maxDailyAiCalls,
    'daily_cost_budget': dailyCostBudget,
    'max_output_items': maxOutputItems,
    'max_items_per_category': maxItemsPerCategory,
    'max_items_per_source': maxItemsPerSource,
    'min_relevance': minRelevance,
    'merge_duplicate_events': mergeDuplicateEvents ? 1 : 0,
    'over_limit_policy': overLimitPolicy.value,
    'created_at': createdAt.toIso8601String(),
    'updated_at': updatedAt.toIso8601String(),
  };

  factory ResourceBudget.fromMap(Map<String, Object?> map) => ResourceBudget(
    budgetId: map['budget_id'] as String,
    name: map['name'] as String,
    subscriptionId: map['subscription_id'] as String?,
    perEndpointMaxArticles: map['per_endpoint_max_articles'] as int? ?? 20,
    perEndpointDailyMaxArticles:
        map['per_endpoint_daily_max_articles'] as int? ?? 100,
    perSourceDailyMaxArticles:
        map['per_source_daily_max_articles'] as int? ?? 100,
    maxRequestsPerSource: map['max_requests_per_source'] as int? ?? 10,
    sourceRequestIntervalSeconds:
        map['source_request_interval_seconds'] as int? ?? 1,
    maxArticlesPerJob: map['max_articles_per_job'] as int? ?? 50,
    maxArticlesPerDay: map['max_articles_per_day'] as int? ?? 300,
    maxRequestsPerJob: map['max_requests_per_job'] as int? ?? 30,
    maxConcurrency: map['max_concurrency'] as int? ?? 2,
    maxArticleBytes: map['max_article_bytes'] as int? ?? 1024 * 1024,
    maxDownloadBytesPerJob:
        map['max_download_bytes_per_job'] as int? ?? 4 * 1024 * 1024,
    maxInputTokens: map['max_input_tokens'] as int? ?? 16000,
    maxOutputTokens: map['max_output_tokens'] as int? ?? 2000,
    maxDailyTokens: map['max_daily_tokens'] as int? ?? 80000,
    maxDailyAiCalls: map['max_daily_ai_calls'] as int? ?? 20,
    dailyCostBudget: (map['daily_cost_budget'] as num?)?.toDouble(),
    maxOutputItems: map['max_output_items'] as int? ?? 15,
    maxItemsPerCategory: map['max_items_per_category'] as int? ?? 5,
    maxItemsPerSource: map['max_items_per_source'] as int? ?? 5,
    minRelevance: (map['min_relevance'] as num?)?.toDouble() ?? 0,
    mergeDuplicateEvents: (map['merge_duplicate_events'] as int? ?? 1) == 1,
    overLimitPolicy: BudgetOverflowPolicy.from(
      map['over_limit_policy'] as String?,
    ),
    createdAt: DateTime.parse(map['created_at'] as String),
    updatedAt: DateTime.parse(map['updated_at'] as String),
  );
}

/// 任务开始时的预算快照（历史任务不可被后续配置修改篡改）
class BudgetSnapshot {
  const BudgetSnapshot({
    required this.budgetId,
    required this.perEndpointMaxArticles,
    required this.perEndpointDailyMaxArticles,
    required this.perSourceDailyMaxArticles,
    required this.maxArticlesPerJob,
    required this.maxArticlesPerDay,
    required this.maxRequestsPerJob,
    required this.maxRequestsPerSource,
    required this.sourceRequestIntervalSeconds,
    required this.maxConcurrency,
    required this.maxDownloadBytesPerJob,
    required this.maxArticleBytes,
    required this.maxInputTokens,
    required this.maxOutputTokens,
    required this.maxDailyTokens,
    required this.maxDailyAiCalls,
    required this.dailyCostBudget,
    required this.maxOutputItems,
    required this.maxItemsPerCategory,
    required this.maxItemsPerSource,
    required this.minRelevance,
    required this.mergeDuplicateEvents,
    required this.overLimitPolicy,
    required this.createdAt,
  });

  final String budgetId;
  final int perEndpointMaxArticles;
  final int perEndpointDailyMaxArticles;
  final int perSourceDailyMaxArticles;
  final int maxArticlesPerJob;
  final int maxArticlesPerDay;
  final int maxRequestsPerJob;
  final int maxRequestsPerSource;
  final int sourceRequestIntervalSeconds;
  final int maxConcurrency;
  final int maxDownloadBytesPerJob;
  final int maxArticleBytes;
  final int maxInputTokens;
  final int maxOutputTokens;
  final int maxDailyTokens;
  final int maxDailyAiCalls;
  final double? dailyCostBudget;
  final int maxOutputItems;
  final int maxItemsPerCategory;
  final int maxItemsPerSource;
  final double minRelevance;
  final bool mergeDuplicateEvents;
  final BudgetOverflowPolicy overLimitPolicy;
  final DateTime createdAt;

  /// 批次预算快照 JSON 序列化（供 agent_task_batches.budget_snapshot_json 使用）。
  Map<String, Object?> toJson() => {
    'budgetId': budgetId,
    'maxArticlesPerJob': maxArticlesPerJob,
    'maxArticlesPerDay': maxArticlesPerDay,
    'maxRequestsPerJob': maxRequestsPerJob,
    'maxRequestsPerSource': maxRequestsPerSource,
    'maxDownloadBytesPerJob': maxDownloadBytesPerJob,
    'maxInputTokens': maxInputTokens,
    'maxOutputTokens': maxOutputTokens,
    'maxDailyTokens': maxDailyTokens,
    'maxDailyAiCalls': maxDailyAiCalls,
    'dailyCostBudget': dailyCostBudget,
    'overLimitPolicy': overLimitPolicy.value,
    'createdAt': createdAt.toUtc().toIso8601String(),
  };
}

/// 任务结束时的实际消耗与停止原因
class BudgetUsage {
  const BudgetUsage({
    this.articles = 0,
    this.requests = 0,
    this.bytes = 0,
    this.inputTokens = 0,
    this.outputTokens = 0,
    this.aiCalls = 0,
    this.cost = 0,
    this.stopReason,
    this.warnings = const [],
  });

  final int articles;
  final int requests;
  final int bytes;
  final int inputTokens;
  final int outputTokens;
  final int aiCalls;
  final double cost;
  final String? stopReason;
  final List<String> warnings;
}

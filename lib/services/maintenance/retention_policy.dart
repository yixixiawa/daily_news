/// 数据保留策略矩阵（P9.2 §4.7）
///
/// 区分「用户资产」与「可再生/审计数据」：
/// - 用户资产默认永不自动清理；
/// - 可再生数据按保留期限清理，但必须避开仍被日报、事件、收藏或其他用户资产引用的行；
/// - 预算与费用台账不与普通任务日志一起清理。
library;

/// 数据分类
enum DataCategory {
  /// 用户手工数据、订阅、分类偏好、收藏等
  userAsset,

  /// 可再生但有价值（原始文章与来源关联）
  renewableValuable,

  /// 可再生短期数据（Agent SearchCandidate）
  renewable,

  /// 运行审计（Worker 明细、任务记录）
  audit,

  /// 财务/审计台账
  financial,

  /// 结构化用户内容（事件聚合、合并/拆分审计）
  structuredUserContent,
}

/// 单表保留规则
class RetentionRule {
  const RetentionRule({
    required this.table,
    required this.category,
    required this.autoCleanupAllowed,
    this.defaultRetentionDays,
    required this.note,
  });

  final String table;
  final DataCategory category;
  final bool autoCleanupAllowed;
  final int? defaultRetentionDays;
  final String note;
}

/// 全库保留矩阵；新增表时必须归入某一类。
class RetentionPolicy {
  const RetentionPolicy._();

  static const List<RetentionRule> rules = [
    // 用户资产：不做自动清理
    RetentionRule(table: 'user_keywords', category: DataCategory.userAsset, autoCleanupAllowed: false, note: '用户关键词与权重'),
    RetentionRule(table: 'user_feedback', category: DataCategory.userAsset, autoCleanupAllowed: false, note: '用户对日报的反馈'),
    RetentionRule(table: 'domain_whitelist', category: DataCategory.userAsset, autoCleanupAllowed: false, note: '域名安全白名单'),
    RetentionRule(table: 'report_ratings', category: DataCategory.userAsset, autoCleanupAllowed: false, note: '日报评分'),
    RetentionRule(table: 'keyword_suggestions', category: DataCategory.userAsset, autoCleanupAllowed: false, note: '关键词推荐'),
    RetentionRule(table: 'source_registry', category: DataCategory.userAsset, autoCleanupAllowed: false, note: '用户配置的信息源'),
    RetentionRule(table: 'source_endpoints', category: DataCategory.userAsset, autoCleanupAllowed: false, note: '来源入口配置'),
    RetentionRule(table: 'subscription_profiles', category: DataCategory.userAsset, autoCleanupAllowed: false, note: '订阅方案'),
    RetentionRule(table: 'subscription_sources', category: DataCategory.userAsset, autoCleanupAllowed: false, note: '订阅与来源关联'),
    RetentionRule(table: 'collection_policies', category: DataCategory.userAsset, autoCleanupAllowed: false, note: '自定义采集规则'),
    RetentionRule(table: 'subscription_schedules', category: DataCategory.userAsset, autoCleanupAllowed: false, note: '独立调度配置'),
    RetentionRule(table: 'subscription_categories', category: DataCategory.userAsset, autoCleanupAllowed: false, note: '分类订阅关系'),
    RetentionRule(table: 'subscription_entities', category: DataCategory.userAsset, autoCleanupAllowed: false, note: '实体订阅关系'),
    RetentionRule(table: 'news_categories', category: DataCategory.userAsset, autoCleanupAllowed: false, note: '分类树与偏好'),
    RetentionRule(table: 'editorial_templates', category: DataCategory.userAsset, autoCleanupAllowed: false, note: 'AI 编译模板'),
    RetentionRule(table: 'daily_reports', category: DataCategory.userAsset, autoCleanupAllowed: false, defaultRetentionDays: 30, note: '日报与用户编辑内容，仅允许显式勾选且保护收藏/引用'),

    // 可再生但有价值：按策略清理过期正文，保护事件/日报/手工标记引用
    RetentionRule(table: 'raw_articles', category: DataCategory.renewableValuable, autoCleanupAllowed: true, defaultRetentionDays: 30, note: '原始文章正文，保护事件与日报引用'),
    RetentionRule(table: 'article_sources', category: DataCategory.renewableValuable, autoCleanupAllowed: false, note: '文章与来源关联，随文章级联'),
    RetentionRule(table: 'article_categories', category: DataCategory.renewableValuable, autoCleanupAllowed: false, note: '文章分类关联，手工分类受保护'),
    RetentionRule(table: 'article_quality_scores', category: DataCategory.renewableValuable, autoCleanupAllowed: false, note: '质量评分，随文章级联'),

    // 可再生短期数据
    RetentionRule(table: 'agent_search_results', category: DataCategory.renewable, autoCleanupAllowed: true, defaultRetentionDays: 30, note: 'Agent 候选结果，仅清理已采集的过期候选'),
    RetentionRule(table: 'report_response_cache', category: DataCategory.renewable, autoCleanupAllowed: true, defaultRetentionDays: 30, note: '日报生成响应缓存，按 LRU 上限维护'),

    // 审计数据
    RetentionRule(table: 'task_records', category: DataCategory.audit, autoCleanupAllowed: true, defaultRetentionDays: 30, note: '任务记录，排除在途任务'),
    RetentionRule(table: 'task_metrics', category: DataCategory.audit, autoCleanupAllowed: true, defaultRetentionDays: 30, note: '阶段耗时与字节指标'),
    RetentionRule(table: 'scheduled_task_runs', category: DataCategory.audit, autoCleanupAllowed: true, defaultRetentionDays: 30, note: '订阅调度运行明细'),
    RetentionRule(table: 'agent_task_batches', category: DataCategory.audit, autoCleanupAllowed: false, note: 'Agent 批次审计'),
    RetentionRule(table: 'agent_task_runs', category: DataCategory.audit, autoCleanupAllowed: false, note: 'Agent Worker 明细'),
    RetentionRule(table: 'editorial_runs', category: DataCategory.audit, autoCleanupAllowed: false, note: '编译可追溯记录'),

    // 财务/审计台账：不与普通任务日志一起清理
    RetentionRule(table: 'resource_budgets', category: DataCategory.financial, autoCleanupAllowed: false, note: '预算配置'),
    RetentionRule(table: 'budget_daily_usage', category: DataCategory.financial, autoCleanupAllowed: false, note: '每日费用与 Token 台账'),
    RetentionRule(table: 'budget_reservations', category: DataCategory.financial, autoCleanupAllowed: false, note: '预算预留台账'),

    // 结构化用户内容
    RetentionRule(table: 'news_events', category: DataCategory.structuredUserContent, autoCleanupAllowed: false, note: '事件聚合'),
    RetentionRule(table: 'event_articles', category: DataCategory.structuredUserContent, autoCleanupAllowed: false, note: '事件与文章关联'),
    RetentionRule(table: 'event_merge_audits', category: DataCategory.structuredUserContent, autoCleanupAllowed: false, note: '合并/拆分审计'),
  ];

  static Map<String, RetentionRule> get byTable => {
        for (final rule in rules) rule.table: rule,
      };

  static List<String> get userAssetTables => [
        for (final rule in rules)
          if (rule.category == DataCategory.userAsset) rule.table,
      ];

  /// 日报保护条件：收藏、反馈引用、编译记录引用或订阅关联的日报不清理。
  static const String protectedReportWhere =
      "is_favorite = 1 OR editorial_run_id IS NOT NULL "
      "OR subscription_id IS NOT NULL "
      "OR EXISTS (SELECT 1 FROM user_feedback uf WHERE uf.report_id = daily_reports.id) "
      "OR EXISTS (SELECT 1 FROM editorial_runs er WHERE er.report_id = daily_reports.id)";

  /// 文章保护条件：仍被事件、手工分类或日报正文/来源引用的文章不清理。
  ///
  /// Agent SearchCandidate 自身是可再生短期数据，其引用不构成文章保护，
  /// 否则会出现「必须先删候选才能清理过期文章」的循环依赖。
  static const String protectedArticleWhere =
      "EXISTS (SELECT 1 FROM event_articles ea WHERE ea.article_id = raw_articles.article_id) "
      "OR EXISTS (SELECT 1 FROM article_categories ac "
      "  WHERE ac.article_id = raw_articles.article_id AND ac.is_manual = 1) "
      "OR EXISTS (SELECT 1 FROM daily_reports dr "
      "  WHERE dr.sources LIKE '%' || raw_articles.canonical_url || '%' "
      "     OR dr.content LIKE '%' || raw_articles.canonical_url || '%')";

  /// 运行中或排队中的任务不算「已结束」，不得清理。
  static const String activeTaskStatuses = "('pending','queued','running')";
}

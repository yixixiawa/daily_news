/// 数据库版本迁移脚本（v1 → v9）
///
/// 独立成文件的原因：
/// 1. 便于运维在 `db/migrations.sql` 之外对照查看；
/// 2. **不依赖任何 Flutter 绑定**（纯字符串常量），因此可在纯 Dart
///    （sqflite_common_ffi）环境下直接回放验证迁移是否正确，
///    无需启动 Flutter 引擎 —— 数据层变更（新增列、建表）风险最高，
///    能离线验证可以显著降低"老用户升级后崩溃"的概率。
const Map<int, List<String>> kMigrations = {
  1: [
    '''
    CREATE TABLE user_keywords (
      id INTEGER PRIMARY KEY,
      keyword TEXT UNIQUE,
      weight INTEGER DEFAULT 0,
      created_at DATETIME
    )''',
    '''
    CREATE TABLE daily_reports (
      id INTEGER PRIMARY KEY,
      report_date TEXT UNIQUE,
      title TEXT,
      content TEXT,
      summary TEXT,
      sources TEXT,
      keywords TEXT,
      is_favorite INTEGER DEFAULT 0,
      created_at DATETIME
    )''',
    '''
    CREATE TABLE user_feedback (
      id INTEGER PRIMARY KEY,
      report_id INTEGER,
      keyword TEXT,
      feedback_type TEXT,
      created_at DATETIME,
      FOREIGN KEY (report_id) REFERENCES daily_reports(id)
    )''',
    '''
    CREATE TABLE domain_whitelist (
      id INTEGER PRIMARY KEY,
      domain_pattern TEXT,
      is_active INTEGER DEFAULT 1
    )''',
  ],
  // v2：个性化增强 —— 评分表、关键词推荐表、日报同步状态字段
  2: [
    '''
    ALTER TABLE daily_reports ADD COLUMN sync_status TEXT DEFAULT 'local'
    ''',
    '''
    CREATE TABLE report_ratings (
      id INTEGER PRIMARY KEY,
      report_id INTEGER NOT NULL,
      rating INTEGER NOT NULL CHECK (rating BETWEEN 1 AND 5),
      created_at DATETIME,
      FOREIGN KEY (report_id) REFERENCES daily_reports(id)
    )''',
    '''
    CREATE TABLE keyword_suggestions (
      id INTEGER PRIMARY KEY,
      keyword TEXT UNIQUE,
      reason TEXT,
      score REAL DEFAULT 0,
      created_at DATETIME
    )''',
  ],
  // v3：FTS5 全文索引。因 FTS5 需 SQLite 编译期支持且为中文使用 trigram 分词，
  // 不在静态迁移脚本中执行，而由 _setupFtsIfSupported() 在运行时探测并建表。
  // 此处保留空迁移，仅用于版本号递增与可读性。
  3: <String>[],
  // v4：智能缓存 —— 生成日报的解析结果按「输入签名(日期+关键词+模型)」缓存，
  // 相同输入秒出且省 Token；预加载也复用此表。缓存上限由 _pruneCache 控制。
  4: [
    '''
    CREATE TABLE report_response_cache (
      cache_key TEXT PRIMARY KEY,
      report_date TEXT,
      title TEXT,
      content TEXT,
      summary TEXT,
      sources TEXT,
      keywords TEXT,
      model TEXT,
      created_at DATETIME
    )''',
  ],
  // v5：域名白名单自动学习 —— 为规则补充「来源 / 状态 / 命中次数 / 可信度 /
  // 首次与最近出现时间」，让学习算法能基于统计信号决定放行与否，
  // 并让用户在「数据与安全」页审查每一条规则的来历。
  //
  // 注意：v1 的建表语句保持原样（不含这些列），新列一律由本迁移追加，
  // 否则全新安装时 onCreate 会依次执行 v1..v5，导致 duplicate column 崩溃。
  5: [
    '''ALTER TABLE domain_whitelist ADD COLUMN source TEXT NOT NULL DEFAULT 'builtin' ''',
    '''ALTER TABLE domain_whitelist ADD COLUMN status TEXT NOT NULL DEFAULT 'active' ''',
    '''ALTER TABLE domain_whitelist ADD COLUMN hit_count INTEGER NOT NULL DEFAULT 0''',
    '''ALTER TABLE domain_whitelist ADD COLUMN trust_score REAL NOT NULL DEFAULT 0''',
    '''ALTER TABLE domain_whitelist ADD COLUMN created_at DATETIME''',
    '''ALTER TABLE domain_whitelist ADD COLUMN last_seen_at DATETIME''',
  ],
  // v6（P0）：用户信息源、多入口与独立订阅方案。
  // 信息源注册表不是域名安全白名单；添加来源不会自动放行网络访问。
  // 已发布的 v1-v5 脚本保持原样，v5 用户仅追加执行本组迁移。
  6: [
    '''
    CREATE TABLE source_registry (
      source_id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      base_domain TEXT NOT NULL,
      description TEXT NOT NULL DEFAULT '',
      source_type TEXT NOT NULL CHECK (source_type IN ('rss','atom','webpage','sitemap','mixed')),
      enabled INTEGER NOT NULL DEFAULT 1,
      created_at DATETIME NOT NULL,
      updated_at DATETIME NOT NULL
    )''',
    '''CREATE INDEX idx_source_registry_domain ON source_registry(base_domain)''',
    '''
    CREATE TABLE source_endpoints (
      endpoint_id TEXT PRIMARY KEY,
      source_id TEXT NOT NULL,
      endpoint_url TEXT NOT NULL UNIQUE,
      endpoint_type TEXT NOT NULL CHECK (endpoint_type IN ('rss','atom','webpage','sitemap')),
      parser_type TEXT NOT NULL DEFAULT 'auto',
      enabled INTEGER NOT NULL DEFAULT 1,
      last_checked_at DATETIME,
      last_success_at DATETIME,
      last_error TEXT,
      FOREIGN KEY (source_id) REFERENCES source_registry(source_id) ON DELETE CASCADE
    )''',
    '''CREATE INDEX idx_source_endpoints_source ON source_endpoints(source_id)''',
    '''
    CREATE TABLE subscription_profiles (
      subscription_id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      description TEXT NOT NULL DEFAULT '',
      enabled INTEGER NOT NULL DEFAULT 1,
      schedule TEXT NOT NULL DEFAULT 'manual',
      config_version INTEGER NOT NULL DEFAULT 1,
      created_at DATETIME NOT NULL,
      updated_at DATETIME NOT NULL
    )''',
    '''
    CREATE TABLE subscription_sources (
      subscription_id TEXT NOT NULL,
      source_id TEXT NOT NULL,
      created_at DATETIME NOT NULL,
      PRIMARY KEY (subscription_id, source_id),
      FOREIGN KEY (subscription_id) REFERENCES subscription_profiles(subscription_id) ON DELETE CASCADE,
      FOREIGN KEY (source_id) REFERENCES source_registry(source_id) ON DELETE CASCADE
    )''',
    '''CREATE INDEX idx_subscription_sources_source ON subscription_sources(source_id)''',
  ],
  // v7（P1）：真实采集得到的原始文章与多来源关联。
  // 原始文章独立于日报存储；同一文章被多个信息源发现时只存一份正文，
  // 通过 article_sources 保留全部来源关系。删除来源不会删除共享文章。
  7: [
    '''
    CREATE TABLE raw_articles (
      article_id TEXT PRIMARY KEY,
      canonical_url TEXT NOT NULL,
      title TEXT NOT NULL,
      content TEXT NOT NULL DEFAULT '',
      summary TEXT NOT NULL DEFAULT '',
      author TEXT,
      published_at DATETIME,
      fetched_at DATETIME NOT NULL,
      content_hash TEXT NOT NULL UNIQUE,
      language TEXT,
      content_type TEXT NOT NULL DEFAULT 'article',
      extraction_status TEXT NOT NULL DEFAULT 'success'
        CHECK (extraction_status IN ('success','partial','failed')),
      extraction_error TEXT
    )''',
    '''CREATE INDEX idx_raw_articles_published ON raw_articles(published_at)''',
    '''CREATE INDEX idx_raw_articles_fetched ON raw_articles(fetched_at)''',
    '''
    CREATE TABLE article_sources (
      article_id TEXT NOT NULL,
      source_id TEXT NOT NULL,
      endpoint_id TEXT NOT NULL,
      original_url TEXT NOT NULL,
      first_seen_at DATETIME NOT NULL,
      last_seen_at DATETIME NOT NULL,
      PRIMARY KEY (article_id, source_id, endpoint_id),
      FOREIGN KEY (article_id) REFERENCES raw_articles(article_id) ON DELETE CASCADE,
      FOREIGN KEY (source_id) REFERENCES source_registry(source_id) ON DELETE CASCADE,
      FOREIGN KEY (endpoint_id) REFERENCES source_endpoints(endpoint_id) ON DELETE CASCADE
    )''',
    '''CREATE INDEX idx_article_sources_source ON article_sources(source_id)''',
    '''CREATE INDEX idx_article_sources_endpoint ON article_sources(endpoint_id)''',
  ],
  // v8（P2）：自定义采集规则、资源预算与每日消耗台账。
  // 采集量、Token 量与最终输出量是三个独立维度，分别受控。
  8: [
    '''
    CREATE TABLE collection_policies (
      policy_id TEXT PRIMARY KEY,
      subscription_id TEXT NOT NULL,
      source_id TEXT,
      endpoint_id TEXT,
      include_keywords TEXT NOT NULL DEFAULT '[]',
      exclude_keywords TEXT NOT NULL DEFAULT '[]',
      keyword_mode TEXT NOT NULL DEFAULT 'OR' CHECK (keyword_mode IN ('AND','OR')),
      include_patterns TEXT NOT NULL DEFAULT '[]',
      exclude_patterns TEXT NOT NULL DEFAULT '[]',
      content_types TEXT NOT NULL DEFAULT '[]',
      language TEXT,
      time_window_hours INTEGER,
      custom_since DATETIME,
      custom_until DATETIME,
      min_relevance REAL NOT NULL DEFAULT 0,
      priority INTEGER NOT NULL DEFAULT 0,
      enabled INTEGER NOT NULL DEFAULT 1,
      created_at DATETIME NOT NULL,
      updated_at DATETIME NOT NULL,
      FOREIGN KEY (subscription_id) REFERENCES subscription_profiles(subscription_id) ON DELETE CASCADE,
      FOREIGN KEY (source_id) REFERENCES source_registry(source_id) ON DELETE CASCADE,
      FOREIGN KEY (endpoint_id) REFERENCES source_endpoints(endpoint_id) ON DELETE CASCADE
    )''',
    '''CREATE INDEX idx_collection_policies_subscription ON collection_policies(subscription_id)''',
    '''
    CREATE TABLE resource_budgets (
      budget_id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      subscription_id TEXT UNIQUE,
      per_endpoint_max_articles INTEGER NOT NULL DEFAULT 20,
      per_endpoint_daily_max_articles INTEGER NOT NULL DEFAULT 100,
      per_source_daily_max_articles INTEGER NOT NULL DEFAULT 100,
      max_requests_per_source INTEGER NOT NULL DEFAULT 10,
      source_request_interval_seconds INTEGER NOT NULL DEFAULT 1,
      max_articles_per_job INTEGER NOT NULL DEFAULT 50,
      max_articles_per_day INTEGER NOT NULL DEFAULT 300,
      max_requests_per_job INTEGER NOT NULL DEFAULT 30,
      max_concurrency INTEGER NOT NULL DEFAULT 2,
      max_article_bytes INTEGER NOT NULL DEFAULT 1048576,
      max_download_bytes_per_job INTEGER NOT NULL DEFAULT 4194304,
      max_input_tokens INTEGER NOT NULL DEFAULT 16000,
      max_output_tokens INTEGER NOT NULL DEFAULT 2000,
      max_daily_tokens INTEGER NOT NULL DEFAULT 80000,
      max_daily_ai_calls INTEGER NOT NULL DEFAULT 20,
      daily_cost_budget REAL,
      max_output_items INTEGER NOT NULL DEFAULT 15,
      max_items_per_category INTEGER NOT NULL DEFAULT 5,
      max_items_per_source INTEGER NOT NULL DEFAULT 5,
      min_relevance REAL NOT NULL DEFAULT 0,
      merge_duplicate_events INTEGER NOT NULL DEFAULT 1,
      over_limit_policy TEXT NOT NULL DEFAULT 'stop' CHECK (over_limit_policy IN ('stop','truncate','warn')),
      created_at DATETIME NOT NULL,
      updated_at DATETIME NOT NULL,
      FOREIGN KEY (subscription_id) REFERENCES subscription_profiles(subscription_id) ON DELETE CASCADE
    )''',
    '''
    CREATE TABLE budget_daily_usage (
      budget_id TEXT NOT NULL,
      usage_date TEXT NOT NULL,
      source_id TEXT NOT NULL DEFAULT '',
      endpoint_id TEXT NOT NULL DEFAULT '',
      articles_collected INTEGER NOT NULL DEFAULT 0,
      requests_made INTEGER NOT NULL DEFAULT 0,
      ai_input_tokens INTEGER NOT NULL DEFAULT 0,
      ai_output_tokens INTEGER NOT NULL DEFAULT 0,
      ai_calls INTEGER NOT NULL DEFAULT 0,
      cost REAL NOT NULL DEFAULT 0,
      PRIMARY KEY (budget_id, usage_date, source_id, endpoint_id),
      FOREIGN KEY (budget_id) REFERENCES resource_budgets(budget_id) ON DELETE CASCADE
    )''',
    '''CREATE INDEX idx_budget_daily_usage_date ON budget_daily_usage(usage_date)''',
  ],
  // v9（P3）：订阅方案扩展字段、独立调度配置与任务执行记录。
  // 不修改已发布的 v1-v8 迁移；仅追加列与表。
  9: [
    '''ALTER TABLE subscription_profiles ADD COLUMN collection_policy_ids TEXT NOT NULL DEFAULT '[]' ''',
    '''ALTER TABLE subscription_profiles ADD COLUMN resource_budget_id TEXT''',
    '''ALTER TABLE subscription_profiles ADD COLUMN editorial_template_id TEXT''',
    // 老用户回填：已有规则与预算统一写入方案引用字段，避免升级后出现空引用。
    '''
    UPDATE subscription_profiles
    SET collection_policy_ids = (
      SELECT '["' || group_concat(cp.policy_id, '","') || '"]'
      FROM collection_policies cp
      WHERE cp.subscription_id = subscription_profiles.subscription_id
    )
    WHERE EXISTS (
      SELECT 1 FROM collection_policies cp
      WHERE cp.subscription_id = subscription_profiles.subscription_id
    )''',
    '''
    UPDATE subscription_profiles
    SET resource_budget_id = (
      SELECT rb.budget_id FROM resource_budgets rb
      WHERE rb.subscription_id = subscription_profiles.subscription_id
      ORDER BY rb.created_at ASC LIMIT 1
    )
    WHERE resource_budget_id IS NULL
      AND EXISTS (
        SELECT 1 FROM resource_budgets rb
        WHERE rb.subscription_id = subscription_profiles.subscription_id
      )''',
    '''
    CREATE TABLE subscription_schedules (
      schedule_id TEXT PRIMARY KEY,
      subscription_id TEXT NOT NULL,
      source_id TEXT,
      frequency TEXT NOT NULL DEFAULT 'manual'
        CHECK (frequency IN ('manual','daily','weekly')),
      minute_of_day INTEGER NOT NULL DEFAULT 480
        CHECK (minute_of_day BETWEEN 0 AND 1439),
      weekday INTEGER CHECK (weekday IS NULL OR (weekday BETWEEN 1 AND 7)),
      network_requirement TEXT NOT NULL DEFAULT 'any'
        CHECK (network_requirement IN ('any','wifi')),
      enabled INTEGER NOT NULL DEFAULT 1,
      created_at DATETIME NOT NULL,
      updated_at DATETIME NOT NULL,
      FOREIGN KEY (subscription_id) REFERENCES subscription_profiles(subscription_id) ON DELETE CASCADE,
      FOREIGN KEY (source_id) REFERENCES source_registry(source_id) ON DELETE CASCADE
    )''',
    // source_id 为 NULL 表示整个订阅；使用表达式唯一索引避免 NULL 绕过唯一约束。
    '''CREATE UNIQUE INDEX idx_subscription_schedules_scope
       ON subscription_schedules(subscription_id, IFNULL(source_id, ''))''',
    '''CREATE INDEX idx_subscription_schedules_subscription
       ON subscription_schedules(subscription_id)''',
    '''
    CREATE TABLE scheduled_task_runs (
      run_id TEXT PRIMARY KEY,
      schedule_id TEXT,
      subscription_id TEXT NOT NULL,
      source_id TEXT,
      trigger TEXT NOT NULL
        CHECK (trigger IN ('scheduled','retry','manual','manual_override')),
      scheduled_slot TEXT NOT NULL DEFAULT '',
      status TEXT NOT NULL
        CHECK (status IN ('running','completed','partial_success','failed',
          'cancelled','budget_exceeded','retry_pending','skipped')),
      attempts INTEGER NOT NULL DEFAULT 1,
      max_attempts INTEGER NOT NULL DEFAULT 2,
      started_at DATETIME NOT NULL,
      finished_at DATETIME,
      next_retry_at DATETIME,
      error TEXT,
      articles_inserted INTEGER NOT NULL DEFAULT 0,
      articles_updated INTEGER NOT NULL DEFAULT 0,
      articles_filtered INTEGER NOT NULL DEFAULT 0,
      requests_made INTEGER NOT NULL DEFAULT 0,
      FOREIGN KEY (schedule_id) REFERENCES subscription_schedules(schedule_id) ON DELETE CASCADE,
      FOREIGN KEY (subscription_id) REFERENCES subscription_profiles(subscription_id) ON DELETE CASCADE
    )''',
    // 同一调度计划在同一时间槽只允许一条记录（含手动覆盖占位），保证定时任务不重复执行。
    '''CREATE UNIQUE INDEX idx_scheduled_task_runs_slot
       ON scheduled_task_runs(schedule_id, scheduled_slot)
       WHERE scheduled_slot <> '' ''',
    '''CREATE INDEX idx_scheduled_task_runs_retry
       ON scheduled_task_runs(status, next_retry_at)''',
    '''CREATE INDEX idx_scheduled_task_runs_subscription
       ON scheduled_task_runs(subscription_id, started_at)''',
  ],
};

/// 当前数据库版本（与 [kMigrations] 的最大键保持一致）
const int kDbVersion = 9;

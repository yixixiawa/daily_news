/// 数据库版本迁移脚本（v1 → v10）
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
  // v10（P4）：AI 编译模板与编译运行记录。
  // 日报只保存最终结果；本次编译用了哪些原始文章、哪个模板、哪个模型、
  // 消耗多少 Token、哪些模型输出被拒绝，统一记录在 editorial_runs，
  // 通过 daily_reports.editorial_run_id 关联，保证每条内容可追溯。
  10: [
    '''
    CREATE TABLE editorial_templates (
      template_id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      description TEXT NOT NULL DEFAULT '',
      system_prompt TEXT NOT NULL DEFAULT '',
      output_schema TEXT NOT NULL DEFAULT '',
      max_output_items INTEGER NOT NULL DEFAULT 15,
      max_output_tokens INTEGER NOT NULL DEFAULT 2000,
      enabled INTEGER NOT NULL DEFAULT 1,
      is_builtin INTEGER NOT NULL DEFAULT 0,
      version INTEGER NOT NULL DEFAULT 1,
      created_at DATETIME NOT NULL,
      updated_at DATETIME NOT NULL
    )''',
    '''
    CREATE TABLE editorial_runs (
      run_id TEXT PRIMARY KEY,
      subscription_id TEXT,
      template_id TEXT NOT NULL,
      model TEXT NOT NULL DEFAULT '',
      cache_key TEXT NOT NULL DEFAULT '',
      status TEXT NOT NULL CHECK (status IN ('pending','running','completed','failed',
        'rejected','budget_exceeded','cancelled')),
      article_fingerprint TEXT NOT NULL DEFAULT '',
      prompt_version TEXT NOT NULL DEFAULT '',
      input_tokens INTEGER NOT NULL DEFAULT 0,
      output_tokens INTEGER NOT NULL DEFAULT 0,
      article_count INTEGER NOT NULL DEFAULT 0,
      output_count INTEGER NOT NULL DEFAULT 0,
      rejected_count INTEGER NOT NULL DEFAULT 0,
      error TEXT,
      warnings TEXT NOT NULL DEFAULT '[]',
      item_trace TEXT NOT NULL DEFAULT '[]',
      report_id INTEGER,
      report_date TEXT,
      created_at DATETIME NOT NULL,
      finished_at DATETIME,
      FOREIGN KEY (subscription_id) REFERENCES subscription_profiles(subscription_id) ON DELETE SET NULL
    )''',
    '''CREATE INDEX idx_editorial_runs_created ON editorial_runs(created_at)''',
    '''CREATE INDEX idx_editorial_runs_subscription
       ON editorial_runs(subscription_id, created_at)''',
    // 日报与编译记录、订阅方案、模板关联；旧日报这些字段为 NULL，保持兼容。
    '''ALTER TABLE daily_reports ADD COLUMN editorial_run_id TEXT''',
    '''ALTER TABLE daily_reports ADD COLUMN subscription_id TEXT''',
    '''ALTER TABLE daily_reports ADD COLUMN template_id TEXT''',
  ],
  // v11（P3.1-B/C + P5-A + P4 偏差对齐）：
  // 任务运行状态持久化、预算原子预留台账、多标签分类，以及 editorial_runs
  // 按路线图 §3.7 追加的可追溯列。v1–v10 保持原样不回改。
  11: [
    '''CREATE TABLE task_records (
      task_id TEXT PRIMARY KEY,
      task_type TEXT NOT NULL CHECK (task_type IN
        ('source_collection','subscription_collection','editorial_compile','agent_search_batch')),
      status TEXT NOT NULL CHECK (status IN
        ('pending','queued','running','completed','partial_success','failed','cancelled','interrupted')),
      dedupe_key TEXT,
      priority INTEGER NOT NULL DEFAULT 5,
      subscription_id TEXT,
      source_id TEXT,
      attempts INTEGER NOT NULL DEFAULT 0,
      max_attempts INTEGER NOT NULL DEFAULT 1,
      progress_label TEXT NOT NULL DEFAULT '',
      error TEXT,
      result_summary TEXT NOT NULL DEFAULT '{}',
      created_at DATETIME NOT NULL,
      started_at DATETIME,
      finished_at DATETIME
    )''',
    '''CREATE INDEX idx_task_records_status_created ON task_records(status, created_at)''',
    '''CREATE INDEX idx_task_records_type_created ON task_records(task_type, created_at)''',
    '''CREATE INDEX idx_task_records_subscription ON task_records(subscription_id, created_at)''',
    '''CREATE UNIQUE INDEX idx_task_records_dedupe_active
       ON task_records(dedupe_key)
       WHERE dedupe_key IS NOT NULL AND dedupe_key <> ''
         AND status IN ('pending','queued','running')''',
    '''CREATE TABLE budget_reservations (
      reservation_id TEXT PRIMARY KEY,
      budget_id TEXT NOT NULL,
      usage_date TEXT NOT NULL,
      scope TEXT NOT NULL,
      amount REAL NOT NULL,
      status TEXT NOT NULL CHECK (status IN ('reserved','consumed','released','expired')),
      batch_id TEXT,
      worker_key TEXT,
      metadata_json TEXT NOT NULL DEFAULT '{}',
      created_at DATETIME NOT NULL,
      resolved_at DATETIME,
      FOREIGN KEY (budget_id) REFERENCES resource_budgets(budget_id) ON DELETE CASCADE
    )''',
    '''CREATE INDEX idx_budget_reservations_active
       ON budget_reservations(budget_id, usage_date, status)''',
    '''CREATE INDEX idx_budget_reservations_batch ON budget_reservations(batch_id)''',
    '''CREATE TABLE news_categories (
      category_id TEXT PRIMARY KEY,
      parent_id TEXT,
      slug TEXT NOT NULL UNIQUE,
      name TEXT NOT NULL,
      description TEXT NOT NULL DEFAULT '',
      origin TEXT NOT NULL CHECK (origin IN ('system','user')),
      is_active INTEGER NOT NULL DEFAULT 1,
      sort_order INTEGER NOT NULL DEFAULT 0,
      created_at DATETIME NOT NULL,
      updated_at DATETIME NOT NULL,
      FOREIGN KEY (parent_id) REFERENCES news_categories(category_id) ON DELETE RESTRICT
    )''',
    '''CREATE INDEX idx_news_categories_parent_sort ON news_categories(parent_id, sort_order)''',
    '''CREATE TABLE article_categories (
      article_id TEXT NOT NULL,
      category_id TEXT NOT NULL,
      confidence REAL,
      classification_source TEXT NOT NULL
        CHECK (classification_source IN ('rule','llm','agent','manual')),
      classifier_version TEXT,
      is_manual INTEGER NOT NULL DEFAULT 0,
      classified_at DATETIME NOT NULL,
      PRIMARY KEY (article_id, category_id),
      FOREIGN KEY (article_id) REFERENCES raw_articles(article_id) ON DELETE CASCADE,
      FOREIGN KEY (category_id) REFERENCES news_categories(category_id) ON DELETE RESTRICT
    )''',
    '''CREATE INDEX idx_article_categories_category_time
       ON article_categories(category_id, classified_at)''',
    '''ALTER TABLE editorial_runs ADD COLUMN task_id TEXT''',
    '''ALTER TABLE editorial_runs ADD COLUMN input_article_ids_json TEXT NOT NULL DEFAULT '[]' ''',
    '''ALTER TABLE editorial_runs ADD COLUMN estimated_cost REAL NOT NULL DEFAULT 0''',
    '''ALTER TABLE editorial_runs ADD COLUMN error_code TEXT''',
  ],
  // v12（P6）：多 Agent 搜索批次、Worker 执行尝试与标准化候选结果。
  // 候选结果独立于 raw_articles；只有经过 Candidate Validator 与
  // SafeContentFetcher 拿到真实正文后才写入文章事实层。
  12: [
    '''CREATE TABLE agent_task_batches (
      batch_id TEXT PRIMARY KEY,
      task_id TEXT,
      query TEXT NOT NULL,
      search_scope_json TEXT NOT NULL DEFAULT '{}',
      status TEXT NOT NULL CHECK (status IN
        ('pending','planning','searching','collecting','editorial','completed',
         'partial_success','failed','cancelling','cancelled','interrupted')),
      max_results INTEGER NOT NULL DEFAULT 30,
      max_workers INTEGER NOT NULL DEFAULT 5,
      budget_snapshot_json TEXT NOT NULL DEFAULT '{}',
      total_candidates INTEGER NOT NULL DEFAULT 0,
      successful_workers INTEGER NOT NULL DEFAULT 0,
      failed_workers INTEGER NOT NULL DEFAULT 0,
      started_at DATETIME,
      finished_at DATETIME,
      created_at DATETIME NOT NULL
    )''',
    '''CREATE INDEX idx_agent_batches_status_created ON agent_task_batches(status, created_at)''',
    '''CREATE INDEX idx_agent_batches_task ON agent_task_batches(task_id)''',
    '''CREATE TABLE agent_task_runs (
      run_id TEXT PRIMARY KEY,
      batch_id TEXT NOT NULL,
      worker_key TEXT NOT NULL,
      provider_id TEXT,
      query TEXT NOT NULL,
      status TEXT NOT NULL CHECK (status IN
        ('pending','queued','running','completed','partial_success','failed',
         'cancelled','interrupted')),
      attempt INTEGER NOT NULL DEFAULT 0,
      max_attempts INTEGER NOT NULL DEFAULT 2,
      result_count INTEGER NOT NULL DEFAULT 0,
      input_tokens INTEGER NOT NULL DEFAULT 0,
      output_tokens INTEGER NOT NULL DEFAULT 0,
      estimated_cost REAL NOT NULL DEFAULT 0,
      error_code TEXT,
      error_message TEXT,
      started_at DATETIME,
      finished_at DATETIME,
      created_at DATETIME NOT NULL,
      UNIQUE (batch_id, worker_key, attempt),
      FOREIGN KEY (batch_id) REFERENCES agent_task_batches(batch_id) ON DELETE CASCADE
    )''',
    '''CREATE INDEX idx_agent_runs_batch_status ON agent_task_runs(batch_id, status)''',
    '''CREATE TABLE agent_search_results (
      result_id TEXT PRIMARY KEY,
      batch_id TEXT NOT NULL,
      run_id TEXT NOT NULL,
      provider_id TEXT NOT NULL,
      query TEXT NOT NULL,
      title TEXT NOT NULL,
      url TEXT NOT NULL,
      canonical_url TEXT,
      snippet TEXT,
      published_at DATETIME,
      rank INTEGER,
      validation_status TEXT NOT NULL DEFAULT 'pending'
        CHECK (validation_status IN ('pending','valid','rejected','collected','failed')),
      article_id TEXT,
      created_at DATETIME NOT NULL,
      FOREIGN KEY (batch_id) REFERENCES agent_task_batches(batch_id) ON DELETE CASCADE,
      FOREIGN KEY (run_id) REFERENCES agent_task_runs(run_id) ON DELETE CASCADE
    )''',
    '''CREATE INDEX idx_agent_results_batch_created ON agent_search_results(batch_id, created_at)''',
    '''CREATE INDEX idx_agent_results_canonical ON agent_search_results(canonical_url)''',
    '''CREATE INDEX idx_agent_results_article ON agent_search_results(article_id)''',
    '''CREATE UNIQUE INDEX idx_agent_results_idempotent
       ON agent_search_results(batch_id, provider_id, canonical_url)
       WHERE canonical_url IS NOT NULL AND canonical_url <> '' ''',
  ],
  // v13（P7）：事件级聚合、可解释质量评分与合并/拆分审计。
  // 事件聚合只新增关联，绝不删除或改写 raw_articles；
  // 文章级去重由 canonical_url / content_hash 保证，事件级聚合保留多篇不同报道。
  13: [
    '''CREATE TABLE news_events (
      event_id TEXT PRIMARY KEY,
      title TEXT NOT NULL,
      summary TEXT NOT NULL DEFAULT '',
      event_time DATETIME,
      first_seen_at DATETIME NOT NULL,
      last_seen_at DATETIME NOT NULL,
      status TEXT NOT NULL DEFAULT 'active'
        CHECK (status IN ('active','merged','archived')),
      merge_version TEXT NOT NULL DEFAULT 'v1',
      created_at DATETIME NOT NULL,
      updated_at DATETIME NOT NULL
    )''',
    '''CREATE INDEX idx_news_events_status_time ON news_events(status, event_time)''',
    '''CREATE TABLE event_articles (
      event_id TEXT NOT NULL,
      article_id TEXT NOT NULL,
      relation_type TEXT NOT NULL DEFAULT 'coverage'
        CHECK (relation_type IN ('primary','coverage','related','duplicate')),
      match_confidence REAL,
      match_source TEXT NOT NULL DEFAULT 'rule'
        CHECK (match_source IN ('rule','model','user')),
      created_at DATETIME NOT NULL,
      PRIMARY KEY (event_id, article_id),
      FOREIGN KEY (event_id) REFERENCES news_events(event_id) ON DELETE CASCADE,
      FOREIGN KEY (article_id) REFERENCES raw_articles(article_id) ON DELETE CASCADE
    )''',
    '''CREATE INDEX idx_event_articles_article ON event_articles(article_id)''',
    '''CREATE TABLE article_quality_scores (
      article_id TEXT PRIMARY KEY,
      quality_score REAL NOT NULL,
      relevance_score REAL NOT NULL DEFAULT 0,
      freshness_score REAL NOT NULL DEFAULT 0,
      source_score REAL NOT NULL DEFAULT 0,
      completeness_score REAL NOT NULL DEFAULT 0,
      independent_source_count INTEGER NOT NULL DEFAULT 0,
      event_importance_score REAL NOT NULL DEFAULT 0,
      category_confidence REAL NOT NULL DEFAULT 0,
      user_feedback_score REAL NOT NULL DEFAULT 0,
      breakdown_json TEXT NOT NULL DEFAULT '{}',
      scoring_version TEXT NOT NULL,
      scored_at DATETIME NOT NULL,
      FOREIGN KEY (article_id) REFERENCES raw_articles(article_id) ON DELETE CASCADE
    )''',
    '''CREATE INDEX idx_quality_scores_value ON article_quality_scores(quality_score)''',
    '''CREATE TABLE event_merge_audits (
      audit_id TEXT PRIMARY KEY,
      source_event_id TEXT NOT NULL,
      target_event_id TEXT NOT NULL,
      action TEXT NOT NULL CHECK (action IN ('merge','split','undo')),
      reason TEXT,
      actor TEXT NOT NULL CHECK (actor IN ('user','system','model')),
      created_at DATETIME NOT NULL
    )''',
    '''CREATE INDEX idx_event_audits_created ON event_merge_audits(created_at)''',
  ],
  // v14（P8）：分类订阅 / 实体订阅与任务可观测性指标。
  // 订阅升级只追加关系表与列，删除订阅仅级联删除关系，不影响共享来源与原始文章。
  14: [
    '''ALTER TABLE subscription_profiles ADD COLUMN min_quality_score REAL NOT NULL DEFAULT 0''',
    '''ALTER TABLE subscription_profiles ADD COLUMN since_hours INTEGER NOT NULL DEFAULT 0''',
    '''ALTER TABLE subscription_profiles ADD COLUMN max_push_per_day INTEGER NOT NULL DEFAULT 20''',
    '''ALTER TABLE subscription_profiles ADD COLUMN keywords_json TEXT NOT NULL DEFAULT '[]' ''',
    '''ALTER TABLE subscription_profiles ADD COLUMN events_json TEXT NOT NULL DEFAULT '[]' ''',
    '''CREATE TABLE subscription_categories (
      subscription_id TEXT NOT NULL,
      category_id TEXT NOT NULL,
      created_at DATETIME NOT NULL,
      PRIMARY KEY (subscription_id, category_id),
      FOREIGN KEY (subscription_id) REFERENCES subscription_profiles(subscription_id) ON DELETE CASCADE,
      FOREIGN KEY (category_id) REFERENCES news_categories(category_id) ON DELETE RESTRICT
    )''',
    '''CREATE INDEX idx_sub_categories_category ON subscription_categories(category_id)''',
    '''CREATE TABLE subscription_entities (
      subscription_id TEXT NOT NULL,
      entity TEXT NOT NULL,
      entity_type TEXT NOT NULL DEFAULT 'keyword'
        CHECK (entity_type IN ('keyword','entity','project','event')),
      created_at DATETIME NOT NULL,
      PRIMARY KEY (subscription_id, entity, entity_type),
      FOREIGN KEY (subscription_id) REFERENCES subscription_profiles(subscription_id) ON DELETE CASCADE
    )''',
    '''CREATE TABLE task_metrics (
      metric_id TEXT PRIMARY KEY,
      batch_id TEXT,
      stage TEXT NOT NULL,
      duration_ms INTEGER NOT NULL DEFAULT 0,
      download_bytes INTEGER NOT NULL DEFAULT 0,
      search_requests INTEGER NOT NULL DEFAULT 0,
      dedupe_count INTEGER NOT NULL DEFAULT 0,
      classification_failures INTEGER NOT NULL DEFAULT 0,
      created_at DATETIME NOT NULL,
      FOREIGN KEY (batch_id) REFERENCES agent_task_batches(batch_id) ON DELETE SET NULL
    )''',
    '''CREATE INDEX idx_task_metrics_created ON task_metrics(created_at)''',
  ],
};

/// 当前数据库版本（与 [kMigrations] 的最大键保持一致）
const int kDbVersion = 14;

/// 迁移 SQL 镜像元信息（P9.2）
///
/// [kMigrations] 是运行时迁移事实源；`db/migrations.sql` 是其可审阅镜像，
/// 由 `lib/services/db_migration_mirror.dart` 与 `test/db_migration_mirror_test.dart`
/// 做逐版本逐语句自动校验。新增迁移时只需追加新版本条目并同步镜像。
const String kMigrationSqlMirrorPath = 'db/migrations.sql';
const int kMigrationMirrorVersion = kDbVersion;

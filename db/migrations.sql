-- =============================================================
-- 个性化早晨日报 App - SQLite 迁移脚本（供参考/运维排查用）
-- 实际建表逻辑在 lib/services/database_service.dart 中由代码执行
-- 版本: v1
-- =============================================================

-- 用户关键词表
CREATE TABLE user_keywords (
  id INTEGER PRIMARY KEY,
  keyword TEXT UNIQUE,
  weight INTEGER DEFAULT 0,  -- 权重，基于反馈动态调整
  created_at DATETIME
);

-- 日报历史表
CREATE TABLE daily_reports (
  id INTEGER PRIMARY KEY,
  report_date TEXT UNIQUE,   -- 格式 yyyy-MM-dd
  title TEXT,
  content TEXT,              -- Markdown格式
  summary TEXT,
  sources TEXT,              -- JSON数组存储来源链接
  keywords TEXT,             -- JSON数组
  is_favorite INTEGER DEFAULT 0,
  created_at DATETIME
);

-- 用户反馈表
CREATE TABLE user_feedback (
  id INTEGER PRIMARY KEY,
  report_id INTEGER,
  keyword TEXT,
  feedback_type TEXT,        -- 'like' / 'dislike' / 'more' / 'less'
  created_at DATETIME,
  FOREIGN KEY (report_id) REFERENCES daily_reports(id)
);

-- 域名白名单表（支持动态更新）
CREATE TABLE domain_whitelist (
  id INTEGER PRIMARY KEY,
  domain_pattern TEXT,       -- 支持正则表达式（以 re: 前缀标识）
  is_active INTEGER DEFAULT 1
);

-- =============================================================
-- 版本: v2（个性化增强）
-- =============================================================

-- 为日报表补充同步状态字段（多设备同步占位）
ALTER TABLE daily_reports ADD COLUMN sync_status TEXT DEFAULT 'local';

-- 日报质量评分表（1-5 星）
CREATE TABLE report_ratings (
  id INTEGER PRIMARY KEY,
  report_id INTEGER NOT NULL,
  rating INTEGER NOT NULL CHECK (rating BETWEEN 1 AND 5),
  created_at DATETIME,
  FOREIGN KEY (report_id) REFERENCES daily_reports(id)
);

-- 关键词自动发现推荐表
CREATE TABLE keyword_suggestions (
  id INTEGER PRIMARY KEY,
  keyword TEXT UNIQUE,
  reason TEXT,
  score REAL DEFAULT 0,
  created_at DATETIME
);

CREATE INDEX idx_ratings_report ON report_ratings(report_id);
CREATE INDEX idx_reports_sync ON daily_reports(sync_status);

-- 索引（可选，提升查询性能）
CREATE INDEX idx_reports_date ON daily_reports(report_date);
CREATE INDEX idx_feedback_keyword ON user_feedback(keyword);
CREATE INDEX idx_feedback_created ON user_feedback(created_at);

-- =============================================================
-- 版本: v3（FTS5 全文搜索，运行时探测，非静态迁移）
-- =============================================================
-- 说明：FTS5 默认分词器（unicode61）按空白切词，中文无空格会导致整段成为
-- 单一 token，使子串查询失效（比 LIKE 更差）。故采用 trigram 分词器（按 3 字符
-- n-gram 索引），天然支持子串 / CJK 匹配。FTS5 需 SQLite 编译期启用
-- ENABLE_FTS5，故在 _setupFtsIfSupported() 中运行时探测，可用时才建表。
-- 下列语句供参考 / 手动排查，实际由代码在运行时执行。

-- 虚拟表（content='' 表示自带副本，不依赖外部表）
CREATE VIRTUAL TABLE IF NOT EXISTS daily_reports_fts USING fts5(
  title, summary, content, keywords,
  content='',
  tokenize='trigram'
);

-- 触发器：保持 FTS 与 daily_reports 实时同步
CREATE TRIGGER IF NOT EXISTS daily_reports_ai AFTER INSERT ON daily_reports BEGIN
  INSERT INTO daily_reports_fts(rowid, title, summary, content, keywords)
  VALUES (new.id, new.title, new.summary, new.content, new.keywords);
END;
CREATE TRIGGER IF NOT EXISTS daily_reports_ad AFTER DELETE ON daily_reports BEGIN
  INSERT INTO daily_reports_fts(daily_reports_fts, rowid, title, summary, content, keywords)
  VALUES ('delete', old.id, old.title, old.summary, old.content, old.keywords);
END;
CREATE TRIGGER IF NOT EXISTS daily_reports_au AFTER UPDATE ON daily_reports BEGIN
  INSERT INTO daily_reports_fts(daily_reports_fts, rowid, title, summary, content, keywords)
  VALUES ('delete', old.id, old.title, old.summary, old.content, old.keywords);
  INSERT INTO daily_reports_fts(rowid, title, summary, content, keywords)
  VALUES (new.id, new.title, new.summary, new.content, new.keywords);
END;

-- 回填：已存在但未进入 FTS 索引的历史日报（幂等）
INSERT INTO daily_reports_fts(rowid, title, summary, content, keywords)
SELECT id, title, summary, content, keywords FROM daily_reports
WHERE id NOT IN (SELECT rowid FROM daily_reports_fts);

-- =============================================================
-- 版本: v4（智能缓存）
-- =============================================================
-- 生成日报的解析结果按「输入签名(日期+关键词+模型)」缓存，相同输入秒出且省 Token；
-- 预加载也复用此表。LRU 上限由代码 _pruneCache(60) 控制。

CREATE TABLE report_response_cache (
  cache_key TEXT PRIMARY KEY,
  report_date TEXT,
  title TEXT,
  content TEXT,
  summary TEXT,
  sources TEXT,          -- JSON 数组
  keywords TEXT,         -- JSON 数组
  model TEXT,
  created_at DATETIME
);

-- =============================================================
-- 历史清理（App 启动时 / 用户修改设置后由代码执行，此处供手动排查参考）
-- =============================================================
-- 保留天数由用户在设置页自定义，存于 SharedPreferences（key = retention_days），
-- 不属于数据库 schema，因此无需迁移。约定：
--   0      = 永久保留（跳过清理）
--   1~3650 = 保留 N 天（默认 30）
--   收藏（is_favorite = 1）的日报在任何策略下都不清理。
--
-- 以保留 30 天为例：
-- DELETE FROM daily_reports
--  WHERE created_at < datetime('now', '-30 days')
--    AND is_favorite = 0;
--
-- DELETE FROM user_feedback
--  WHERE report_id NOT IN (SELECT id FROM daily_reports);

-- =============================================================
-- 预置域名白名单
-- =============================================================
-- INSERT INTO domain_whitelist (domain_pattern) VALUES
--   ('gov.cn'), ('people.com.cn'), ('xinhuanet.com'), ('news.cn'),
--   ('cctv.com'), ('chinadaily.com.cn'), ('cnr.cn'), ('news.qq.com'),
--   ('sina.com.cn'), ('163.com'), ('sohu.com'), ('thepaper.cn'), ('caixin.com');

-- =============================================================
-- v6（P0）：用户信息源、多入口与独立订阅方案
-- 运行时以 lib/services/db_migrations.dart 中的常量为准；此处供人工对照。
-- 信息源注册表不是域名安全白名单，添加来源不会自动放行网络访问。
-- =============================================================
CREATE TABLE source_registry (
  source_id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  base_domain TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  source_type TEXT NOT NULL CHECK (source_type IN ('rss','atom','webpage','sitemap','mixed')),
  enabled INTEGER NOT NULL DEFAULT 1,
  created_at DATETIME NOT NULL,
  updated_at DATETIME NOT NULL
);
CREATE INDEX idx_source_registry_domain ON source_registry(base_domain);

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
);
CREATE INDEX idx_source_endpoints_source ON source_endpoints(source_id);

CREATE TABLE subscription_profiles (
  subscription_id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  enabled INTEGER NOT NULL DEFAULT 1,
  schedule TEXT NOT NULL DEFAULT 'manual',
  config_version INTEGER NOT NULL DEFAULT 1,
  created_at DATETIME NOT NULL,
  updated_at DATETIME NOT NULL
);

CREATE TABLE subscription_sources (
  subscription_id TEXT NOT NULL,
  source_id TEXT NOT NULL,
  created_at DATETIME NOT NULL,
  PRIMARY KEY (subscription_id, source_id),
  FOREIGN KEY (subscription_id) REFERENCES subscription_profiles(subscription_id) ON DELETE CASCADE,
  FOREIGN KEY (source_id) REFERENCES source_registry(source_id) ON DELETE CASCADE
);
CREATE INDEX idx_subscription_sources_source ON subscription_sources(source_id);

-- =============================================================
-- v7（P1）：真实采集的原始文章与多来源关联
-- 运行时以 lib/services/db_migrations.dart 中的常量为准；此处供人工对照。
-- 原始文章与日报独立存储；content_hash 唯一，用于跨来源去重。
-- =============================================================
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
);
CREATE INDEX idx_raw_articles_published ON raw_articles(published_at);
CREATE INDEX idx_raw_articles_fetched ON raw_articles(fetched_at);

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
);
CREATE INDEX idx_article_sources_source ON article_sources(source_id);
CREATE INDEX idx_article_sources_endpoint ON article_sources(endpoint_id);

-- =============================================================
-- v8（P2）：自定义采集规则、资源预算与每日消耗台账
-- 运行时以 lib/services/db_migrations.dart 中的常量为准；此处供人工对照。
-- 采集数量、AI Token 数量与最终输出数量是三个独立限制。
-- =============================================================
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
);
CREATE INDEX idx_collection_policies_subscription ON collection_policies(subscription_id);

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
);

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
);
CREATE INDEX idx_budget_daily_usage_date ON budget_daily_usage(usage_date);

-- =============================================================
-- v9（P3）：订阅方案扩展字段、独立调度配置与任务执行记录
-- 运行时以 lib/services/db_migrations.dart 中的常量为准；此处供人工对照。
-- =============================================================
ALTER TABLE subscription_profiles ADD COLUMN collection_policy_ids TEXT NOT NULL DEFAULT '[]';
ALTER TABLE subscription_profiles ADD COLUMN resource_budget_id TEXT;
ALTER TABLE subscription_profiles ADD COLUMN editorial_template_id TEXT;

-- 老用户回填：已有规则与预算统一写入方案引用字段，避免升级后出现空引用。
UPDATE subscription_profiles
SET collection_policy_ids = (
  SELECT '["' || group_concat(cp.policy_id, '","') || '"]'
  FROM collection_policies cp
  WHERE cp.subscription_id = subscription_profiles.subscription_id
)
WHERE EXISTS (
  SELECT 1 FROM collection_policies cp
  WHERE cp.subscription_id = subscription_profiles.subscription_id
);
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
  );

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
);
CREATE UNIQUE INDEX idx_subscription_schedules_scope
  ON subscription_schedules(subscription_id, IFNULL(source_id, ''));
CREATE INDEX idx_subscription_schedules_subscription
  ON subscription_schedules(subscription_id);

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
);
CREATE UNIQUE INDEX idx_scheduled_task_runs_slot
  ON scheduled_task_runs(schedule_id, scheduled_slot)
  WHERE scheduled_slot <> '';
CREATE INDEX idx_scheduled_task_runs_retry
  ON scheduled_task_runs(status, next_retry_at);
CREATE INDEX idx_scheduled_task_runs_subscription
  ON scheduled_task_runs(subscription_id, started_at);

-- =============================================================
-- v10（P4）：AI 编译模板与编译运行记录
-- 运行时以 lib/services/db_migrations.dart 中的常量为准；此处供人工对照。
-- =============================================================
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
);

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
);
CREATE INDEX idx_editorial_runs_created ON editorial_runs(created_at);
CREATE INDEX idx_editorial_runs_subscription
  ON editorial_runs(subscription_id, created_at);

ALTER TABLE daily_reports ADD COLUMN editorial_run_id TEXT;
ALTER TABLE daily_reports ADD COLUMN subscription_id TEXT;
ALTER TABLE daily_reports ADD COLUMN template_id TEXT;

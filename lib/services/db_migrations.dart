/// 数据库版本迁移脚本（v1 → v7）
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
};

/// 当前数据库版本（与 [kMigrations] 的最大键保持一致）
const int kDbVersion = 7;

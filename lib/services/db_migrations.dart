/// 数据库版本迁移脚本（v1 → v5）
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
};

/// 当前数据库版本（与 [kMigrations] 的最大键保持一致）
const int kDbVersion = 5;

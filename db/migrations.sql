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

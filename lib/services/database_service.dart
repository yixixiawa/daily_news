import 'dart:async';
import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../models/daily_report.dart';
import '../models/domain_whitelist_entry.dart';
import '../models/keyword_suggestion.dart';
import '../models/storage_stats.dart';
import '../models/user_feedback.dart';
import '../models/user_keyword.dart';
import 'db_migrations.dart';

/// 调试日志：仅在 debug 模式输出（assert 在 release 下被剥离）。
///
/// 刻意不依赖 flutter/foundation 的 kDebugMode + debugPrint ——
/// 数据层保持"纯 Dart"，即可用 sqflite_common_ffi 在桌面/CI 上直接验证
/// 迁移脚本与查询逻辑，无需启动 Flutter 引擎。
void _dbLog(String msg) {
  assert(() {
    // ignore: avoid_print
    print('[DB] $msg');
    return true;
  }());
}

/// SQLite 数据库服务
///
/// 职责：
/// - 数据库初始化与版本迁移
/// - 四张核心表的 CRUD（user_keywords / daily_reports / user_feedback / domain_whitelist）
/// - 历史记录按用户自定义天数保留（默认 30 天），启动时自动清理
class DatabaseService {
  DatabaseService._();
  static final DatabaseService instance = DatabaseService._();

  static const String _dbName = 'daily_news.db';
  static const int _dbVersion = kDbVersion;

  /// 实际使用的数据库文件名。
  /// 正常运行时恒为 [_dbName]；仅测试通过 [useIsolatedDatabase] 改写，
  /// 以便每个测试文件（独立 isolate）使用各自的库文件，避免并发互相干扰。
  static String _activeDbName = _dbName;

  /// 仅测试用：为当前 isolate 指定独立的数据库文件名。
  ///
  /// `flutter test` 会并发执行多个测试文件，若它们共用同一个 db 文件，
  /// 用例间的 resetDatabase() 与写入会互相打断，导致统计类断言随机失败。
  static void useIsolatedDatabase(String name) => _activeDbName = name;

  /// 未在调用方指定保留天数时使用的兜底值（默认 30 天）
  static const int defaultRetentionDays = 30;

  Database? _db;
  bool _ftsEnabled = false;

  /// 当前 SQLite 是否支持 FTS5（trigram 全文索引）。
  /// 不支持时 [searchReports] 自动回退到 LIKE 模糊匹配，功能不降级。
  bool get isFtsEnabled => _ftsEnabled;

  /// 数据库版本迁移脚本表（供运维/排查参考，对应 db/migrations.sql）
  ///
  /// 实际内容位于 [db_migrations.dart]，该模块是纯 Dart 常量，
  /// 可被离线回放验证（详见 tool/ 下的验证脚本）。
  static const Map<int, List<String>> migrations = kMigrations;

  Future<Database> get database async => _db ??= await _initDb();

  Future<Database> _initDb() async {
    final dbPath = await getDatabasesPath();
    return openDatabase(
      p.join(dbPath, _activeDbName),
      version: _dbVersion,
      onConfigure: (db) async {
        // 开启外键约束（Android 默认关闭）
        await db.execute('PRAGMA foreign_keys = ON');
      },
      onCreate: (db, version) async {
        // 全新安装：逐级应用所有迁移脚本（含 v1 基础表），
        // 避免高版本号安装时跳过基础建表导致后续查询崩溃。
        for (var v = 1; v <= version; v++) {
          for (final sql in migrations[v] ?? const <String>[]) {
            await db.execute(sql);
          }
        }
        await _seedDefaultWhitelist(db);
        await _setupFtsIfSupported(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        // 增量迁移：按版本逐级执行
        for (var v = oldVersion + 1; v <= newVersion; v++) {
          for (final sql in migrations[v] ?? const <String>[]) {
            await db.execute(sql);
          }
        }
        // FTS 为可选能力，建表幂等，升级后也确保建立（含历史数据回填）
        await _setupFtsIfSupported(db);
      },
    );
  }

  /// 预置默认域名白名单（仅允许合法顶级域）
  ///
  /// 暴露为常量：设置页「数据与安全」据此区分「内置规则」与「用户/AI 服务商
  /// 自动登记/自动学习的规则」，便于用户审查每一条放行的域名。
  ///
  /// 覆盖了政府与监管机构、中央级媒体、主流门户、财经、科技与国际媒体等，
  /// 避免"初始规则太少"导致正常新闻来源被拦截。
  static const List<String> defaultWhitelist = [
    // ---------- 政府 / 监管机构 ----------
    'gov.cn', // 中国政府网（含各部委二级域）
    'pbc.gov.cn', // 中国人民银行
    'csrc.gov.cn', // 证监会
    'miit.gov.cn', // 工信部
    'stats.gov.cn', // 国家统计局
    'mofcom.gov.cn', // 商务部
    'nea.gov.cn', // 国家能源局
    'who.int', // 世界卫生组织
    'un.org', // 联合国
    'imf.org', // 国际货币基金组织
    'worldbank.org', // 世界银行
    // ---------- 中央级媒体 ----------
    'people.com.cn', // 人民网
    'xinhuanet.com', // 新华网
    'news.cn', // 新华社
    'cctv.com', // 央视网
    'chinadaily.com.cn', // 中国日报
    'cnr.cn', // 央广网
    'cgtn.com', // CGTN
    'chinanews.com.cn', // 中新网
    'huanqiu.com', // 环球网
    'gmw.cn', // 光明网
    'ce.cn', // 中国经济网
    'youth.cn', // 中国青年网
    'takefoto.cn', // 中国日报网图片
    // ---------- 主流门户 / 商业媒体 ----------
    'news.qq.com', // 腾讯新闻
    'sina.com.cn', // 新浪
    '163.com', // 网易
    'sohu.com', // 搜狐
    'ifeng.com', // 凤凰网
    'thepaper.cn', // 澎湃新闻
    'jiemian.com', // 界面新闻
    'toutiao.com', // 今日头条
    'zhihu.com', // 知乎
    'baidu.com', // 百度（含百家号/百科）
    // ---------- 财经 ----------
    'caixin.com', // 财新
    'yicai.com', // 第一财经
    'eastmoney.com', // 东方财富
    'hexun.com', // 和讯
    'cnstock.com', // 中国证券网
    'stcn.com', // 证券时报
    'cs.com.cn', // 中国证券报
    'reuters.com', // 路透社
    'bloomberg.com', // 彭博
    'ft.com', // 金融时报
    'wsj.com', // 华尔街日报
    'nikkei.com', // 日经
    // ---------- 科技 / 学术 ----------
    '36kr.com', // 36氪
    'ithome.com', // IT之家
    'cnbeta.com.tw', // cnBeta
    'leiphone.com', // 雷锋网
    'infoq.cn', // InfoQ 中国
    'oschina.net', // 开源中国
    'csdn.net', // CSDN
    'arxiv.org', // 预印本
    'nature.com', // Nature
    'science.org', // Science
    'ieee.org', // IEEE
    'theverge.com', // The Verge
    'techcrunch.com', // TechCrunch
    'wired.com', // Wired
    'arstechnica.com', // Ars Technica
    'engadget.com', // Engadget
    'zdnet.com', // ZDNet
    // ---------- 国际媒体 ----------
    'bbc.com', // BBC
    'bbc.co.uk', // BBC UK
    'cnn.com', // CNN
    'nytimes.com', // 纽约时报
    'theguardian.com', // 卫报
    'apnews.com', // 美联社
    'aljazeera.com', // 半岛电视台
    'dw.com', // 德国之声
    'scmp.com', // 南华早报
    'straitstimes.com', // 海峡时报
    'japantimes.co.jp', // 日本时报
    // ---------- 通用参考 / 开发 ----------
    'wikipedia.org', // 维基百科
    'github.com', // GitHub
    'stackoverflow.com', // Stack Overflow
  ];

  Future<void> _seedDefaultWhitelist(Database db) async {
    final now = DateTime.now().toIso8601String();
    final batch = db.batch();
    for (final d in defaultWhitelist) {
      batch.insert('domain_whitelist', {
        'domain_pattern': d,
        'source': WhitelistSource.builtin,
        'status': WhitelistStatus.active,
        'created_at': now,
        'last_seen_at': now,
      });
    }
    await batch.commit(noResult: true);
  }

  // ============================================================
  // FTS5 全文搜索（trigram 分词，兼容中文子串匹配）
  // ============================================================
  //
  // 注意：FTS5 默认分词器（unicode61）按空白切词，中文无空格会导致整段成为
  // 单一 token，从而使子串查询失效 —— 比 LIKE 更差。因此这里使用 trigram
  // 分词器（按 3 字符 n-gram 索引），天然支持子串/CJK 匹配。
  //
  // FTS5 并非所有设备/模拟器的 SQLite 都自带（需 ENABLE_FTS5 编译选项）。
  // 故做运行时能力探测：支持则建虚拟表 + 触发器并保持同步；不支持则跳过，
  // 搜索自动回退到 LIKE。整个过程被 try/catch 包裹，绝不因 FTS 缺失而崩溃。

  /// 运行时探测并搭建 FTS5 索引（幂等，可重复调用）
  Future<void> _setupFtsIfSupported(Database db) async {
    try {
      // 能力探测：直接尝试建一张临时 FTS5 trigram 表，建得出来即视为可用。
      //
      // 不用 `PRAGMA compile_options` 推断的原因：部分 SQLite 构建（或以运行时
      // 扩展方式加载 FTS5 的情况）不会把 FTS5 列进 compile_options，据此判断会
      // 误判为"不支持"，导致本可用的全文索引被白白降级为 LIKE。
      await db.execute('DROP TABLE IF EXISTS _fts_capability_probe');
      await db.execute(
        "CREATE VIRTUAL TABLE _fts_capability_probe USING fts5(x, tokenize='trigram')",
      );
      await db.execute('DROP TABLE _fts_capability_probe');

      // trigram 分词虚拟表（content='' 表示自带副本，不依赖外部表）
      await db.execute('''
        CREATE VIRTUAL TABLE IF NOT EXISTS daily_reports_fts USING fts5(
          title, summary, content, keywords,
          content='',
          tokenize='trigram'
        )''');

      // 触发器：保持 FTS 索引与 daily_reports 实时同步
      await db.execute('''
        CREATE TRIGGER IF NOT EXISTS daily_reports_ai AFTER INSERT ON daily_reports BEGIN
          INSERT INTO daily_reports_fts(rowid, title, summary, content, keywords)
          VALUES (new.id, new.title, new.summary, new.content, new.keywords);
        END''');
      await db.execute('''
        CREATE TRIGGER IF NOT EXISTS daily_reports_ad AFTER DELETE ON daily_reports BEGIN
          INSERT INTO daily_reports_fts(daily_reports_fts, rowid, title, summary, content, keywords)
          VALUES ('delete', old.id, old.title, old.summary, old.content, old.keywords);
        END''');
      await db.execute('''
        CREATE TRIGGER IF NOT EXISTS daily_reports_au AFTER UPDATE ON daily_reports BEGIN
          INSERT INTO daily_reports_fts(daily_reports_fts, rowid, title, summary, content, keywords)
          VALUES ('delete', old.id, old.title, old.summary, old.content, old.keywords);
          INSERT INTO daily_reports_fts(rowid, title, summary, content, keywords)
          VALUES (new.id, new.title, new.summary, new.content, new.keywords);
        END''');

      // 回填：已存在但未进入 FTS 索引的历史日报补录（幂等）
      await db.execute('''
        INSERT INTO daily_reports_fts(rowid, title, summary, content, keywords)
        SELECT id, title, summary, content, keywords FROM daily_reports
        WHERE id NOT IN (SELECT rowid FROM daily_reports_fts)''');

      _ftsEnabled = true;
      _dbLog('FTS5 trigram 全文索引已启用');
    } catch (e) {
      _ftsEnabled = false;
      _dbLog('FTS5 初始化失败，回退 LIKE：$e');
    }
  }

  /// 关闭并删除数据库文件（用于测试隔离 / "清空本地数据" 等场景）。
  /// 下次访问会重新建库并重建 FTS 索引。
  Future<void> resetDatabase() async {
    await _db?.close();
    _db = null;
    _ftsEnabled = false;
    final path = p.join(await getDatabasesPath(), _activeDbName);
    if (await databaseExists(path)) {
      await deleteDatabase(path);
    }
  }

  // ============================================================
  // 历史清理（保留天数可配置）
  // ============================================================

  /// 清理超过保留期的历史记录（保留被收藏的日报）
  ///
  /// [retentionDays] 为用户自定义的保留天数：
  /// - `0` 或负数 → 「永久保留」，不删除任何记录，直接返回 0；
  /// - `null` → 回退到 [defaultRetentionDays]。
  ///
  /// **删除顺序至关重要**：App 开启了 `PRAGMA foreign_keys = ON`，而
  /// `user_feedback` / `report_ratings` 以外键引用 `daily_reports(id)`
  /// 且未声明 `ON DELETE CASCADE`。若直接删父表，只要待清理的日报带过
  /// 评分或反馈，SQLite 就会抛 `FOREIGN KEY constraint failed`，
  /// 导致清理失败（进而让启动流程异常）。因此这里在事务中
  /// **先删子表、再删父表**，保证任何数据组合下都能清理成功。
  ///
  /// 建议在 App 启动时、以及用户修改保留天数后立即各调用一次。
  Future<int> purgeExpiredRecords({int? retentionDays}) async {
    final days = retentionDays ?? defaultRetentionDays;
    if (days <= 0) return 0; // 永久保留：跳过清理

    final db = await database;
    final cutoff = DateTime.now()
        .subtract(Duration(days: days))
        .toIso8601String();

    return db.transaction((txn) async {
      // 1. 先查出待清理的日报 id（收藏的豁免）
      final rows = await txn.query(
        'daily_reports',
        columns: ['id'],
        where: 'created_at < ? AND is_favorite = 0',
        whereArgs: [cutoff],
      );
      if (rows.isEmpty) return 0;
      final ids = rows.map((r) => r['id'] as int).toList();

      // 2. 先删子表，规避外键约束失败
      await _deleteByIds(txn, 'report_ratings', 'report_id', ids);
      await _deleteByIds(txn, 'user_feedback', 'report_id', ids);

      // 3. 再删父表（daily_reports_ad 触发器会自动同步清理 FTS 索引）
      final deleted = await _deleteByIds(txn, 'daily_reports', 'id', ids);

      // 4. 兜底：清掉指向已删除日报的孤儿子记录（历史脏数据可自愈）
      await txn.execute('''
        DELETE FROM user_feedback
        WHERE report_id IS NOT NULL
          AND report_id NOT IN (SELECT id FROM daily_reports)
      ''');
      await txn.execute('''
        DELETE FROM report_ratings
        WHERE report_id NOT IN (SELECT id FROM daily_reports)
      ''');
      return deleted;
    });
  }

  /// 按 id 列表分批删除（SQLite 变量数上限 999），返回累计删除行数
  static Future<int> _deleteByIds(
    Transaction txn,
    String table,
    String column,
    List<int> ids,
  ) async {
    if (ids.isEmpty) return 0;
    const chunkSize = 500;
    var deleted = 0;
    for (var i = 0; i < ids.length; i += chunkSize) {
      final end = i + chunkSize > ids.length ? ids.length : i + chunkSize;
      final chunk = ids.sublist(i, end);
      final placeholders = List.filled(chunk.length, '?').join(',');
      deleted += await txn.delete(
        table,
        where: '$column IN ($placeholders)',
        whereArgs: chunk,
      );
    }
    return deleted;
  }

  /// 清理早于保留期的生成缓存（日报都不留了，对应的缓存更无意义）
  ///
  /// `report_date` 为 `yyyy-MM-dd` 文本，字典序与时间序一致，可直接比较。
  Future<int> purgeExpiredCache({int? retentionDays}) async {
    final days = retentionDays ?? defaultRetentionDays;
    if (days <= 0) return 0; // 永久保留
    final db = await database;
    final d = DateTime.now().subtract(Duration(days: days));
    final cutoff =
        '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    return db.delete(
      'report_response_cache',
      where: 'report_date < ?',
      whereArgs: [cutoff],
    );
  }

  /// 存储占用概况（设置页「存储与清理」展示用）
  Future<StorageStats> getStorageStats() async {
    final db = await database;
    Future<int> count(String table) async =>
        Sqflite.firstIntValue(
          await db.rawQuery('SELECT COUNT(*) AS c FROM $table'),
        ) ??
        0;

    // SQLite 文件占用 ≈ page_count * page_size（含空闲页，作为估算即可）
    final pageCount =
        Sqflite.firstIntValue(await db.rawQuery('PRAGMA page_count')) ?? 0;
    final pageSize =
        Sqflite.firstIntValue(await db.rawQuery('PRAGMA page_size')) ?? 0;

    return StorageStats(
      reports: await count('daily_reports'),
      feedback: await count('user_feedback'),
      ratings: await count('report_ratings'),
      cache: await count('report_response_cache'),
      bytes: pageCount * pageSize,
    );
  }

  // ============================================================
  // user_keywords CRUD
  // ============================================================

  Future<int> insertKeyword(UserKeyword kw) async {
    final db = await database;
    return db.insert(
      'user_keywords',
      kw.toMap(),
      conflictAlgorithm: ConflictAlgorithm.ignore, // 关键词唯一，重复插入忽略
    );
  }

  Future<List<UserKeyword>> getAllKeywords() async {
    final db = await database;
    final rows = await db.query(
      'user_keywords',
      orderBy: 'weight DESC, created_at DESC', // 权重高的优先
    );
    return rows.map(UserKeyword.fromMap).toList();
  }

  /// 动态调整关键词权重（用户反馈闭环的核心）
  Future<int> updateKeywordWeight(String keyword, int delta) async {
    final db = await database;
    return db.rawUpdate(
      '''
      UPDATE user_keywords
      SET weight = MAX(-10, MIN(20, weight + ?))
      WHERE keyword = ?
    ''',
      [delta, keyword],
    );
  }

  /// 直接设置关键词权重（管理页手动调整用，范围 -10~20）
  Future<int> setKeywordWeight(String keyword, int weight) async {
    final db = await database;
    final clamped = weight.clamp(-10, 20);
    return db.update(
      'user_keywords',
      {'weight': clamped},
      where: 'keyword = ?',
      whereArgs: [keyword],
    );
  }

  Future<int> deleteKeyword(String keyword) async {
    final db = await database;
    return db.delete(
      'user_keywords',
      where: 'keyword = ?',
      whereArgs: [keyword],
    );
  }

  // ============================================================
  // daily_reports CRUD
  // ============================================================

  Future<int> insertReport(DailyReport report) async {
    final db = await database;
    final id = await db.insert(
      'daily_reports',
      report.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace, // 同一天重新生成则覆盖
    );
    // 关联编译运行记录：让日报可回溯到本次使用的原始文章与模型配置
    final runId = report.editorialRunId;
    if (runId != null && runId.isNotEmpty) {
      try {
        await db.update(
          'editorial_runs',
          {'report_id': id},
          where: 'run_id = ?',
          whereArgs: [runId],
        );
      } catch (e) {
        _dbLog('关联 editorial_runs.report_id 失败：$e');
      }
    }
    return id;
  }

  Future<DailyReport?> getReportByDate(String date) async {
    final db = await database;
    final rows = await db.query(
      'daily_reports',
      where: 'report_date = ?',
      whereArgs: [date],
      limit: 1,
    );
    return rows.isEmpty ? null : DailyReport.fromMap(rows.first);
  }

  /// 当前存储的日报总条数（设置页「存储与清理」展示用）
  Future<int> countReports() async {
    final db = await database;
    final rows = await db.rawQuery('SELECT COUNT(*) AS c FROM daily_reports');
    final v = rows.first['c'];
    return v is int ? v : int.tryParse('$v') ?? 0;
  }

  /// 按日期倒序分页查询历史日报
  Future<List<DailyReport>> getReportHistory({
    int limit = 30,
    int offset = 0,
  }) async {
    final db = await database;
    final rows = await db.query(
      'daily_reports',
      orderBy: 'report_date DESC',
      limit: limit,
      offset: offset,
    );
    return rows.map(DailyReport.fromMap).toList();
  }

  Future<int> toggleFavorite(int id, bool favorite) async {
    final db = await database;
    return db.update(
      'daily_reports',
      {'is_favorite': favorite ? 1 : 0},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  // ============================================================
  // user_feedback CRUD
  // ============================================================

  Future<int> insertFeedback(UserFeedback fb) async {
    final db = await database;
    return db.insert('user_feedback', fb.toMap());
  }

  /// 统计某关键词被反馈提及的次数（用于"本周关注焦点"复盘报告）
  Future<Map<String, int>> keywordFeedbackCounts({int withinDays = 30}) async {
    final db = await database;
    final cutoff = DateTime.now()
        .subtract(Duration(days: withinDays))
        .toIso8601String();
    final rows = await db.rawQuery(
      '''
      SELECT keyword, COUNT(*) AS cnt
      FROM user_feedback
      WHERE created_at >= ?
      GROUP BY keyword
      ORDER BY cnt DESC
    ''',
      [cutoff],
    );
    return {for (final r in rows) r['keyword'] as String: r['cnt'] as int};
  }

  // ============================================================
  // report_ratings CRUD（日报质量 1-5 星评分）
  // ============================================================

  Future<int> insertRating(int reportId, int rating) async {
    final db = await database;
    return db.insert('report_ratings', {
      'report_id': reportId,
      'rating': rating.clamp(1, 5),
      'created_at': DateTime.now().toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// 某日报的最新一次评分（1-5），未评分返回 null
  Future<int?> getRatingForReport(int reportId) async {
    final db = await database;
    final rows = await db.query(
      'report_ratings',
      columns: ['rating'],
      where: 'report_id = ?',
      whereArgs: [reportId],
      orderBy: 'created_at DESC',
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return rows.first['rating'] as int?;
  }

  /// 所有日报的平均评分（用于评估 AI Prompt 效果）
  Future<double> getAverageRating() async {
    final db = await database;
    final row = (await db.rawQuery(
      'SELECT AVG(rating) AS avg FROM report_ratings',
    )).first;
    final avg = row['avg'];
    return avg == null ? 0.0 : (avg as num).toDouble();
  }

  // ============================================================
  // keyword_suggestions CRUD（基于阅读历史的自动发现）
  // ============================================================

  /// 整体替换推荐列表（先清空再写入）
  Future<void> replaceSuggestions(List<KeywordSuggestion> suggestions) async {
    final db = await database;
    await db.delete('keyword_suggestions');
    if (suggestions.isEmpty) return;
    final batch = db.batch();
    for (final s in suggestions) {
      batch.insert('keyword_suggestions', s.toMap());
    }
    await batch.commit(noResult: true);
  }

  Future<List<KeywordSuggestion>> getSuggestions() async {
    final db = await database;
    final rows = await db.query(
      'keyword_suggestions',
      orderBy: 'score DESC, created_at DESC',
    );
    return rows.map(KeywordSuggestion.fromMap).toList();
  }

  // ============================================================
  // 多设备同步占位（sync_status 字段）
  // 当前为本地模式：状态恒为 'local'；云端同步时改为 'pending'/'synced'
  // ============================================================

  Future<int> updateReportSyncStatus(int reportId, String status) async {
    final db = await database;
    return db.update(
      'daily_reports',
      {'sync_status': status},
      where: 'id = ?',
      whereArgs: [reportId],
    );
  }

  // ============================================================
  // 历史搜索（FTS5 trigram 全文检索；不支持时回退 LIKE 模糊匹配）
  // ============================================================

  Future<List<DailyReport>> searchReports(
    String query, {
    int limit = 50,
  }) async {
    final db = await database;
    final q = query.trim();
    if (q.isEmpty) return getReportHistory(limit: limit);

    // trigram 对 <3 字符的查询无索引意义，且 FTS5 短语查询至少需 3 字符，
    // 短查询直接走 LIKE。
    if (_ftsEnabled && q.length >= 3) {
      try {
        // 双引号包裹为 FTS5 短语查询（trigram 下等价于子串匹配）；
        // 内部双引号按 FTS5 规则翻倍转义，避免注入与语法错误。
        final escaped = q.replaceAll('"', '""');
        final match = '"$escaped"';
        final rows = await db.rawQuery(
          '''
          SELECT d.* FROM daily_reports d
          JOIN daily_reports_fts f ON f.rowid = d.id
          WHERE daily_reports_fts MATCH ?
          ORDER BY d.report_date DESC
          LIMIT ?''',
          [match, limit],
        );
        return rows.map(DailyReport.fromMap).toList();
      } catch (e) {
        _dbLog('FTS 查询失败，回退 LIKE：$e');
        // 落到下面的 LIKE 兜底
      }
    }

    final like = '%$q%';
    final rows = await db.query(
      'daily_reports',
      where:
          'title LIKE ? OR summary LIKE ? OR content LIKE ? OR keywords LIKE ?',
      whereArgs: [like, like, like, like],
      orderBy: 'report_date DESC',
      limit: limit,
    );
    return rows.map(DailyReport.fromMap).toList();
  }

  // ============================================================
  // 智能缓存（生成日报解析结果的本地缓存，按输入签名命中）
  // ============================================================

  /// 按缓存键读取已生成的日报（命中即返回完整报告，未命中返回 null）。
  /// 表内无 is_favorite/id 列，[DailyReport.fromMap] 会按默认处理（均为 null/false）。
  Future<DailyReport?> getCachedReport(String cacheKey) async {
    final db = await database;
    final rows = await db.query(
      'report_response_cache',
      where: 'cache_key = ?',
      whereArgs: [cacheKey],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return DailyReport.fromMap(rows.first);
  }

  /// 写入/覆盖缓存（conflict replace）。写入后做 LRU 上限裁剪。
  Future<void> putCachedReport(
    String cacheKey,
    DailyReport report,
    String? model,
  ) async {
    final db = await database;
    final map = <String, Object?>{
      'cache_key': cacheKey,
      'report_date': report.reportDate,
      'title': report.title,
      'content': report.content,
      'summary': report.summary,
      'sources': jsonEncode(report.sources),
      'keywords': jsonEncode(report.keywords),
      'model': model ?? '',
      'created_at': DateTime.now().toIso8601String(),
    };
    await db.insert(
      'report_response_cache',
      map,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    await _pruneCache(60);
  }

  /// 缓存条目数（用于设置页展示）
  Future<int> getCacheCount() async {
    final db = await database;
    final row = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM report_response_cache',
    );
    return Sqflite.firstIntValue(row) ?? 0;
  }

  /// 清空全部缓存（"清除缓存" 按钮调用）
  Future<int> clearReportCache() async {
    final db = await database;
    return db.delete('report_response_cache');
  }

  /// 缓存上限裁剪：超出 keep 条时删除最旧的（按 created_at 升序）
  Future<void> _pruneCache(int keep) async {
    final db = await database;
    final count =
        Sqflite.firstIntValue(
          await db.rawQuery('SELECT COUNT(*) AS c FROM report_response_cache'),
        ) ??
        0;
    if (count > keep) {
      await db.execute(
        'DELETE FROM report_response_cache '
        'WHERE cache_key IN ('
        'SELECT cache_key FROM report_response_cache '
        'ORDER BY created_at ASC LIMIT ?)',
        [count - keep],
      );
    }
  }

  // ============================================================
  // domain_whitelist CRUD（支持云端动态下发更新）
  // ============================================================

  /// 生效中的白名单：必须同时满足「已启用」且「状态为 active」。
  /// 待确认(pending)/已拒绝(rejected)的规则不参与放行判定。
  Future<List<DomainWhitelistEntry>> getActiveWhitelist() async {
    final db = await database;
    final rows = await db.query(
      'domain_whitelist',
      where: "is_active = 1 AND status = ?",
      whereArgs: [WhitelistStatus.active],
    );
    return rows.map(DomainWhitelistEntry.fromMap).toList();
  }

  /// 全量白名单（含已停用 / 待确认 / 已拒绝），按状态与 id 排序
  /// —— 供「数据与安全」页查看明细
  Future<List<DomainWhitelistEntry>> getAllWhitelistEntries() async {
    final db = await database;
    final rows = await db.query(
      'domain_whitelist',
      orderBy:
          "CASE status WHEN 'pending' THEN 0 WHEN 'active' THEN 1 "
          "ELSE 2 END, hit_count DESC, id ASC",
    );
    return rows.map(DomainWhitelistEntry.fromMap).toList();
  }

  /// 待用户确认的学习建议
  Future<List<DomainWhitelistEntry>> getPendingWhitelistEntries() async {
    final db = await database;
    final rows = await db.query(
      'domain_whitelist',
      where: 'status = ?',
      whereArgs: [WhitelistStatus.pending],
      orderBy: 'hit_count DESC, id DESC',
    );
    return rows.map(DomainWhitelistEntry.fromMap).toList();
  }

  /// 启用/停用某条白名单（停用后对应域名会被安全策略拦截）
  Future<int> setWhitelistEntryActive(int id, bool active) async {
    final db = await database;
    return db.update(
      'domain_whitelist',
      {'is_active': active ? 1 : 0},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  /// 变更规则状态（放行 / 待确认 / 拒绝），用于学习闭环的人工确认
  Future<int> setWhitelistEntryStatus(int id, String status) async {
    final db = await database;
    return db.update(
      'domain_whitelist',
      {
        'status': status,
        // 用户明确放行时同步启用；拒绝/待确认时停用（不参与放行判定）
        'is_active': status == WhitelistStatus.active ? 1 : 0,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  /// 新增白名单条目（已存在则跳过，避免重复插入）
  Future<int> addWhitelistEntry(
    String pattern, {
    String source = WhitelistSource.manual,
    String status = WhitelistStatus.active,
  }) async {
    final db = await database;
    final existed = await db.query(
      'domain_whitelist',
      where: 'domain_pattern = ?',
      whereArgs: [pattern],
      limit: 1,
    );
    if (existed.isNotEmpty) return 0;
    final now = DateTime.now().toIso8601String();
    return db.insert('domain_whitelist', {
      'domain_pattern': pattern,
      'source': source,
      'status': status,
      'is_active': status == WhitelistStatus.active ? 1 : 0,
      'created_at': now,
      'last_seen_at': now,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  /// 学习登记：域名已存在则累加命中次数并刷新最近出现时间与可信度，
  /// 否则按给定状态新建一条「自动学习」规则。
  ///
  /// 返回：1=新建，2=已存在并累加，0=参数非法。
  ///
  /// 注意：**不会**因命中次数多就自动把 pending 改成 active ——
  /// 状态跃迁由 [WhitelistLearningService] 依据学习模式与阈值决定，
  /// 保证「用户拒绝过的域名不会被反复自动放行」。
  Future<int> upsertLearnedDomain(
    String domain, {
    required double trustScore,
    required String status,
  }) async {
    final host = domain.trim().toLowerCase();
    if (host.isEmpty) return 0;
    final db = await database;
    final now = DateTime.now().toIso8601String();

    final existed = await db.query(
      'domain_whitelist',
      where: 'domain_pattern = ?',
      whereArgs: [host],
      limit: 1,
    );

    if (existed.isEmpty) {
      await db.insert('domain_whitelist', {
        'domain_pattern': host,
        'source': WhitelistSource.learned,
        'status': status,
        'is_active': status == WhitelistStatus.active ? 1 : 0,
        'hit_count': 1,
        'trust_score': trustScore,
        'created_at': now,
        'last_seen_at': now,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
      return 1;
    }

    final row = existed.first;
    // 已被用户拒绝 / 已停用的规则只累计统计，不自动恢复
    final currentStatus = (row['status'] as String?) ?? WhitelistStatus.active;
    final nextStatus = currentStatus == WhitelistStatus.rejected
        ? currentStatus
        : status;

    await db.update(
      'domain_whitelist',
      {
        'hit_count': ((row['hit_count'] as int?) ?? 0) + 1,
        'trust_score': trustScore,
        'status': nextStatus,
        'is_active': nextStatus == WhitelistStatus.active ? 1 : 0,
        'last_seen_at': now,
      },
      where: 'id = ?',
      whereArgs: [row['id']],
    );
    return 2;
  }

  Future<int> removeWhitelistEntry(int id) async {
    final db = await database;
    return db.delete('domain_whitelist', where: 'id = ?', whereArgs: [id]);
  }

  /// 云端下发白名单后整体同步（先清空再写入）
  Future<void> syncWhitelistFromRemote(List<String> patterns) async {
    final db = await database;
    await db.delete('domain_whitelist');
    final batch = db.batch();
    for (final p in patterns) {
      batch.insert('domain_whitelist', {'domain_pattern': p});
    }
    await batch.commit(noResult: true);
  }

  /// 关闭数据库（App 退出时调用）
  Future<void> close() async {
    await _db?.close();
    _db = null;
  }
}

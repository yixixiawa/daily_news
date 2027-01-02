import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/log.dart';
import '../models/daily_report.dart';
import '../models/domain_whitelist_entry.dart';
import '../models/keyword_suggestion.dart';
import '../models/news_item.dart';
import '../models/storage_stats.dart';
import '../models/user_feedback.dart';
import '../models/user_keyword.dart';
import '../services/ai_service.dart';
import '../services/api_key_service.dart';
import '../services/database_service.dart';
import '../services/domain_security_service.dart';
import '../services/preferences_service.dart';
import '../services/report_parser.dart';
import '../services/tts_service.dart';
import '../services/whitelist_learning_service.dart';

import 'package:connectivity_plus/connectivity_plus.dart';

/// 全局应用状态
///
/// 统一通过本类协调：数据库查询、网络/AI 请求、用户反馈、UI 刷新。
/// UI 层仅调用方法 + 监听变更，不直接触碰 Service 层。
///
/// 跨层调用均已接入 [AppLog]（控制台 + app_debug.log），任意一层失败时
/// 可在日志中按 [Layers] 标签快速定位是 UI / STATE / SVC·AI / SVC·DB /
/// SVC·LLM / SVC·KEY / SVC·PREF / SVC·SEC / SVC·NOTIFY 哪一层、哪个方法出错。
class AppState extends ChangeNotifier {
  final DatabaseService _db = DatabaseService.instance;
  final AiService _ai = AiService.instance;

  // ---------- 关键词 ----------
  List<UserKeyword> keywords = [];

  // ---------- 日报 ----------
  DailyReport? todayReport;

  /// 今日日报结构化后的新闻条目（供卡片列表与详情页路由消费）
  List<NewsItem> todayItems = const [];
  List<DailyReport> history = [];
  bool isLoadingReport = false;
  bool offlineMode = false;
  String? reportError;

  // ---------- 阅读体验 ----------
  /// 输出详略：brief（精简要点）/ detailed（完整正文）
  String detailLevel = ReportDetailLevel.detailed;

  /// 生成完成后是否自动语音播报
  bool autoTts = false;

  // ---------- 外观 ----------
  /// 主题模式：system（跟随系统）/ light / dark
  String themeMode = AppThemeMode.system;

  // ---------- 生成进度（骨架屏 + 进度条） ----------
  String? generationStage;
  int generationCurrent = 0;
  int generationTotal = 0;

  // ---------- 智能缓存 / 预加载 ----------
  bool todayFromCache = false; // 当前日报是否来自本地缓存命中（秒出）
  bool isPreloading = false; // 后台预加载进行中
  int cacheCount = 0; // 本地缓存条数（设置页展示）

  // ---------- 历史存储策略 ----------
  /// 历史日报保留天数（0 = 永久保留，不清理）
  int retentionDays = PreferencesService.defaultRetentionDays;

  /// 当前库中日报总条数（设置页展示）
  int storedReportCount = 0;

  /// 存储占用概况（条数 + 估算占用空间，设置页展示）
  StorageStats storageStats = const StorageStats();

  // ---------- 评分（1-5 星） ----------
  int? todayRating; // 当前日报的评分（null=未评）
  final Map<int, int> ratingsByReport = {}; // reportId -> 最新评分

  // ---------- 复盘 / 推荐 ----------
  Map<String, int> keywordFeedbackCounts = {};
  List<KeywordSuggestion> suggestions = [];

  /// App 启动时初始化
  ///
  /// 健壮性要求：**任何单个步骤失败都不能阻断其余步骤**。
  /// 曾经此处是一条 try 包到底——只要 loadHistory 等任一环节抛异常，
  /// 后续（含关键词加载）全部被跳过，引导页会因「关键词为空」卡在第二步，
  /// 表现为「完成不了初始化、无法跳转」。现改为逐步隔离 + 分别记日志。
  Future<void> bootstrap() async {
    AppLog.enter(Layers.state, 'bootstrap');

    /// 逐步执行：失败只记日志，不影响后续步骤
    Future<void> step(String name, Future<void> Function() fn) async {
      try {
        await fn();
      } catch (e, st) {
        AppLog.fail(Layers.state, 'bootstrap·$name', e, st);
      }
    }

    // 关键词是引导页能否继续的前提，放在最前并单独隔离
    await step('loadKeywords', loadKeywords);
    // 保留策略需先于 loadHistory / 清理，否则会按默认值截断列表
    await step('loadRetention', loadRetention);
    // 阅读偏好需在渲染日报前就绪（详略模式、自动朗读）
    await step('loadReadingPrefs', loadReadingPrefs);
    await step('loadThemeMode', loadThemeMode);
    await step('loadTodayReport', loadTodayReport);
    await step('loadHistory', loadHistory);
    await step('loadFeedbackCounts', loadFeedbackCounts);
    await step('refreshRatings', _refreshRatings);
    await step('refreshSuggestionsCache', refreshSuggestionsCache);
    await step('refreshCacheInfo', refreshCacheInfo);
    // 以下为「设置页 / 数据与安全」展示用，失败不影响主流程
    await step('loadLearnMode', loadLearnMode);
    await step('loadWhitelist', loadWhitelist);
    await step('loadPendingWhitelist', loadPendingWhitelist);
    await step('refreshKeyFingerprint', refreshKeyFingerprint);

    // 启动后尝试智能预加载（不阻塞 bootstrap，后台执行）
    unawaited(_maybePreload());
    // 启动时按用户自定义保留天数清理历史（后台执行，不阻塞 UI）
    purgeExpiredNow().then((n) {
      if (kDebugMode && n > 0) {
        AppLog.info(Layers.state, 'bootstrap 自动清理过期记录 $n 条');
      }
    });
    AppLog.exit(Layers.state, 'bootstrap', '关键词 ${keywords.length} 个');
  }

  // ============================================================
  // 关键词管理（个性化闭环入口）
  // ============================================================

  Future<void> loadKeywords() async {
    AppLog.enter(Layers.state, 'loadKeywords');
    try {
      keywords = await AppLog.trace(
        Layers.db,
        'getAllKeywords',
        () => _db.getAllKeywords(),
      );
      notifyListeners();
      AppLog.exit(Layers.state, 'loadKeywords', '${keywords.length} 个');
    } catch (e, st) {
      AppLog.fail(Layers.state, 'loadKeywords', e, st);
      rethrow;
    }
  }

  Future<void> addKeyword(String kw) async {
    final trimmed = kw.trim();
    if (trimmed.isEmpty) return;
    AppLog.enter(Layers.state, 'addKeyword', trimmed);
    try {
      await AppLog.trace(
        Layers.db,
        'insertKeyword',
        () => _db.insertKeyword(UserKeyword(keyword: trimmed)),
      );
      await loadKeywords();
      AppLog.exit(Layers.state, 'addKeyword');
    } catch (e, st) {
      AppLog.fail(Layers.state, 'addKeyword', e, st);
      rethrow;
    }
  }

  Future<void> removeKeyword(String kw) async {
    AppLog.enter(Layers.state, 'removeKeyword', kw);
    try {
      await AppLog.trace(
        Layers.db,
        'deleteKeyword',
        () => _db.deleteKeyword(kw),
      );
      await loadKeywords();
      AppLog.exit(Layers.state, 'removeKeyword');
    } catch (e, st) {
      AppLog.fail(Layers.state, 'removeKeyword', e, st);
      rethrow;
    }
  }

  /// 管理页手动设置关键词权重（范围 -10~20）
  Future<void> setKeywordWeight(String keyword, int weight) async {
    AppLog.enter(Layers.state, 'setKeywordWeight', '$keyword=$weight');
    try {
      await AppLog.trace(
        Layers.db,
        'setKeywordWeight',
        () => _db.setKeywordWeight(keyword, weight),
      );
      await loadKeywords();
      AppLog.exit(Layers.state, 'setKeywordWeight');
    } catch (e, st) {
      AppLog.fail(Layers.state, 'setKeywordWeight', e, st);
      rethrow;
    }
  }

  Future<void> renameKeyword(String oldKw, String newKw) async {
    final trimmed = newKw.trim();
    if (trimmed.isEmpty || trimmed == oldKw) return;
    AppLog.enter(Layers.state, 'renameKeyword', '$oldKw→$trimmed');
    try {
      await AppLog.trace(
        Layers.db,
        'insertKeyword',
        () => _db.insertKeyword(UserKeyword(keyword: trimmed)),
      );
      await AppLog.trace(
        Layers.db,
        'deleteKeyword',
        () => _db.deleteKeyword(oldKw),
      );
      await loadKeywords();
      AppLog.exit(Layers.state, 'renameKeyword');
    } catch (e, st) {
      AppLog.fail(Layers.state, 'renameKeyword', e, st);
      rethrow;
    }
  }

  /// 按权重降序的关键词列表（传给 AI 生成日报）
  List<String> get keywordValues =>
      keywords.map((k) => k.keyword).toList(growable: false);

  // ============================================================
  // 日报生成与加载（在线生成 + 离线兜底）
  // ============================================================

  Future<void> loadTodayReport() async {
    AppLog.enter(Layers.state, 'loadTodayReport');
    try {
      final today = _todayStr();
      todayReport = await AppLog.trace(
        Layers.db,
        'getReportByDate',
        () => _db.getReportByDate(today),
        detail: today,
      );
      todayRating = todayReport?.id == null
          ? null
          : await AppLog.trace(
              Layers.db,
              'getRatingForReport',
              () => _db.getRatingForReport(todayReport!.id!),
            );
      _refreshTodayItems();
      notifyListeners();
      AppLog.exit(
        Layers.state,
        'loadTodayReport',
        todayReport == null ? '无' : '命中 id=${todayReport!.id}',
      );
    } catch (e, st) {
      AppLog.fail(Layers.state, 'loadTodayReport', e, st);
      rethrow;
    }
  }

  /// 流式生成今日日报，实时更新进度（供骨架屏/进度条消费）
  Future<void> generateTodayReport({bool forceRefresh = false}) async {
    AppLog.enter(
      Layers.state,
      'generateTodayReport',
      'forceRefresh=$forceRefresh',
    );
    isLoadingReport = true;
    reportError = null;
    todayFromCache = false;
    generationStage = '准备中…';
    generationCurrent = 0;
    generationTotal = 1;
    notifyListeners();

    DailyReport? result;
    try {
      // 当前编译模板与订阅方案：决定「用哪套规则/哪些源/哪种模板」编译
      String? templateId;
      String? subscriptionId;
      try {
        templateId = await PreferencesService.instance
            .getActiveEditorialTemplateId();
        subscriptionId = await PreferencesService.instance
            .getActiveSubscriptionId();
      } catch (e, st) {
        AppLog.fail(Layers.state, 'generateTodayReport·读取编译偏好', e, st);
      }
      await for (final step in _ai.generateDailyReportStream(
        keywords: keywordValues,
        feedbackContext: keywordFeedbackCounts,
        forceRefresh: forceRefresh,
        templateId: templateId,
        subscriptionId: subscriptionId,
      )) {
        generationStage = step.stage;
        generationCurrent = step.current;
        generationTotal = step.total;
        if (step.isError) reportError = step.errorMessage;
        if (step.report != null) {
          result = step.report;
          todayFromCache = step.fromCache;
        }
        notifyListeners();
      }
      if (result == null) throw Exception(reportError ?? '日报生成失败');

      final id = await AppLog.trace(
        Layers.db,
        'insertReport',
        () => _db.insertReport(result!),
      );
      final saved = result.copyWithId(id);
      // 多设备同步占位：本地生成后标记为待同步
      await AppLog.trace(
        Layers.db,
        'updateReportSyncStatus',
        () => _db.updateReportSyncStatus(id, 'pending'),
      );
      todayReport = saved;
      todayRating = null;
      offlineMode = false;
      _refreshTodayItems();
      // 自动学习：从新日报的来源中归纳域名规则（后台执行，失败不影响阅读）
      unawaited(learnDomainsFrom(saved));
      // 自动语音播报（用户开启后，生成完毕即朗读摘要）
      if (autoTts && saved.summary.isNotEmpty) {
        unawaited(
          TtsService.instance
              .speak('${saved.title}。${saved.summary}')
              .catchError((Object e, StackTrace st) {
                AppLog.fail(Layers.tts, 'autoSpeak', e, st);
              }),
        );
      }
      AppLog.exit(Layers.state, 'generateTodayReport', '成功 id=$id');
    } catch (e, st) {
      AppLog.fail(Layers.state, 'generateTodayReport', e, st);
      // 在线生成失败 → 离线兜底：基于本地缓存生成回顾版日报
      try {
        AppLog.warn(Layers.state, 'generateTodayReport 转离线兜底');
        final fallback = await _ai.generateOfflineReport();
        final id = await AppLog.trace(
          Layers.db,
          'insertReport',
          () => _db.insertReport(fallback),
        );
        todayReport = fallback.copyWithId(id);
        offlineMode = true;
        reportError = e.toString();
      } catch (e2, st2) {
        // 兜底也失败：记录并保留错误，UI 展示错误提示
        AppLog.fail(Layers.state, 'generateTodayReport 离线兜底也失败', e2, st2);
        reportError = e2.toString();
      }
    } finally {
      isLoadingReport = false;
      // 收尾刷新不应因单个查询失败而中断整个流程：各自捕获并记录
      try {
        await loadHistory();
      } catch (e, st) {
        AppLog.fail(Layers.state, 'generateTodayReport·loadHistory', e, st);
      }
      try {
        await _refreshRatings();
      } catch (e, st) {
        AppLog.fail(Layers.state, 'generateTodayReport·_refreshRatings', e, st);
      }
      try {
        await refreshCacheInfo();
      } catch (e, st) {
        AppLog.fail(
          Layers.state,
          'generateTodayReport·refreshCacheInfo',
          e,
          st,
        );
      }
      notifyListeners();
    }
  }

  // ============================================================
  // 智能缓存与预加载
  // ============================================================

  /// 刷新缓存条数（设置页展示用）
  Future<void> refreshCacheInfo() async {
    AppLog.enter(Layers.state, 'refreshCacheInfo');
    try {
      cacheCount = await AppLog.trace(
        Layers.db,
        'getCacheCount',
        () => _db.getCacheCount(),
      );
      notifyListeners();
      AppLog.exit(Layers.state, 'refreshCacheInfo', '$cacheCount 条');
    } catch (e, st) {
      AppLog.fail(Layers.state, 'refreshCacheInfo', e, st);
      rethrow;
    }
  }

  /// 清空全部生成缓存
  Future<void> clearCache() async {
    AppLog.enter(Layers.state, 'clearCache');
    try {
      await AppLog.trace(
        Layers.db,
        'clearReportCache',
        () => _db.clearReportCache(),
      );
      await refreshCacheInfo();
      AppLog.exit(Layers.state, 'clearCache');
    } catch (e, st) {
      AppLog.fail(Layers.state, 'clearCache', e, st);
      rethrow;
    }
  }

  /// 由设置页「立即预加载」等入口手动触发一次预加载
  Future<void> triggerPreload() => _maybePreload();

  /// 智能预加载：在符合条件时（已开启、已配置 Key、满足网络条件、今日尚无日报）
  /// 于后台生成今日日报并写入数据库，使首页打开即见，无需等待。
  /// 全程异常兜底，失败静默忽略，绝不影响主流程。
  Future<void> _maybePreload() async {
    AppLog.enter(Layers.state, '_maybePreload');
    if (isPreloading) {
      AppLog.exit(Layers.state, '_maybePreload', '已在进行，跳过');
      return;
    }
    final prefs = PreferencesService.instance;
    final enabled = await prefs.isPreloadEnabled();
    if (!enabled) {
      AppLog.exit(Layers.state, '_maybePreload', '未开启');
      return;
    }

    final config = await ApiKeyService.instance.load();
    if (config == null || !config.hasKey) {
      AppLog.exit(Layers.state, '_maybePreload', '未配置 Key');
      return; // 无 Key 无法生成
    }

    // 仅 WiFi 下预加载（省流量）
    if (await prefs.isPreloadWifiOnly()) {
      try {
        final results = await Connectivity().checkConnectivity();
        final onUnmetered =
            results.contains(ConnectivityResult.wifi) ||
            results.contains(ConnectivityResult.ethernet);
        if (!onUnmetered) {
          AppLog.exit(Layers.state, '_maybePreload', '非 WiFi 环境，跳过');
          return;
        }
      } catch (e, st) {
        AppLog.fail(Layers.state, '_maybePreload·网络探测', e, st);
        return; // 网络探测失败则保守跳过
      }
    }

    final today = _todayStr();
    if (await _db.getReportByDate(today) != null) {
      AppLog.exit(Layers.state, '_maybePreload', '今日已有，跳过');
      return; // 今日已有，无需预加载
    }

    isPreloading = true;
    notifyListeners();
    try {
      String? templateId;
      String? subscriptionId;
      try {
        templateId = await PreferencesService.instance
            .getActiveEditorialTemplateId();
        subscriptionId = await PreferencesService.instance
            .getActiveSubscriptionId();
      } catch (e, st) {
        AppLog.fail(Layers.state, '_maybePreload·读取编译偏好', e, st);
      }
      DailyReport? report;
      await for (final step in _ai.generateDailyReportStream(
        keywords: keywordValues,
        feedbackContext: keywordFeedbackCounts,
        forceRefresh: false,
        templateId: templateId,
        subscriptionId: subscriptionId,
      )) {
        if (step.report != null) report = step.report;
      }
      if (report != null) {
        final id = await AppLog.trace(
          Layers.db,
          'insertReport',
          () => _db.insertReport(report!),
        );
        await AppLog.trace(
          Layers.db,
          'updateReportSyncStatus',
          () => _db.updateReportSyncStatus(id, 'pending'),
        );
        // 若用户当前尚未看到今日日报，则直接展示预加载结果
        if (todayReport == null) {
          todayReport = report.copyWithId(id);
          todayRating = null;
          offlineMode = false;
          notifyListeners();
        }
        AppLog.exit(Layers.state, '_maybePreload', '完成 id=$id');
      } else {
        AppLog.exit(Layers.state, '_maybePreload', '未生成结果');
      }
    } catch (e, st) {
      // 预加载失败静默忽略（已记入日志）
      AppLog.fail(Layers.state, '_maybePreload', e, st);
    } finally {
      isPreloading = false;
      notifyListeners();
    }
  }

  // ============================================================
  // 历史存储与保留策略（用户自定义保留天数）
  // ============================================================

  /// 历史列表一次性加载上限，避免自定义「永久保留」后单次查询过大
  static const int _historyLoadCap = 500;

  /// 读取用户设置的保留天数（0 = 永久保留）
  Future<void> loadRetention() async {
    AppLog.enter(Layers.state, 'loadRetention');
    try {
      retentionDays = await AppLog.trace(
        Layers.pref,
        'getRetentionDays',
        () => PreferencesService.instance.getRetentionDays(),
      );
      await refreshStorageInfo();
      AppLog.exit(Layers.state, 'loadRetention', '保留 $retentionDays 天');
    } catch (e, st) {
      AppLog.fail(Layers.state, 'loadRetention', e, st);
      rethrow;
    }
  }

  /// 刷新已存日报条数与存储占用概况
  Future<void> refreshStorageInfo() async {
    AppLog.enter(Layers.state, 'refreshStorageInfo');
    try {
      storedReportCount = await AppLog.trace(
        Layers.db,
        'countReports',
        () => _db.countReports(),
      );
      storageStats = await AppLog.trace(
        Layers.db,
        'getStorageStats',
        () => _db.getStorageStats(),
      );
      notifyListeners();
      AppLog.exit(
        Layers.state,
        'refreshStorageInfo',
        '$storedReportCount 条 · ${storageStats.sizeText}',
      );
    } catch (e, st) {
      AppLog.fail(Layers.state, 'refreshStorageInfo', e, st);
      rethrow;
    }
  }

  /// 修改保留天数：持久化 + 立即按新策略清理 + 刷新历史列表。
  /// 返回本次被清理的条数，便于 UI 给出反馈。
  Future<int> setRetentionDays(int days) async {
    AppLog.enter(Layers.state, 'setRetentionDays', 'days=$days');
    try {
      final normalized = PreferencesService.normalizeRetentionDays(days);
      await AppLog.trace(
        Layers.pref,
        'saveRetentionDays',
        () => PreferencesService.instance.saveRetentionDays(normalized),
      );
      retentionDays = normalized;
      final purged = await purgeExpiredNow();
      await loadHistory();
      notifyListeners();
      AppLog.exit(
        Layers.state,
        'setRetentionDays',
        '保留 $retentionDays 天 · 清理 $purged 条',
      );
      return purged;
    } catch (e, st) {
      AppLog.fail(Layers.state, 'setRetentionDays', e, st);
      rethrow;
    }
  }

  /// 立即按当前保留策略清理过期日报与过期生成缓存（收藏的日报豁免）
  ///
  /// 全程异常兜底：清理属于维护性动作，任何数据库异常都不应冒泡打断
  /// 启动流程（bootstrap 会调用它）或设置页交互，失败仅记录并返回 0。
  Future<int> purgeExpiredNow() async {
    AppLog.enter(Layers.state, 'purgeExpiredNow', '保留 $retentionDays 天');
    try {
      final n = await AppLog.trace(
        Layers.db,
        'purgeExpiredRecords',
        () => _db.purgeExpiredRecords(retentionDays: retentionDays),
      );
      // 日报都超期了，对应日期的生成缓存同样无意义，一并清掉
      await AppLog.trace(
        Layers.db,
        'purgeExpiredCache',
        () => _db.purgeExpiredCache(retentionDays: retentionDays),
      );
      await refreshStorageInfo();
      AppLog.exit(Layers.state, 'purgeExpiredNow', '清理 $n 条');
      return n;
    } catch (e, st) {
      AppLog.fail(Layers.state, 'purgeExpiredNow', e, st);
      return 0;
    }
  }

  // ============================================================
  // 用户反馈（动态权重闭环核心）
  // ============================================================

  /// 提交反馈：写入反馈表 + 动态调整关键词权重
  Future<void> submitFeedback(
    int reportId,
    String keyword,
    FeedbackType type,
  ) async {
    AppLog.enter(Layers.state, 'submitFeedback', '$reportId/$keyword/$type');
    try {
      await AppLog.trace(
        Layers.db,
        'insertFeedback',
        () => _db.insertFeedback(
          UserFeedback(
            reportId: reportId,
            keyword: keyword,
            feedbackType: type,
          ),
        ),
      );
      await AppLog.trace(
        Layers.db,
        'updateKeywordWeight',
        () => _db.updateKeywordWeight(keyword, type.weightDelta),
      );
      await Future.wait([loadKeywords(), loadFeedbackCounts()]);
      AppLog.exit(Layers.state, 'submitFeedback');
    } catch (e, st) {
      AppLog.fail(Layers.state, 'submitFeedback', e, st);
      rethrow;
    }
  }

  Future<void> loadFeedbackCounts() async {
    AppLog.enter(Layers.state, 'loadFeedbackCounts');
    try {
      keywordFeedbackCounts = await AppLog.trace(
        Layers.db,
        'keywordFeedbackCounts',
        () => _db.keywordFeedbackCounts(),
      );
      AppLog.exit(
        Layers.state,
        'loadFeedbackCounts',
        '${keywordFeedbackCounts.length} 个关键词',
      );
    } catch (e, st) {
      AppLog.fail(Layers.state, 'loadFeedbackCounts', e, st);
      rethrow;
    }
  }

  // ============================================================
  // 日报质量评分（1-5 星）
  // ============================================================

  Future<void> submitRating(int rating) async {
    if (todayReport?.id == null) return;
    AppLog.enter(Layers.state, 'submitRating', 'rating=$rating');
    try {
      await AppLog.trace(
        Layers.db,
        'insertRating',
        () => _db.insertRating(todayReport!.id!, rating),
      );
      todayRating = rating;
      ratingsByReport[todayReport!.id!] = rating;
      notifyListeners();
      AppLog.exit(Layers.state, 'submitRating');
    } catch (e, st) {
      AppLog.fail(Layers.state, 'submitRating', e, st);
      rethrow;
    }
  }

  Future<void> _refreshRatings() async {
    AppLog.enter(Layers.state, '_refreshRatings');
    final map = <int, int>{};
    final ids = <int>{};
    if (todayReport?.id != null) ids.add(todayReport!.id!);
    for (final r in history) {
      if (r.id != null) ids.add(r.id!);
    }
    try {
      for (final id in ids) {
        final r = await AppLog.trace(
          Layers.db,
          'getRatingForReport',
          () => _db.getRatingForReport(id),
          detail: 'id=$id',
        );
        if (r != null) map[id] = r;
      }
      ratingsByReport
        ..clear()
        ..addAll(map);
      if (todayReport?.id != null) {
        todayRating = ratingsByReport[todayReport!.id];
      }
      notifyListeners();
      AppLog.exit(Layers.state, '_refreshRatings', '${ids.length} 条');
    } catch (e, st) {
      AppLog.fail(Layers.state, '_refreshRatings', e, st);
      rethrow;
    }
  }

  // ============================================================
  // 关键词自动发现（基于阅读历史共现）
  // ============================================================

  Future<void> refreshSuggestions() async {
    AppLog.enter(Layers.state, 'refreshSuggestions');
    try {
      suggestions = await AppLog.trace(
        Layers.ai,
        'suggestKeywords',
        () => _ai.suggestKeywords(),
      );
      await AppLog.trace(
        Layers.db,
        'replaceSuggestions',
        () => _db.replaceSuggestions(suggestions),
      );
      notifyListeners();
      AppLog.exit(
        Layers.state,
        'refreshSuggestions',
        '${suggestions.length} 条',
      );
    } catch (e, st) {
      AppLog.fail(Layers.state, 'refreshSuggestions', e, st);
      rethrow;
    }
  }

  Future<void> refreshSuggestionsCache() async {
    AppLog.enter(Layers.state, 'refreshSuggestionsCache');
    try {
      suggestions = await AppLog.trace(
        Layers.db,
        'getSuggestions',
        () => _db.getSuggestions(),
      );
      AppLog.exit(
        Layers.state,
        'refreshSuggestionsCache',
        '${suggestions.length} 条',
      );
    } catch (e, st) {
      AppLog.fail(Layers.state, 'refreshSuggestionsCache', e, st);
      rethrow;
    }
  }

  Future<void> acceptSuggestion(String keyword) async {
    AppLog.enter(Layers.state, 'acceptSuggestion', keyword);
    try {
      await addKeyword(keyword);
      suggestions = suggestions.where((s) => s.keyword != keyword).toList();
      await AppLog.trace(
        Layers.db,
        'replaceSuggestions',
        () => _db.replaceSuggestions(suggestions),
      );
      notifyListeners();
      AppLog.exit(Layers.state, 'acceptSuggestion');
    } catch (e, st) {
      AppLog.fail(Layers.state, 'acceptSuggestion', e, st);
      rethrow;
    }
  }

  Future<void> dismissSuggestion(String keyword) async {
    AppLog.enter(Layers.state, 'dismissSuggestion', keyword);
    try {
      suggestions = suggestions.where((s) => s.keyword != keyword).toList();
      await AppLog.trace(
        Layers.db,
        'replaceSuggestions',
        () => _db.replaceSuggestions(suggestions),
      );
      notifyListeners();
      AppLog.exit(Layers.state, 'dismissSuggestion');
    } catch (e, st) {
      AppLog.fail(Layers.state, 'dismissSuggestion', e, st);
      rethrow;
    }
  }

  // ============================================================
  // 历史与收藏
  // ============================================================

  Future<void> loadHistory() async {
    // 保留期越长，可回看的历史越多；上限防止「永久保留」时单次拉取过大
    final limit = retentionDays <= 0
        ? _historyLoadCap
        : retentionDays.clamp(30, _historyLoadCap).toInt();
    AppLog.enter(Layers.state, 'loadHistory', 'limit=$limit');
    try {
      history = await AppLog.trace(
        Layers.db,
        'getReportHistory',
        () => _db.getReportHistory(limit: limit),
        detail: 'limit=$limit',
      );
      notifyListeners();
      AppLog.exit(Layers.state, 'loadHistory', '${history.length} 条');
    } catch (e, st) {
      AppLog.fail(Layers.state, 'loadHistory', e, st);
      rethrow;
    }
  }

  Future<List<DailyReport>> searchHistory(String query) {
    AppLog.enter(Layers.state, 'searchHistory', query);
    // 不在此处 try/catch：交由调用方（历史页）处理错误，但先打点便于追踪
    return AppLog.trace(
      Layers.db,
      'searchReports',
      () => _db.searchReports(query),
      detail: query,
    );
  }

  Future<void> toggleFavorite(DailyReport report) async {
    if (report.id == null) return;
    AppLog.enter(Layers.state, 'toggleFavorite', 'id=${report.id}');
    try {
      await AppLog.trace(
        Layers.db,
        'toggleFavorite',
        () => _db.toggleFavorite(report.id!, !report.isFavorite),
      );
      await Future.wait([loadTodayReport(), loadHistory()]);
      AppLog.exit(Layers.state, 'toggleFavorite');
    } catch (e, st) {
      AppLog.fail(Layers.state, 'toggleFavorite', e, st);
      rethrow;
    }
  }

  // ============================================================
  // 阅读体验：结构化新闻条目 / 输出详略 / 自动朗读
  // ============================================================

  /// 把今日日报正文结构化成新闻条目（纯本地解析，不涉及网络与数据库）
  void _refreshTodayItems() {
    final r = todayReport;
    todayItems = r == null ? const <NewsItem>[] : ReportParser.parse(r);
  }

  /// 按 id 查找今日条目（新闻详情页路由回查用）
  NewsItem? findTodayItem(String id) => ReportParser.findById(todayItems, id);

  Future<void> loadReadingPrefs() async {
    AppLog.enter(Layers.state, 'loadReadingPrefs');
    try {
      final prefs = PreferencesService.instance;
      detailLevel = await prefs.getDetailLevel();
      autoTts = await prefs.isAutoTts();
      notifyListeners();
      AppLog.exit(
        Layers.state,
        'loadReadingPrefs',
        '${ReportDetailLevel.label(detailLevel)} · autoTts=$autoTts',
      );
    } catch (e, st) {
      AppLog.fail(Layers.state, 'loadReadingPrefs', e, st);
    }
  }

  Future<void> setDetailLevel(String level) async {
    final normalized = ReportDetailLevel.normalize(level);
    if (normalized == detailLevel) return;
    detailLevel = normalized;
    notifyListeners();
    try {
      await PreferencesService.instance.saveDetailLevel(normalized);
    } catch (e, st) {
      AppLog.fail(Layers.state, 'setDetailLevel', e, st);
    }
  }

  Future<void> loadThemeMode() async {
    try {
      themeMode = await PreferencesService.instance.getThemeMode();
      notifyListeners();
      AppLog.exit(Layers.state, 'loadThemeMode', themeMode);
    } catch (e, st) {
      AppLog.fail(Layers.state, 'loadThemeMode', e, st);
    }
  }

  /// 切换主题：system=跟随系统明暗，light/dark=强制
  Future<void> setThemeMode(String mode) async {
    final normalized = AppThemeMode.normalize(mode);
    if (normalized == themeMode) return;
    themeMode = normalized;
    notifyListeners();
    try {
      await PreferencesService.instance.setThemeMode(normalized);
    } catch (e, st) {
      AppLog.fail(Layers.state, 'setThemeMode', e, st);
    }
  }

  Future<void> setAutoTts(bool enabled) async {
    autoTts = enabled;
    notifyListeners();
    try {
      await PreferencesService.instance.setAutoTts(enabled);
      if (!enabled) await TtsService.instance.stop();
    } catch (e, st) {
      AppLog.fail(Layers.state, 'setAutoTts', e, st);
    }
  }

  // ============================================================
  // 数据与安全：域名白名单
  // ============================================================

  /// 全量白名单条目（含已停用），「数据与安全」页展示明细
  List<DomainWhitelistEntry> whitelist = [];

  Future<void> loadWhitelist() async {
    AppLog.enter(Layers.state, 'loadWhitelist');
    try {
      whitelist = await AppLog.trace(
        Layers.db,
        'getAllWhitelistEntries',
        () => _db.getAllWhitelistEntries(),
      );
      // 待确认建议是全量规则的子集，直接派生，避免多一次数据库往返
      pendingWhitelist = whitelist
          .where((e) => e.status == WhitelistStatus.pending)
          .toList();
      notifyListeners();
      AppLog.exit(
        Layers.state,
        'loadWhitelist',
        '${whitelist.length} 条 / 待确认 ${pendingWhitelist.length} 条',
      );
    } catch (e, st) {
      AppLog.fail(Layers.state, 'loadWhitelist', e, st);
    }
  }

  Future<int> addWhitelist(String pattern) async {
    AppLog.enter(Layers.state, 'addWhitelist', pattern);
    try {
      final n = await AppLog.trace(
        Layers.db,
        'addWhitelistEntry',
        () => _db.addWhitelistEntry(pattern.trim()),
        detail: pattern,
      );
      await loadWhitelist();
      AppLog.exit(Layers.state, 'addWhitelist', '影响 $n 行');
      return n;
    } catch (e, st) {
      AppLog.fail(Layers.state, 'addWhitelist', e, st);
      return 0;
    }
  }

  Future<int> removeWhitelist(int id) async {
    AppLog.enter(Layers.state, 'removeWhitelist', 'id=$id');
    try {
      final n = await AppLog.trace(
        Layers.db,
        'removeWhitelistEntry',
        () => _db.removeWhitelistEntry(id),
      );
      await loadWhitelist();
      AppLog.exit(Layers.state, 'removeWhitelist', '删除 $n 行');
      return n;
    } catch (e, st) {
      AppLog.fail(Layers.state, 'removeWhitelist', e, st);
      return 0;
    }
  }

  Future<int> setWhitelistActive(int id, bool active) async {
    AppLog.enter(Layers.state, 'setWhitelistActive', 'id=$id active=$active');
    try {
      final n = await AppLog.trace(
        Layers.db,
        'setWhitelistEntryActive',
        () => _db.setWhitelistEntryActive(id, active),
      );
      await loadWhitelist();
      AppLog.exit(Layers.state, 'setWhitelistActive', '更新 $n 行');
      return n;
    } catch (e, st) {
      AppLog.fail(Layers.state, 'setWhitelistActive', e, st);
      return 0;
    }
  }

  // ============================================================
  // 数据与安全：域名白名单自动学习
  // ============================================================

  /// 自动学习模式：off / confirm / auto
  String learnMode = WhitelistLearnMode.confirm;

  /// 待用户确认的学习建议
  List<DomainWhitelistEntry> pendingWhitelist = [];

  Future<void> loadLearnMode() async {
    AppLog.enter(Layers.state, 'loadLearnMode');
    try {
      learnMode = await PreferencesService.instance.getWhitelistLearnMode();
      notifyListeners();
      AppLog.exit(Layers.state, 'loadLearnMode', learnMode);
    } catch (e, st) {
      AppLog.fail(Layers.state, 'loadLearnMode', e, st);
    }
  }

  Future<void> setLearnMode(String mode) async {
    final normalized = WhitelistLearnMode.normalize(mode);
    learnMode = normalized;
    notifyListeners();
    try {
      await PreferencesService.instance.setWhitelistLearnMode(normalized);
    } catch (e, st) {
      AppLog.fail(Layers.state, 'setLearnMode', e, st);
    }
  }

  Future<void> loadPendingWhitelist() async {
    try {
      pendingWhitelist = await AppLog.trace(
        Layers.db,
        'getPendingWhitelist',
        () => _db.getPendingWhitelistEntries(),
      );
      notifyListeners();
      AppLog.exit(
        Layers.state,
        'loadPendingWhitelist',
        '${pendingWhitelist.length} 条',
      );
    } catch (e, st) {
      AppLog.fail(Layers.state, 'loadPendingWhitelist', e, st);
    }
  }

  /// 用户放行一条学习建议
  Future<void> approveLearnedDomain(DomainWhitelistEntry e) async {
    if (e.id == null) return;
    AppLog.enter(Layers.state, 'approveLearnedDomain', e.domainPattern);
    try {
      await AppLog.trace(
        Layers.db,
        'setWhitelistEntryStatus',
        () => _db.setWhitelistEntryStatus(e.id!, WhitelistStatus.active),
      );
      await DomainSecurityService.instance.refreshCache();
      await loadWhitelist();
      await loadPendingWhitelist();
    } catch (err, st) {
      AppLog.fail(Layers.state, 'approveLearnedDomain', err, st);
    }
  }

  /// 用户拒绝一条学习建议（之后不再重复建议）
  Future<void> rejectLearnedDomain(DomainWhitelistEntry e) async {
    if (e.id == null) return;
    AppLog.enter(Layers.state, 'rejectLearnedDomain', e.domainPattern);
    try {
      await AppLog.trace(
        Layers.db,
        'setWhitelistEntryStatus',
        () => _db.setWhitelistEntryStatus(e.id!, WhitelistStatus.rejected),
      );
      await loadWhitelist();
      await loadPendingWhitelist();
    } catch (err, st) {
      AppLog.fail(Layers.state, 'rejectLearnedDomain', err, st);
    }
  }

  /// 从一篇日报中自动学习域名规则（生成成功后后台调用）
  Future<void> learnDomainsFrom(DailyReport report) async {
    AppLog.enter(Layers.state, 'learnDomainsFrom', report.reportDate);
    try {
      final outcome = await WhitelistLearningService.instance.learnFromReport(
        report,
      );
      AppLog.info(Layers.state, '学习结果：$outcome');
      if (outcome.pending > 0 || outcome.approved > 0) {
        await loadPendingWhitelist();
        await loadWhitelist();
      }
    } catch (e, st) {
      AppLog.fail(Layers.state, 'learnDomainsFrom', e, st);
    }
  }

  // ============================================================
  // 数据与安全：密钥存储说明（指纹仅用于校验，不落明文）
  // ============================================================

  /// 已保存密钥的 SHA-256 短指纹（null = 未配置）
  String? keyFingerprint;

  Future<void> refreshKeyFingerprint() async {
    AppLog.enter(Layers.state, 'refreshKeyFingerprint');
    try {
      keyFingerprint = await ApiKeyService.instance.fingerprint();
      notifyListeners();
      AppLog.exit(Layers.state, 'refreshKeyFingerprint', '$keyFingerprint');
    } catch (e, st) {
      AppLog.fail(Layers.state, 'refreshKeyFingerprint', e, st);
    }
  }

  String _todayStr() {
    final now = DateTime.now();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }
}

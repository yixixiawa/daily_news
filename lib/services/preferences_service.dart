import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/domain_whitelist_entry.dart';

/// 轻量偏好存储（首次启动标记、每日推送时间等）
///
/// 统一收口 key，避免各处散落字符串常量导致读写不一致。
class PreferencesService {
  PreferencesService._();
  static final PreferencesService instance = PreferencesService._();

  static const _onboardingDoneKey = 'onboarding_done';
  static const _pushTimeKey = 'daily_push_time';
  static const _pushEndKey = 'daily_push_end';
  static const _pushEnabledKey = 'daily_push_enabled';
  static const _silentEnabledKey = 'silent_enabled';
  static const _silentStartKey = 'silent_start';
  static const _silentEndKey = 'silent_end';
  static const _preloadEnabledKey = 'preload_enabled';
  static const _preloadWifiOnlyKey = 'preload_wifi_only';
  static const _retentionDaysKey = 'retention_days';
  static const _detailLevelKey = 'report_detail_level';
  static const _autoTtsKey = 'auto_tts';
  static const _whitelistLearnModeKey = 'whitelist_learn_mode';
  static const _themeModeKey = 'app_theme_mode';
  static const _activeTemplateKey = 'active_editorial_template_id';
  static const _activeSubscriptionKey = 'active_subscription_id';
  static const TimeOfDay defaultPushTime = TimeOfDay(hour: 8, minute: 0);

  /// 默认静默时段 22:00 - 07:00
  static const TimeOfDay defaultSilentStart = TimeOfDay(hour: 22, minute: 0);
  static const TimeOfDay defaultSilentEnd = TimeOfDay(hour: 7, minute: 0);

  /// 历史日报默认保留天数
  static const int defaultRetentionDays = 30;

  /// 0 表示「永久保留」，不做任何过期清理
  static const int retentionForever = 0;
  static const int minRetentionDays = 1;
  static const int maxRetentionDays = 3650;

  /// 设置页快捷预设（最后一项 0 为永久保留）
  static const List<int> retentionOptions = [7, 30, 90, 180, 365, 0];

  /// 分钟数（用于时段比较）
  static int toMinutes(TimeOfDay t) => t.hour * 60 + t.minute;

  // ---------- 首次启动引导 ----------

  Future<bool> isOnboardingDone() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_onboardingDoneKey) ?? false;
  }

  Future<void> setOnboardingDone(bool done) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_onboardingDoneKey, done);
  }

  // ---------- 每日推送时间 ----------

  Future<TimeOfDay> getPushTime() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_pushTimeKey);
    if (saved == null) return defaultPushTime;
    final parts = saved.split(':');
    if (parts.length != 2) return defaultPushTime;
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (h == null || m == null) return defaultPushTime;
    return TimeOfDay(hour: h.clamp(0, 23), minute: m.clamp(0, 59));
  }

  Future<void> savePushTime(TimeOfDay time) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_pushTimeKey, '${time.hour}:${time.minute}');
  }

  /// 推送时段结束时间（可选，形成"时段窗口"）
  Future<TimeOfDay?> getPushEnd() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_pushEndKey);
    if (saved == null) return null;
    final parts = saved.split(':');
    if (parts.length != 2) return null;
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (h == null || m == null) return null;
    return TimeOfDay(hour: h, minute: m);
  }

  Future<void> savePushEnd(TimeOfDay? time) async {
    final prefs = await SharedPreferences.getInstance();
    if (time == null) {
      await prefs.remove(_pushEndKey);
    } else {
      await prefs.setString(_pushEndKey, '${time.hour}:${time.minute}');
    }
  }

  // ---------- 静默模式（特定时段不打扰） ----------

  Future<bool> isSilentEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_silentEnabledKey) ?? false;
  }

  Future<void> setSilentEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_silentEnabledKey, enabled);
  }

  /// 返回静默起止时间；若任一为 null 视为未配置
  Future<(TimeOfDay, TimeOfDay)?> getSilentWindow() async {
    final prefs = await SharedPreferences.getInstance();
    final s = prefs.getString(_silentStartKey);
    final e = prefs.getString(_silentEndKey);
    if (s == null || e == null) return null;
    TimeOfDay? parse(String v) {
      final p = v.split(':');
      if (p.length != 2) return null;
      final h = int.tryParse(p[0]);
      final m = int.tryParse(p[1]);
      if (h == null || m == null) return null;
      return TimeOfDay(hour: h, minute: m);
    }

    final start = parse(s);
    final end = parse(e);
    if (start == null || end == null) return null;
    return (start, end);
  }

  Future<void> saveSilentWindow(TimeOfDay start, TimeOfDay end) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_silentStartKey, '${start.hour}:${start.minute}');
    await prefs.setString(_silentEndKey, '${end.hour}:${end.minute}');
  }

  // ---------- 推送开关 ----------

  Future<bool> isPushEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_pushEnabledKey) ?? true;
  }

  Future<void> setPushEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_pushEnabledKey, enabled);
  }

  // ---------- 智能预加载 ----------
  // 默认开启：启动后/WiFi 下提前生成今日日报缓存。

  Future<bool> isPreloadEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_preloadEnabledKey) ?? true;
  }

  Future<void> setPreloadEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_preloadEnabledKey, enabled);
  }

  Future<bool> isPreloadWifiOnly() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_preloadWifiOnlyKey) ?? true;
  }

  Future<void> setPreloadWifiOnly(bool wifiOnly) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_preloadWifiOnlyKey, wifiOnly);
  }

  // ---------- 历史日报保留时长 ----------
  // 0 = 永久保留；其余按天保留，超出部分在启动时/修改设置时清理（收藏的日报豁免）。

  Future<int> getRetentionDays() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getInt(_retentionDaysKey);
    if (saved == null) return defaultRetentionDays;
    return normalizeRetentionDays(saved);
  }

  Future<void> saveRetentionDays(int days) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_retentionDaysKey, normalizeRetentionDays(days));
  }

  /// 把任意输入收敛到合法区间：0 保留原义（永久），其余 clamp 到 1~3650。
  static int normalizeRetentionDays(int days) {
    if (days == retentionForever) return retentionForever;
    return days.clamp(minRetentionDays, maxRetentionDays).toInt();
  }

  // ---------- 阅读体验：输出详略 / 自动朗读 ----------

  /// 日报输出详略：brief = 精简（仅要点卡片），detailed = 详细（完整正文）
  Future<String> getDetailLevel() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_detailLevelKey) ?? ReportDetailLevel.detailed;
  }

  Future<void> saveDetailLevel(String level) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_detailLevelKey, ReportDetailLevel.normalize(level));
  }

  /// 生成完成后是否自动语音播报摘要
  Future<bool> isAutoTts() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_autoTtsKey) ?? false;
  }

  Future<void> setAutoTts(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_autoTtsKey, enabled);
  }

  // ---------- 域名白名单自动学习模式 ----------
  // off=不学习 / confirm=仅提示确认（默认）/ auto=达阈值自动放行

  Future<String> getWhitelistLearnMode() async {
    final prefs = await SharedPreferences.getInstance();
    return WhitelistLearnMode.normalize(
      prefs.getString(_whitelistLearnModeKey) ?? WhitelistLearnMode.confirm,
    );
  }

  Future<void> setWhitelistLearnMode(String mode) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _whitelistLearnModeKey,
      WhitelistLearnMode.normalize(mode),
    );
  }

  // ---------- 主题模式 ----------
  // system=跟随系统（默认）/ light=浅色 / dark=深色

  Future<String> getThemeMode() async {
    final prefs = await SharedPreferences.getInstance();
    return AppThemeMode.normalize(
      prefs.getString(_themeModeKey) ?? AppThemeMode.system,
    );
  }

  Future<void> setThemeMode(String mode) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_themeModeKey, AppThemeMode.normalize(mode));
  }

  // ---------- 当前编译模板 / 订阅方案（P4 起用于日报编译） ----------

  /// 当前默认编译模板 ID（默认「新闻简报」）
  Future<String> getActiveEditorialTemplateId() async {
    final prefs = await SharedPreferences.getInstance();
    final v = prefs.getString(_activeTemplateKey)?.trim();
    return (v == null || v.isEmpty) ? 'news_brief' : v;
  }

  Future<void> setActiveEditorialTemplateId(String templateId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_activeTemplateKey, templateId);
  }

  /// 当前选中的订阅方案；null 表示使用全部启用的信息源
  Future<String?> getActiveSubscriptionId() async {
    final prefs = await SharedPreferences.getInstance();
    final v = prefs.getString(_activeSubscriptionKey)?.trim();
    return (v == null || v.isEmpty) ? null : v;
  }

  Future<void> setActiveSubscriptionId(String? subscriptionId) async {
    final prefs = await SharedPreferences.getInstance();
    if (subscriptionId == null || subscriptionId.trim().isEmpty) {
      await prefs.remove(_activeSubscriptionKey);
    } else {
      await prefs.setString(_activeSubscriptionKey, subscriptionId.trim());
    }
  }
}

/// 应用主题模式
class AppThemeMode {
  /// 跟随系统明暗（默认）
  static const String system = 'system';
  static const String light = 'light';
  static const String dark = 'dark';

  static const List<String> values = [system, light, dark];

  static String normalize(String v) => values.contains(v) ? v : system;

  static String label(String v) => switch (normalize(v)) {
    light => '始终浅色',
    dark => '始终深色',
    _ => '跟随系统',
  };

  /// 转换为 Flutter 的 ThemeMode
  static ThemeMode toThemeMode(String v) => switch (normalize(v)) {
    light => ThemeMode.light,
    dark => ThemeMode.dark,
    _ => ThemeMode.system,
  };
}

/// 日报输出详略级别
class ReportDetailLevel {
  /// 精简：每条新闻只给一句话要点
  static const String brief = 'brief';

  /// 详细：完整正文 + Markdown 渲染
  static const String detailed = 'detailed';

  static const List<String> values = [brief, detailed];

  static String normalize(String v) => values.contains(v) ? v : detailed;

  static bool isBrief(String v) => normalize(v) == brief;

  static String label(String v) => isBrief(v) ? '精简' : '详细';
}

/// 保留天数的展示文案（0 → 永久保留）
String formatRetentionDays(int days) =>
    days == PreferencesService.retentionForever ? '永久保留' : '$days 天';

/// TimeOfDay 格式化工具（HH:mm）
String formatTimeOfDay(TimeOfDay t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

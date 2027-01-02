import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/log.dart';
import '../core/responsive.dart';
import '../models/domain_whitelist_entry.dart';
import '../models/storage_stats.dart';
import '../providers/app_state.dart';
import '../services/api_key_service.dart';
import '../services/database_service.dart';
import '../services/notification_service.dart';
import '../services/preferences_service.dart';
import '../widgets/keyword_chip_editor.dart';
import 'api_key_settings_screen.dart';
import 'editorial_template_screen.dart';
import 'keyword_management_screen.dart';
import 'log_viewer_screen.dart';
import 'source_management_screen.dart';
import 'subscription_management_screen.dart';
import 'whitelist_screen.dart';

/// 设置页：关键词管理 / 推送时间自定义 / 历史保留说明
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, this.onResetOnboarding});

  /// 由根路由注入：重置后重新判定是否显示引导页
  final VoidCallback? onResetOnboarding;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  /// 保留时长选择器中「自定义天数」的哨兵值（不可能是合法天数）
  static const int _customRetentionValue = -1;

  TimeOfDay _pushTime = PreferencesService.defaultPushTime;
  TimeOfDay? _pushEnd;
  bool _pushEnabled = true;
  bool _silentEnabled = false;
  TimeOfDay _silentStart = PreferencesService.defaultSilentStart;
  TimeOfDay _silentEnd = PreferencesService.defaultSilentEnd;
  bool _loading = true;
  String _apiKeySummary = '未配置';
  bool _preloadEnabled = true;
  bool _preloadWifiOnly = true;
  int _cacheCount = 0;
  int _retentionDays = PreferencesService.defaultRetentionDays;
  int _storedCount = 0;
  StorageStats _stats = const StorageStats();

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  Future<void> _loadSettings() async {
    final prefs = PreferencesService.instance;
    final time = await prefs.getPushTime();
    final enabled = await prefs.isPushEnabled();
    final end = await prefs.getPushEnd();
    final silentEnabled = await prefs.isSilentEnabled();
    final silentWindow = await prefs.getSilentWindow();
    final preloadEnabled = await prefs.isPreloadEnabled();
    final preloadWifiOnly = await prefs.isPreloadWifiOnly();
    final cacheCount = await DatabaseService.instance.getCacheCount();
    final retentionDays = await prefs.getRetentionDays();
    final stats = await DatabaseService.instance.getStorageStats();
    final config = await ApiKeyService.instance.load();
    if (!mounted) return;
    setState(() {
      _pushTime = time;
      _pushEnd = end;
      _pushEnabled = enabled;
      _silentEnabled = silentEnabled;
      if (silentWindow != null) {
        _silentStart = silentWindow.$1;
        _silentEnd = silentWindow.$2;
      }
      _apiKeySummary = config == null
          ? '未配置'
          : '${config.provider.name} · ${config.maskedKey}';
      _preloadEnabled = preloadEnabled;
      _preloadWifiOnly = preloadWifiOnly;
      _cacheCount = cacheCount;
      _retentionDays = retentionDays;
      _stats = stats;
      _storedCount = stats.reports;
      _loading = false;
    });
  }

  Future<void> _pickPushTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _pushTime,
      helpText: '选择每日日报推送时间',
    );
    if (picked == null || !mounted) return;

    setState(() => _pushTime = picked);
    await PreferencesService.instance.savePushTime(picked);

    // 重新设置每日定时推送（仅在开关打开时生效）
    if (_pushEnabled) {
      await NotificationService.instance.scheduleDailyReport(
        hour: picked.hour,
        minute: picked.minute,
      );
    }

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已设置每日 ${formatTimeOfDay(picked)} 推送日报')),
    );
  }

  /// 打开第三方 API Key 配置页，返回后刷新摘要
  Future<void> _openApiKeySettings() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const ApiKeySettingsScreen()),
    );
    final config = await ApiKeyService.instance.load();
    if (!mounted) return;
    setState(() {
      _apiKeySummary = config == null
          ? '未配置'
          : '${config.provider.name} · ${config.maskedKey}';
    });
  }

  Future<void> _togglePush(bool value) async {
    setState(() => _pushEnabled = value);
    await PreferencesService.instance.setPushEnabled(value);
    if (value) {
      await NotificationService.instance.scheduleDailyReport(
        hour: _pushTime.hour,
        minute: _pushTime.minute,
      );
    } else {
      await NotificationService.instance.cancelDailyReport();
    }
  }

  Future<void> _pickPushEnd() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _pushEnd ?? const TimeOfDay(hour: 9, minute: 0),
      helpText: '选择推送时段结束时间',
    );
    if (picked == null || !mounted) return;
    setState(() => _pushEnd = picked);
    await PreferencesService.instance.savePushEnd(picked);
    if (_pushEnabled) {
      await NotificationService.instance.scheduleDailyReport(
        hour: _pushTime.hour,
        minute: _pushTime.minute,
      );
    }
  }

  Future<void> _toggleSilent(bool value) async {
    setState(() => _silentEnabled = value);
    await PreferencesService.instance.setSilentEnabled(value);
    if (_pushEnabled) {
      await NotificationService.instance.scheduleDailyReport(
        hour: _pushTime.hour,
        minute: _pushTime.minute,
      );
    }
  }

  Future<void> _pickSilentStart() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _silentStart,
      helpText: '静默开始时间',
    );
    if (picked == null || !mounted) return;
    setState(() => _silentStart = picked);
    await _saveSilentWindow();
  }

  Future<void> _pickSilentEnd() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _silentEnd,
      helpText: '静默结束时间',
    );
    if (picked == null || !mounted) return;
    setState(() => _silentEnd = picked);
    await _saveSilentWindow();
  }

  Future<void> _saveSilentWindow() async {
    await PreferencesService.instance.saveSilentWindow(
      _silentStart,
      _silentEnd,
    );
  }

  Future<void> _togglePreload(bool value) async {
    setState(() => _preloadEnabled = value);
    await PreferencesService.instance.setPreloadEnabled(value);
    if (value && !_preloadWifiOnly && mounted) {
      // 开启后立即尝试一次预加载（不阻塞）
      context.read<AppState>().triggerPreload();
    }
  }

  Future<void> _togglePreloadWifiOnly(bool value) async {
    setState(() => _preloadWifiOnly = value);
    await PreferencesService.instance.setPreloadWifiOnly(value);
  }

  Future<void> _clearCache() async {
    final confirmed =
        await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('清除本地缓存？'),
            content: Text(
              '将删除已缓存的 $_cacheCount 条日报生成结果。'
              '下次生成会重新调用 AI（消耗 Token）。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('清除'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !mounted) return;
    AppLog.enter(Layers.ui, 'Settings·清除缓存');
    await context.read<AppState>().clearCache();
    if (!mounted) return;
    setState(() => _cacheCount = 0);
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('已清除本地缓存')));
  }

  Future<void> _preloadNow() async {
    AppLog.enter(Layers.ui, 'Settings·立即预加载');
    context.read<AppState>().triggerPreload();
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('已在后台开始预加载今日日报')));
  }

  /// 密钥存储说明（回答「密钥是否哈希加密」）
  ///
  /// 结论：密钥以**系统级加密**保存（Android Keystore / iOS Keychain /
  /// Windows 凭据管理器），而非自己实现哈希。
  /// 不能改成"只存哈希"——第三方 API 鉴权要求提交原始 Key，
  /// 哈希是不可逆摘要，存了就无法调用。这里的"指纹"只用于展示与校验。
  String _keyStorageSubtitle(AppState state) {
    final fp = state.keyFingerprint;
    return fp == null
        ? '未配置 · 配置后写入系统密钥链加密保存，不进数据库、不进日志'
        : '系统密钥链加密保存（Keystore/Keychain）· 指纹 $fp';
  }

  /// 主题模式说明
  String _themeSubtitle(AppState state) => switch (state.themeMode) {
    AppThemeMode.light => '始终使用浅色主题',
    AppThemeMode.dark => '始终使用深色主题',
    _ => '跟随系统设置自动切换明暗（日/夜模式）',
  };

  /// 选择主题模式：跟随系统 / 浅色 / 深色
  Future<void> _pickThemeMode() async {
    final appState = context.read<AppState>();
    var selected = appState.themeMode;
    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('主题模式'),
          content: RadioGroup<String>(
            groupValue: selected,
            onChanged: (v) {
              if (v == null) return;
              setLocal(() => selected = v);
            },
            child: const Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                RadioListTile<String>(
                  value: AppThemeMode.system,
                  title: Text('跟随系统'),
                  subtitle: Text('系统切到深色时自动跟随'),
                ),
                RadioListTile<String>(
                  value: AppThemeMode.light,
                  title: Text('始终浅色'),
                ),
                RadioListTile<String>(
                  value: AppThemeMode.dark,
                  title: Text('始终深色'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, selected),
              child: const Text('确定'),
            ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    await appState.setThemeMode(picked);
  }

  /// 选择域名规则自动学习模式
  Future<void> _pickLearnMode() async {
    final appState = context.read<AppState>();
    var selected = appState.learnMode;
    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('域名规则自动学习'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'AI 日报每天会引用大量来源域名，靠手工维护白名单不现实。'
                '开启后，App 会从你收到的日报里自动归纳域名规则。',
                style: TextStyle(fontSize: 12, height: 1.5),
              ),
              const SizedBox(height: 8),
              RadioGroup<String>(
                groupValue: selected,
                onChanged: (v) {
                  if (v == null) return;
                  setLocal(() => selected = v);
                },
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final m in WhitelistLearnMode.values)
                      RadioListTile<String>(
                        value: m,
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(WhitelistLearnMode.label(m)),
                        subtitle: Text(WhitelistLearnMode.description(m)),
                      ),
                  ],
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, selected),
              child: const Text('确定'),
            ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    await appState.setLearnMode(picked);
  }

  /// 选择日报输出详略
  Future<void> _pickDetailLevel() async {
    final appState = context.read<AppState>();
    var selected = appState.detailLevel;
    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('日报输出详略'),
          content: RadioGroup<String>(
            groupValue: selected,
            onChanged: (v) {
              if (v == null) return;
              setLocal(() => selected = v);
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: const [
                RadioListTile<String>(
                  value: ReportDetailLevel.brief,
                  title: Text('精简'),
                  subtitle: Text('每条新闻一句话要点，快速扫读'),
                ),
                RadioListTile<String>(
                  value: ReportDetailLevel.detailed,
                  title: Text('详细'),
                  subtitle: Text('要点卡片 + 完整正文与来源'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, selected),
              child: const Text('确定'),
            ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    await appState.setDetailLevel(picked);
  }

  /// 保留时长的说明文案
  String get _retentionSubtitle {
    if (_retentionDays == PreferencesService.retentionForever) {
      return '所有日报永久保存在本机，不会自动清理';
    }
    return '超过 $_retentionDays 天的日报与对应缓存将在启动时自动清理'
        '（收藏内容长期保留）';
  }

  /// 自定义历史日报保留天数（预设 + 自定义输入），确定后立即按新策略清理
  Future<void> _pickRetentionDays() async {
    // 跨 await 前先取到状态对象，避免持有 BuildContext 跨异步间隙
    final appState = context.read<AppState>();
    final controller = TextEditingController();
    // 当前值不在预设列表内 → 选中「自定义」并回填
    final bool isCustomValue = !PreferencesService.retentionOptions.contains(
      _retentionDays,
    );
    int selected = isCustomValue ? _customRetentionValue : _retentionDays;
    if (isCustomValue) controller.text = '$_retentionDays';

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('历史日报保留时长'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                RadioGroup<int>(
                  groupValue: selected,
                  onChanged: (v) {
                    if (v == null) return;
                    setLocal(() => selected = v);
                  },
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final opt in PreferencesService.retentionOptions)
                        RadioListTile<int>(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          value: opt,
                          title: Text(formatRetentionDays(opt)),
                        ),
                      RadioListTile<int>(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        value: _customRetentionValue,
                        title: const Text('自定义天数'),
                      ),
                    ],
                  ),
                ),
                if (selected == _customRetentionValue)
                  TextField(
                    controller: controller,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: '保留天数',
                      helperText:
                          '范围 '
                          '${PreferencesService.minRetentionDays} - '
                          '${PreferencesService.maxRetentionDays} 天，'
                          '收藏的日报始终保留',
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('确定'),
            ),
          ],
        ),
      ),
    );

    int days;
    try {
      if (confirmed != true) return;
      if (selected == _customRetentionValue) {
        final parsed = int.tryParse(controller.text.trim());
        if (parsed == null || parsed < PreferencesService.minRetentionDays) {
          if (mounted) {
            ScaffoldMessenger.of(context)
                .showSnackBar(const SnackBar(content: Text('请输入有效的保留天数（正整数）')));
          }
          return;
        }
        days = parsed;
      } else {
        days = selected;
      }
      final state = appState;
      AppLog.enter(Layers.ui, 'Settings·设置保留天数', 'days=$days');
      final purged = await state.setRetentionDays(days);
      if (!mounted) return;
      setState(() {
        _retentionDays = state.retentionDays;
        _stats = state.storageStats;
        _storedCount = state.storedReportCount;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            purged > 0
                ? '已设为${formatRetentionDays(state.retentionDays)}，清理 $purged 条过期日报'
                : '已设为${formatRetentionDays(state.retentionDays)}',
          ),
        ),
      );
    } finally {
      controller.dispose();
    }
  }

  /// 立即按当前保留策略清理一次过期日报
  Future<void> _purgeNow() async {
    AppLog.enter(Layers.ui, 'Settings·立即清理');
    final state = context.read<AppState>();
    final purged = await state.purgeExpiredNow();
    if (!mounted) return;
    setState(() {
      _retentionDays = state.retentionDays;
      _stats = state.storageStats;
      _storedCount = state.storedReportCount;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(purged > 0 ? '已清理 $purged 条超出保留期的日报' : '没有需要清理的过期日报'),
      ),
    );
  }

  /// 重置引导流程（方便重新体验初始化设置）
  Future<void> _resetOnboarding() async {
    final confirmed =
        await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('重新进行初始化设置？'),
            content: const Text(
              '将重新显示引导页（关键词与推送时间设置）。\n'
              '已保存的关键词和历史日报不会被清除。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('确定'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !mounted) return;

    await PreferencesService.instance.setOnboardingDone(false);
    if (!mounted) return;
    // 返回根页面，并让根路由重新判定（回到引导页）
    Navigator.of(context).pop();
    widget.onResetOnboarding?.call();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Responsive.maxWidth(
              context,
              child: ListView(
                padding: const EdgeInsets.symmetric(vertical: 8),
                children: [
                  // ---------- 自定义信息源与订阅（P0） ----------
                  _SectionHeader(title: '信息源与订阅', theme: theme),
                  ListTile(
                    leading: const Icon(Icons.rss_feed_outlined),
                    title: const Text('信息源管理'),
                    subtitle: const Text('自定义网站、多入口、类型识别与连通性检测'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const SourceManagementScreen(),
                      ),
                    ),
                  ),
                  ListTile(
                    leading: const Icon(Icons.view_week_outlined),
                    title: const Text('订阅方案'),
                    subtitle: const Text('组合多个信息源，支持共享来源与独立启停'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const SubscriptionManagementScreen(),
                      ),
                    ),
                  ),
                  ListTile(
                    leading: const Icon(Icons.auto_awesome_outlined),
                    title: const Text('编译模板'),
                    subtitle: const Text('选择 AI 整理方式、查看编译记录与来源追溯'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const EditorialTemplateScreen(),
                      ),
                    ),
                  ),

                  const SizedBox(height: 16),

                  // ---------- 关键词管理 ----------
                  _SectionHeader(title: '我的关键词', theme: theme),
                  ListTile(
                    leading: const Icon(Icons.manage_search_outlined),
                    title: const Text('关键词管理'),
                    subtitle: const Text('增删改查、权重调整与智能推荐'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const KeywordManagementScreen(),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: KeywordChipEditor(
                      suggestions: const ['国际局势', '半导体', '新能源汽车', '健身', '旅行'],
                    ),
                  ),

                  const SizedBox(height: 16),

                  // ---------- AI 服务 ----------
                  _SectionHeader(title: 'AI 服务', theme: theme),
                  ListTile(
                    leading: const Icon(Icons.key_outlined),
                    title: const Text('第三方 API Key'),
                    subtitle: Text(_apiKeySummary),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: _openApiKeySettings,
                  ),

                  const SizedBox(height: 16),

                  // ---------- 推送设置 ----------
                  _SectionHeader(title: '推送设置', theme: theme),
                  ListTile(
                    leading: const Icon(Icons.schedule),
                    title: const Text('每日推送时间'),
                    subtitle: Text(
                      _pushEnd == null
                          ? '每天 ${formatTimeOfDay(_pushTime)} 生成并推送日报'
                          : '推送时段：${formatTimeOfDay(_pushTime)} - ${formatTimeOfDay(_pushEnd!)}',
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          formatTimeOfDay(_pushTime),
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                            color: theme.colorScheme.primary,
                          ),
                        ),
                        const Icon(Icons.chevron_right),
                      ],
                    ),
                    onTap: _pickPushTime,
                  ),
                  if (_pushEnd != null)
                    ListTile(
                      leading: const Icon(Icons.schedule_outlined),
                      title: const Text('推送时段结束'),
                      subtitle: Text('${formatTimeOfDay(_pushEnd!)} 前均可接收推送'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: _pickPushEnd,
                    ),
                  if (_pushEnd != null)
                    ListTile(
                      leading: const Icon(Icons.clear_all),
                      title: const Text('取消时段，改为固定时刻'),
                      onTap: () async {
                        await PreferencesService.instance.savePushEnd(null);
                        if (!mounted) return;
                        setState(() => _pushEnd = null);
                      },
                    ),
                  SwitchListTile(
                    secondary: const Icon(Icons.notifications_active_outlined),
                    title: const Text('推送提醒'),
                    subtitle: Text(
                      _pushEnabled ? '日报就绪后发送本地通知' : '已关闭，仅生成日报不推送通知',
                    ),
                    value: _pushEnabled,
                    onChanged: _togglePush,
                  ),
                  // 静默模式
                  SwitchListTile(
                    secondary: const Icon(Icons.do_not_disturb_on_outlined),
                    title: const Text('静默模式'),
                    subtitle: Text(
                      _silentEnabled
                          ? '${formatTimeOfDay(_silentStart)} - ${formatTimeOfDay(_silentEnd)} 不推送'
                          : '关闭后全天均可接收推送',
                    ),
                    value: _silentEnabled,
                    onChanged: _toggleSilent,
                  ),
                  if (_silentEnabled) ...[
                    ListTile(
                      leading: const Icon(Icons.nightlight_outlined),
                      title: const Text('静默开始'),
                      trailing: Text(
                        formatTimeOfDay(_silentStart),
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      onTap: _pickSilentStart,
                    ),
                    ListTile(
                      leading: const Icon(Icons.wb_sunny_outlined),
                      title: const Text('静默结束'),
                      trailing: Text(
                        formatTimeOfDay(_silentEnd),
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      onTap: _pickSilentEnd,
                    ),
                  ],

                  const SizedBox(height: 16),

                  // ---------- 智能缓存与预加载 ----------
                  _SectionHeader(title: '智能缓存与预加载', theme: theme),
                  SwitchListTile(
                    secondary: const Icon(Icons.bolt_outlined),
                    title: const Text('智能预加载'),
                    subtitle: Text(
                      _preloadEnabled
                          ? 'WiFi 下自动提前生成今日日报，打开 App 即看'
                          : '关闭后仅在手动点击「生成」时联网生成',
                    ),
                    value: _preloadEnabled,
                    onChanged: _togglePreload,
                  ),
                  SwitchListTile(
                    secondary: const Icon(Icons.wifi_outlined),
                    title: const Text('仅 WiFi 下预加载'),
                    subtitle: Text(
                      _preloadWifiOnly ? '避免在移动网络下消耗流量' : '任何网络均可预加载',
                    ),
                    value: _preloadWifiOnly,
                    onChanged: _preloadEnabled ? _togglePreloadWifiOnly : null,
                  ),
                  ListTile(
                    leading: const Icon(Icons.cached_outlined),
                    title: const Text('本地生成缓存'),
                    subtitle: Text('已缓存 $_cacheCount 条日报结果（相同输入秒出、省 Token）'),
                    trailing: TextButton(
                      onPressed: _cacheCount == 0 ? null : _clearCache,
                      child: const Text('清除'),
                    ),
                  ),
                  ListTile(
                    leading: const Icon(Icons.download_for_offline_outlined),
                    title: const Text('立即预加载今日日报'),
                    subtitle: const Text('基于当前关键词马上生成并缓存'),
                    onTap: _preloadNow,
                  ),

                  const SizedBox(height: 16),

                  // ---------- 存储与清理 ----------
                  _SectionHeader(title: '存储与清理', theme: theme),
                  ListTile(
                    leading: const Icon(Icons.storage_outlined),
                    title: const Text('本地存储占用'),
                    subtitle: Text(
                      '日报 ${_stats.reports} 条 · 反馈 '
                      '${_stats.feedback} 条 · 缓存 ${_stats.cache} 条'
                      '，约占用 ${_stats.sizeText}',
                    ),
                  ),
                  ListTile(
                    leading: const Icon(Icons.history_toggle_off_outlined),
                    title: const Text('历史日报保留时长'),
                    subtitle: Text(_retentionSubtitle),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          formatRetentionDays(_retentionDays),
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                            color: theme.colorScheme.primary,
                          ),
                        ),
                        const Icon(Icons.chevron_right),
                      ],
                    ),
                    onTap: _pickRetentionDays,
                  ),
                  ListTile(
                    leading: const Icon(Icons.cleaning_services_outlined),
                    title: const Text('立即清理过期日报'),
                    subtitle: Text(
                      _retentionDays == PreferencesService.retentionForever
                          ? '当前共 $_storedCount 条记录（已设为永久保留，不会清理）'
                          : '当前共 $_storedCount 条记录，超出保留期的将立即删除',
                    ),
                    onTap: _retentionDays == PreferencesService.retentionForever
                        ? null
                        : _purgeNow,
                  ),

                  const SizedBox(height: 16),

                  // ---------- 阅读体验 ----------
                  _SectionHeader(title: '阅读体验', theme: theme),
                  ListTile(
                    leading: const Icon(Icons.article_outlined),
                    title: const Text('日报输出详略'),
                    subtitle: Text(
                      state.detailLevel == ReportDetailLevel.brief
                          ? '精简：每条新闻只显示一句话要点'
                          : '详细：要点卡片 + 完整正文',
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          ReportDetailLevel.label(state.detailLevel),
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                            color: theme.colorScheme.primary,
                          ),
                        ),
                        const Icon(Icons.chevron_right),
                      ],
                    ),
                    onTap: _pickDetailLevel,
                  ),
                  SwitchListTile(
                    secondary: const Icon(Icons.record_voice_over_outlined),
                    title: const Text('生成后自动语音播报'),
                    subtitle: const Text('本地合成，不联网、不上传音频'),
                    value: state.autoTts,
                    onChanged: (v) => context.read<AppState>().setAutoTts(v),
                  ),

                  const SizedBox(height: 16),

                  // ---------- 外观（跟随系统明暗） ----------
                  _SectionHeader(title: '外观', theme: theme),
                  ListTile(
                    leading: const Icon(Icons.brightness_6_outlined),
                    title: const Text('主题模式'),
                    subtitle: Text(_themeSubtitle(state)),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          AppThemeMode.label(state.themeMode),
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                            color: theme.colorScheme.primary,
                          ),
                        ),
                        const Icon(Icons.chevron_right),
                      ],
                    ),
                    onTap: _pickThemeMode,
                  ),

                  const SizedBox(height: 16),

                  // ---------- 历史与安全 ----------
                  _SectionHeader(title: '数据与安全', theme: theme),
                  ListTile(
                    leading: const Icon(Icons.verified_user_outlined),
                    title: const Text('域名安全白名单'),
                    subtitle: Text(
                      '共 ${state.whitelist.length} 条放行规则，'
                      '点击查看明细（含内置规则与自动登记的服务商域名）',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const WhitelistScreen(),
                      ),
                    ),
                  ),
                  ListTile(
                    leading: const Icon(Icons.enhanced_encryption_outlined),
                    title: const Text('密钥存储方式'),
                    subtitle: Text(_keyStorageSubtitle(state)),
                  ),
                  ListTile(
                    leading: const Icon(Icons.bug_report_outlined),
                    title: const Text('运行日志'),
                    subtitle: const Text('本机分层调用日志，用于定位出错层级'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const LogViewerScreen(),
                      ),
                    ),
                  ),
                  ListTile(
                    leading: const Icon(Icons.school_outlined),
                    title: const Text('域名规则自动学习'),
                    subtitle: Text(WhitelistLearnMode.label(state.learnMode)),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (state.pendingWhitelist.isNotEmpty)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.tertiaryContainer,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '${state.pendingWhitelist.length} 条待确认',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onTertiaryContainer,
                              ),
                            ),
                          ),
                        const Icon(Icons.chevron_right),
                      ],
                    ),
                    onTap: _pickLearnMode,
                  ),

                  const SizedBox(height: 16),

                  // ---------- 其他 ----------
                  _SectionHeader(title: '其他', theme: theme),
                  ListTile(
                    leading: const Icon(Icons.restart_alt),
                    title: const Text('重新进行初始化设置'),
                    subtitle: const Text('再次显示引导页，可重设关键词与推送时间'),
                    onTap: _resetOnboarding,
                  ),

                  const SizedBox(height: 16),

                  // ---------- 关于 ----------
                  _SectionHeader(title: '关于', theme: theme),
                  const ListTile(
                    leading: Icon(Icons.info_outline),
                    title: Text('个性化早晨日报'),
                    subtitle: Text('v1.0.0 · Flutter + SQLite + MCP AI'),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      '共 ${state.keywords.length} 个关键词 · ${state.history.length} 天历史记录',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, required this.theme});

  final String title;
  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Text(
        title,
        style: theme.textTheme.titleSmall?.copyWith(
          color: theme.colorScheme.primary,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }
}

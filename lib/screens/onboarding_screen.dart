import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/log.dart';
import '../providers/app_state.dart';
import '../services/notification_service.dart';
import '../services/preferences_service.dart';
import '../widgets/keyword_chip_editor.dart';

/// 首次启动引导页：欢迎 → 关键词 → 推送时间 → 完成
class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key, required this.onFinished});

  /// 回调携带用户自定义的每日推送时间
  final void Function(TimeOfDay pushTime) onFinished;

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  static const _totalSteps = 4;

  final PageController _pageController = PageController();
  int _step = 0;
  TimeOfDay _pushTime = PreferencesService.defaultPushTime;
  bool _finishing = false;

  @override
  void initState() {
    super.initState();
    _loadSavedPushTime();
  }

  Future<void> _loadSavedPushTime() async {
    final saved = await PreferencesService.instance.getPushTime();
    if (!mounted) return;
    setState(() => _pushTime = saved);
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  void _next() {
    if (_step < _totalSteps - 1) {
      _pageController.nextPage(
          duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
    }
  }

  Future<void> _pickPushTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _pushTime,
      helpText: '选择每日日报推送时间',
    );
    if (picked == null || !mounted) return;
    setState(() => _pushTime = picked);
  }

  Future<void> _finish() async {
    if (_finishing) return; // 防重复点击
    setState(() => _finishing = true);
    AppLog.enter(Layers.ui, 'Onboarding·完成',
        'pushTime=${formatTimeOfDay(_pushTime)}');

    // 健壮性：下面的每一步都单独兜底并限时，任何一步失败都要保证「能跳转」。
    // 早前这里是裸 await —— 一旦偏好写入或通知权限申请抛异常/挂起，
    // _finishing 会一直为 true，按钮永远转圈，表现为「完成基础步骤后不跳转」。
    try {
      await PreferencesService.instance
          .savePushTime(_pushTime)
          .timeout(const Duration(seconds: 5));
    } catch (e, st) {
      AppLog.fail(Layers.ui, 'Onboarding·保存推送时间', e, st);
    }
    try {
      await NotificationService.instance
          .requestPermission()
          .timeout(const Duration(seconds: 5));
    } catch (e, st) {
      AppLog.fail(Layers.ui, 'Onboarding·申请通知权限', e, st);
    }

    // 不再以 mounted 作为跳转前提：即使页面已卸载，上层也会自行判空
    widget.onFinished(_pushTime);
    AppLog.exit(Layers.ui, 'Onboarding·完成', '已回调上层跳转');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            LinearProgressIndicator(
              value: (_step + 1) / _totalSteps,
              minHeight: 4,
              backgroundColor: theme.colorScheme.surfaceContainerHighest,
            ),
            Expanded(
              child: PageView(
                controller: _pageController,
                physics: const NeverScrollableScrollPhysics(),
                onPageChanged: (i) => setState(() => _step = i),
                children: [
                  _buildStep(
                    icon: Icons.wb_sunny_outlined,
                    title: '欢迎来到个性化早报',
                    description: '每天早上，为你生成一份只属于你的新闻日报。\n'
                        '内容基于你关注的关键词，由 AI 检索互联网信息生成。',
                    actionLabel: '开始设置',
                    onPressed: _next,
                  ),
                  _buildKeywordStep(theme),
                  _buildPushTimeStep(theme),
                  _buildStep(
                    icon: Icons.notifications_active_outlined,
                    title: '准备就绪！',
                    description: '我们会每天 ${formatTimeOfDay(_pushTime)} '
                        '生成并推送你的专属日报。\n\n'
                        '在阅读时点击 👍/👎，日报会越来越懂你。',
                    actionLabel: '进入早报',
                    onPressed: _finish,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---------- 步骤 2：关键词 ----------
  Widget _buildKeywordStep(ThemeData theme) {
    final state = context.watch<AppState>();
    return _StepBody(
      icon: Icons.key_outlined,
      title: '你最近在关注什么？',
      description: '添加 3~5 个关键词，例如：人工智能、新能源、健康饮食。\n'
          '之后可以随时在设置中增删。',
      // 说明：此处不再强制「必须先加关键词才能继续」——
      // 若数据库初始化异常导致关键词加载失败，强制条件会让用户永远卡在第二步。
      // 允许跳过，之后可在「设置 → 关键词管理」补充。
      footer: FilledButton.icon(
        onPressed: _next,
        icon: const Icon(Icons.arrow_forward),
        label: Text(state.keywords.isNotEmpty
            ? '已添加 ${state.keywords.length} 个关键词，下一步'
            : '暂时跳过，以后再添加'),
      ),
      child: KeywordChipEditor(
        suggestions: const ['人工智能', '新能源', '健康饮食', '航天', '量化投资', '数码'],
      ),
    );
  }

  // ---------- 步骤 3：自定义推送时间 ----------
  Widget _buildPushTimeStep(ThemeData theme) {
    return _StepBody(
      icon: Icons.alarm_outlined,
      title: '希望几点收到早报？',
      description: '点击时间可自定义；之后在「设置」中随时调整。',
      footer: FilledButton.icon(
        onPressed: _next,
        icon: const Icon(Icons.arrow_forward),
        label: const Text('下一步'),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 大号时间按钮，点击唤起 TimePicker
          Material(
            color: theme.colorScheme.primaryContainer,
            borderRadius: BorderRadius.circular(20),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: _pickPushTime,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 40, vertical: 20),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.schedule,
                        size: 32, color: theme.colorScheme.onPrimaryContainer),
                    const SizedBox(width: 16),
                    Text(
                      formatTimeOfDay(_pushTime),
                      style: theme.textTheme.displaySmall?.copyWith(
                        fontWeight: FontWeight.bold,
                        color: theme.colorScheme.onPrimaryContainer,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 20),
          Text('快捷选择',
              style: theme.textTheme.labelMedium
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              for (final preset in const [
                TimeOfDay(hour: 6, minute: 30),
                TimeOfDay(hour: 7, minute: 0),
                TimeOfDay(hour: 8, minute: 0),
                TimeOfDay(hour: 9, minute: 0),
                TimeOfDay(hour: 12, minute: 0),
                TimeOfDay(hour: 21, minute: 0),
              ])
                ChoiceChip(
                  label: Text(formatTimeOfDay(preset)),
                  selected: _pushTime.hour == preset.hour &&
                      _pushTime.minute == preset.minute,
                  onSelected: (_) =>
                      setState(() => _pushTime = preset),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStep({
    required IconData icon,
    required String title,
    required String description,
    required String actionLabel,
    required VoidCallback onPressed,
  }) {
    return _StepBody(
      icon: icon,
      title: title,
      description: description,
      footer: _finishing
          ? const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : FilledButton.icon(
              onPressed: onPressed,
              icon: const Icon(Icons.arrow_forward),
              label: Text(actionLabel),
            ),
    );
  }
}

class _StepBody extends StatelessWidget {
  const _StepBody({
    required this.icon,
    required this.title,
    required this.description,
    required this.footer,
    this.child,
  });

  final IconData icon;
  final String title;
  final String description;
  final Widget footer;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(32),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: MediaQuery.sizeOf(context).height -
              MediaQuery.paddingOf(context).vertical -
              68,
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Icon(icon, size: 72, color: theme.colorScheme.primary),
            const SizedBox(height: 24),
            Text(title,
                textAlign: TextAlign.center,
                style: theme.textTheme.headlineSmall
                    ?.copyWith(fontWeight: FontWeight.bold)),
            const SizedBox(height: 12),
            Text(description,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant, height: 1.6)),
            if (child != null) ...[const SizedBox(height: 32), child!],
            const SizedBox(height: 48),
            Center(child: footer),
          ],
        ),
      ),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:provider/provider.dart';
import 'package:skeletonizer/skeletonizer.dart';

import '../core/log.dart';
import '../core/responsive.dart';
import '../models/daily_report.dart';
import '../providers/app_state.dart';
import '../services/preferences_service.dart';
import '../widgets/news_item_card.dart';
import '../widgets/quick_settings_sheet.dart';
import '../widgets/report_card.dart';
import 'ai_chat_screen.dart';
import 'history_screen.dart';
import 'settings_screen.dart';
import 'weekly_report_screen.dart';

/// 日报主界面（Material 3 设计）
class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key, this.onResetOnboarding});

  /// 由根路由注入，透传给设置页
  final VoidCallback? onResetOnboarding;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: Text('☀️ 早报',
            style: theme.textTheme.titleLarge
                ?.copyWith(fontWeight: FontWeight.bold)),
        centerTitle: false,
        actions: [
          IconButton(
            icon: const Icon(Icons.tune),
            tooltip: '快速设置',
            onPressed: () => showQuickSettingsSheet(context),
          ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert),
            onSelected: (v) {
              if (v == 'chat') {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) =>
                        AiChatScreen(report: state.todayReport),
                  ),
                );
              } else if (v == 'weekly') {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const WeeklyReportScreen()),
                );
              } else if (v == 'regenerate') {
                AppLog.enter(Layers.ui, 'Home·重新生成日报');
                state.generateTodayReport(forceRefresh: true);
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'chat', child: Text('AI 对话')),
              PopupMenuItem(value: 'weekly', child: Text('本周周报')),
              PopupMenuItem(value: 'regenerate', child: Text('重新生成日报')),
            ],
          ),
          IconButton(
            icon: const Icon(Icons.history),
            tooltip: '历史日报',
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const HistoryScreen()),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            tooltip: '设置',
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) =>
                    SettingsScreen(onResetOnboarding: onResetOnboarding),
              ),
            ),
          ),
        ],
      ),
      body: _buildBody(context, state, theme),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: state.isLoadingReport
            ? null
            : () {
                AppLog.enter(Layers.ui, 'Home·生成日报');
                state.generateTodayReport();
              },
        icon: state.isLoadingReport
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.refresh),
        label: Text(state.isLoadingReport ? '生成中…' : '生成日报'),
      ),
    );
  }

  Widget _buildBody(
      BuildContext context, AppState state, ThemeData theme) {
    // 异步状态分离：加载中 / 错误 / 空态 / 内容
    if (state.isLoadingReport) {
      return _LoadingView(state: state, theme: theme);
    }

    if (state.todayReport == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (state.isPreloading) _PreloadingBanner(),
            Icon(Icons.wb_twilight, size: 64,
                color: theme.colorScheme.outline),
            const SizedBox(height: 16),
            const Text('今天还没有日报'),
            const SizedBox(height: 8),
            Text('点击下方按钮，基于你的 ${state.keywords.length} 个关键词生成',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ],
        ),
      );
    }

    final report = state.todayReport!;
    final brief = ReportDetailLevel.isBrief(state.detailLevel);
    final items = state.todayItems;

    // 竖屏（窄）：单栏滚动，整篇内容顺序排列
    // 横屏 / 桌面（宽 ≥ 720）：左栏卡片列表，右栏显示完整 Markdown 正文 + 来源
    return RefreshIndicator(
      onRefresh: state.generateTodayReport,
      child: LayoutBuilder(builder: (context, constraints) {
        final isWide = constraints.maxWidth >= Responsive.wideBreakpoint;

        // 左栏：日报头部 + 详略切换 + 新闻卡片列表
        final leftColumn = ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.only(bottom: 96, top: 8),
          shrinkWrap: isWide,
          children: [
            if (state.offlineMode)
              _OfflineBanner(error: state.reportError),
            if (state.todayFromCache) const _CacheBadge(),
            ReportCard(report: report, showRating: true),
            _DetailLevelSwitch(brief: brief, itemCount: items.length),
            if (items.isEmpty)
              _ReportContent(report: report)
            else
              for (final item in items)
                NewsItemCard(
                  item: item,
                  report: report,
                  brief: brief,
                ),
            // 窄屏下：卡片后接正文
            if (!isWide && !brief && items.isNotEmpty)
              _ReportContent(report: report),
            if (!isWide) _SourcesSection(report: report),
          ],
        );

        // 宽屏双栏：左列表 / 右正文
        if (isWide) {
          return ListView(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            physics: const AlwaysScrollableScrollPhysics(),
            children: [
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      flex: 5,
                      child: leftColumn,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 4,
                      child: SingleChildScrollView(
                        child: Column(
                          children: [
                            _ReportContent(report: report),
                            _SourcesSection(report: report),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        }

        return leftColumn;
      }),
    );
  }
}

/// 精简 / 详细 输出切换（竖屏下为一组分段按钮 + 条目计数）
class _DetailLevelSwitch extends StatelessWidget {
  const _DetailLevelSwitch({required this.brief, required this.itemCount});

  final bool brief;
  final int itemCount;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = context.watch<AppState>();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Row(
        children: [
          Expanded(
            child: SegmentedButton<String>(
              segments: const [
                ButtonSegment(
                  value: ReportDetailLevel.brief,
                  icon: Icon(Icons.compress_outlined, size: 18),
                  label: Text('精简'),
                ),
                ButtonSegment(
                  value: ReportDetailLevel.detailed,
                  icon: Icon(Icons.article_outlined, size: 18),
                  label: Text('详细'),
                ),
              ],
              selected: {state.detailLevel},
              onSelectionChanged: (v) =>
                  context.read<AppState>().setDetailLevel(v.first),
              style: ButtonStyle(
                visualDensity: VisualDensity.compact,
                textStyle: WidgetStatePropertyAll(theme.textTheme.labelLarge),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text('$itemCount',
                  style: theme.textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.bold)),
              Text('条要点',
                  style: theme.textTheme.labelSmall
                      ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            ],
          ),
        ],
      ),
    );
  }
}

/// 加载视图：进度条 + 阶段提示 + 骨架屏（避免白屏）
class _LoadingView extends StatelessWidget {
  const _LoadingView({required this.state, required this.theme});

  final AppState state;
  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    final hasProgress = state.generationTotal > 1;
    final value = hasProgress
        ? state.generationCurrent / state.generationTotal
        : null;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          elevation: 0,
          color: theme.colorScheme.primaryContainer.withValues(alpha: 0.5),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.auto_awesome),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        state.generationStage ?? 'AI 正在为你生成日报…',
                        style: theme.textTheme.titleSmall
                            ?.copyWith(fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                LinearProgressIndicator(
                  value: value,
                  minHeight: 6,
                  borderRadius: BorderRadius.circular(4),
                ),
                const SizedBox(height: 8),
                if (hasProgress)
                  Text(
                    '${state.generationCurrent}/${state.generationTotal}',
                    style: theme.textTheme.labelSmall
                        ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Skeletonizer(
          enabled: true,
          child: Card(
            elevation: 0,
            color: theme.colorScheme.surfaceContainerLow,
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Skeleton.leaf(
                    child: Text('今日个性化早晨日报',
                        style: theme.textTheme.titleLarge),
                  ),
                  const SizedBox(height: 8),
                  Skeleton.leaf(
                    child: Text('2026-01-01',
                        style: theme.textTheme.labelMedium),
                  ),
                  const SizedBox(height: 12),
                  Skeleton.leaf(
                    child: Text(
                      '这里是日报摘要占位文本，AI 正在生成真实内容，请稍候。',
                      style: theme.textTheme.bodyMedium,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    children: List.generate(
                      4,
                      (i) => const Skeleton.leaf(
                        child: Chip(label: Text('关键词')),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 离线/降级提示横幅
class _OfflineBanner extends StatelessWidget {
  const _OfflineBanner({required this.error});

  final String? error;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.errorContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(Icons.cloud_off, color: theme.colorScheme.onErrorContainer),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '网络不可用或 AI 服务暂不可达，已为你展示离线回顾版日报。',
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.onErrorContainer),
            ),
          ),
        ],
      ),
    );
  }
}

/// 命中本地缓存时的「秒出」提示徽标
class _CacheBadge extends StatelessWidget {
  const _CacheBadge();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: theme.colorScheme.primaryContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(Icons.bolt, size: 16, color: theme.colorScheme.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '本地缓存秒出 · 未消耗 Token',
              style: theme.textTheme.labelMedium
                  ?.copyWith(color: theme.colorScheme.primary),
            ),
          ),
        ],
      ),
    );
  }
}

/// 后台预加载进行中的提示横幅
class _PreloadingBanner extends StatelessWidget {
  const _PreloadingBanner();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: theme.colorScheme.secondaryContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          const SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '正在后台预加载今日日报…',
              style: theme.textTheme.labelMedium
                  ?.copyWith(color: theme.colorScheme.onSecondaryContainer),
            ),
          ),
        ],
      ),
    );
  }
}

/// Markdown 正文渲染
class _ReportContent extends StatelessWidget {
  const _ReportContent({required this.report});

  final DailyReport report;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Card(
        elevation: 0,
        color: theme.colorScheme.surfaceContainerLow,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: MarkdownBody(
            data: report.content.isEmpty ? '（今日暂无内容）' : report.content,
            selectable: true,
            styleSheet: MarkdownStyleSheet.fromTheme(theme).copyWith(
              h2: theme.textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.bold),
              p: theme.textTheme.bodyMedium?.copyWith(height: 1.7),
            ),
          ),
        ),
      ),
    );
  }
}

/// 来源链接（白名单内域名）
class _SourcesSection extends StatelessWidget {
  const _SourcesSection({required this.report});

  final DailyReport report;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (report.sources.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('信息来源',
              style: theme.textTheme.labelLarge
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          const SizedBox(height: 8),
          for (final src in report.sources)
            ListTile(
              dense: true,
              leading: const Icon(Icons.link, size: 18),
              title: Text(src,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.primary)),
              contentPadding: EdgeInsets.zero,
            ),
        ],
      ),
    );
  }
}

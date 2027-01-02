import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:provider/provider.dart';
import 'package:skeletonizer/skeletonizer.dart';

import '../core/app_style.dart';
import '../core/log.dart';
import '../core/responsive.dart';
import '../models/daily_report.dart';
import '../models/news_item.dart';
import '../providers/app_state.dart';
import '../services/preferences_service.dart';
import '../widgets/home/hero_banner.dart';
import '../widgets/home/home_app_bar.dart';
import '../widgets/home/home_bottom_bar.dart';
import '../widgets/home/latest_news_tile.dart';
import '../widgets/home/subscription_strip.dart';
import '../widgets/report_card.dart';
import 'home_tabs.dart';

/// 日报主界面（对齐新版 UI 设计稿：纯色 Hero + 我的订阅 + 最新资讯 + 底部 4 Tab）
///
/// 保留全部既有能力：精简/详细切换、缓存/离线横幅、加载骨架、Markdown 正文、
/// 来源列表，以及原 AppBar 中的 AI 对话、任务中心、分类/事件、诊断、数据管理等入口。
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, this.onResetOnboarding});

  /// 由根路由注入，透传给设置页
  final VoidCallback? onResetOnboarding;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _tabIndex = 0;
  String _searchQuery = '';
  String _sortMode = 'time'; // time / category

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: _tabIndex == 0
          ? HomeAppBar(
              onSearchChanged: (q) => setState(() => _searchQuery = q),
              onAvatarTap: () => setState(() => _tabIndex = 3),
              onResetOnboarding: widget.onResetOnboarding,
            )
          : AppBar(
              title: Text(
                const ['首页', '订阅', '发现', '我的'][_tabIndex],
                style: theme.textTheme.titleLarge
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
            ),
      // 按需只构建当前 Tab：避免启动时提前挂载其他 Tab 触发多余的
      // Provider 依赖与数据库查询（首页测试可只注入 AppState）。
      body: switch (_tabIndex) {
        0 => _HomeFeed(
            searchQuery: _searchQuery,
            sortMode: _sortMode,
            onSortChanged: (v) => setState(() => _sortMode = v),
          ),
        1 => const SubscriptionTabView(),
        2 => const DiscoverTabView(),
        _ => const ProfileTabView(),
      },
      bottomNavigationBar: HomeBottomBar(
        selectedIndex: _tabIndex,
        onSelected: (i) => setState(() => _tabIndex = i),
      ),
    );
  }
}

/// 首页 Tab 内容：Banner → 我的订阅 → 最新资讯 → 今日日报完整内容
class _HomeFeed extends StatelessWidget {
  const _HomeFeed({
    required this.searchQuery,
    required this.sortMode,
    required this.onSortChanged,
  });

  final String searchQuery;
  final String sortMode;
  final ValueChanged<String> onSortChanged;

  List<NewsItem> _filterAndSort(List<NewsItem> items) {
    final q = searchQuery.trim().toLowerCase();
    final result = q.isEmpty
        ? List<NewsItem>.from(items)
        : items
            .where((i) =>
                '${i.title} ${i.summary} ${i.category}'.toLowerCase().contains(q))
            .toList();
    if (sortMode == 'category') {
      result.sort((a, b) {
        final c = a.category.compareTo(b.category);
        return c != 0 ? c : a.index.compareTo(b.index);
      });
    } else {
      result.sort((a, b) => a.index.compareTo(b.index));
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final theme = Theme.of(context);

    if (state.isLoadingReport) {
      return _LoadingView(state: state, theme: theme);
    }

    final headerAndBanner = <Widget>[
      const HeroBanner(),
      SubscriptionStrip(
        keywords: state.keywords,
        items: state.todayItems,
      ),
    ];

    if (state.todayReport == null) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          ...headerAndBanner,
          if (state.isPreloading) const _PreloadingBanner(),
          const SizedBox(height: 32),
          Icon(
            Icons.wb_twilight,
            size: 56,
            color: theme.colorScheme.outline,
          ),
          const SizedBox(height: 16),
          const Center(child: Text('今天还没有日报')),
          const SizedBox(height: 8),
          Center(
            child: Text(
              '点击下方按钮，基于你的 ${state.keywords.length} 个关键词生成',
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
          const SizedBox(height: 20),
          Center(
            child: FilledButton.icon(
              onPressed: () {
                AppLog.enter(Layers.ui, 'Home·生成日报');
                state.generateTodayReport();
              },
              icon: const Icon(Icons.auto_awesome),
              label: const Text('生成今日日报'),
            ),
          ),
        ],
      );
    }

    final report = state.todayReport!;
    final brief = ReportDetailLevel.isBrief(state.detailLevel);
    final visibleItems = _filterAndSort(state.todayItems);

    final leftChildren = <Widget>[
      ...headerAndBanner,
      if (state.offlineMode) _OfflineBanner(error: state.reportError),
      if (state.todayFromCache) const _CacheBadge(),
      _NewsSectionHeader(
        sortMode: sortMode,
        onSortChanged: onSortChanged,
      ),
      if (visibleItems.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppStyle.pagePadding,
            vertical: 20,
          ),
          child: Text(
            searchQuery.isNotEmpty ? '没有匹配的新闻条目' : '今日暂无结构化条目',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        )
      else
        for (final item in visibleItems)
          LatestNewsTile(item: item, report: report, brief: brief),
      const SizedBox(height: 8),
      const SectionHeader(title: '今日日报'),
      ReportCard(report: report, showRating: true),
      _DetailLevelSwitch(brief: brief, itemCount: state.todayItems.length),
      // 详细模式下的 Markdown 正文与来源
      if (state.todayItems.isEmpty) _ReportContent(report: report),
    ];

    // 竖屏（窄）：单栏滚动，整篇内容顺序排列
    // 平板横屏 / 折叠屏展开（宽 ≥ 720）：左栏资讯列表，右栏完整正文与来源。
    // 两栏各自滚动；不能在最外层套 IntrinsicHeight —— 可滚动视口不支持
    // intrinsic 尺寸，Flutter 会在布局阶段直接抛异常。
    return RefreshIndicator(
      onRefresh: state.generateTodayReport,
      child: LayoutBuilder(builder: (context, constraints) {
        final isWide = constraints.maxWidth >= Responsive.wideBreakpoint;

        final leftColumn = ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.only(bottom: 96, top: 4),
          children: [
            ...leftChildren,
            if (!isWide) _ReportContent(report: report),
            if (!isWide) _SourcesSection(report: report),
          ],
        );

        if (isWide) {
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 5, child: leftColumn),
                const SizedBox(width: 12),
                Expanded(
                  flex: 4,
                  child: SingleChildScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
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
          );
        }

        return leftColumn;
      }),
    );
  }
}

/// 「最新资讯」标题行 + 排序切换
class _NewsSectionHeader extends StatelessWidget {
  const _NewsSectionHeader({
    required this.sortMode,
    required this.onSortChanged,
  });

  final String sortMode;
  final ValueChanged<String> onSortChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppStyle.pagePadding,
        14,
        AppStyle.pagePadding,
        6,
      ),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 16,
            decoration: BoxDecoration(
              color: AppStyle.brand,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '最新资讯',
            style: Theme.of(context).textTheme.titleMedium
                ?.copyWith(fontWeight: FontWeight.w700),
          ),
          const Spacer(),
          PopupMenuButton<String>(
            initialValue: sortMode,
            padding: EdgeInsets.zero,
            onSelected: onSortChanged,
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'time', child: Text('按时间序')),
              PopupMenuItem(value: 'category', child: Text('按分类')),
            ],
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  sortMode == 'time' ? '按时间序' : '按分类',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                ),
                const Icon(Icons.keyboard_arrow_down, size: 16),
              ],
            ),
          ),
        ],
      ),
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

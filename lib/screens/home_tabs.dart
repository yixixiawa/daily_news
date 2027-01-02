import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/app_style.dart';
import '../providers/app_state.dart';
import '../providers/category_state.dart';
import '../providers/subscription_state.dart';
import '../widgets/home/subscription_strip.dart';
import 'agents/agent_task_screen.dart';
import 'categories/category_screen.dart';
import 'events/event_screen.dart';
import 'history_screen.dart';
import 'keyword_management_screen.dart';
import 'log_viewer_screen.dart';
import 'settings/agent_config_screen.dart';
import 'settings/data_management_screen.dart';
import 'settings/subscription_upgrade_screen.dart';
import 'settings_screen.dart';
import 'source_management_screen.dart';
import 'subscription_management_screen.dart';
import 'subscription_schedule_screen.dart';
import 'weekly_report_screen.dart';

/// 底部导航的「订阅 / 发现 / 我的」三个轻量 Tab 内容页。
///
/// 不嵌套 Scaffold，避免与 [HomeScreen] 的外层 AppBar / BottomBar 冲突；
/// 需要完整编辑能力时跳转到既有独立页面，不重复实现业务逻辑。
class SubscriptionTabView extends StatefulWidget {
  const SubscriptionTabView({super.key});

  @override
  State<SubscriptionTabView> createState() => _SubscriptionTabViewState();
}

class _SubscriptionTabViewState extends State<SubscriptionTabView> {
  @override
  void initState() {
    super.initState();
    // SubscriptionState 不在启动时自动加载，进入本 Tab 时按需拉取
    context.read<SubscriptionState>().load();
  }

  void _push(Widget screen) {
    Navigator.push(context, MaterialPageRoute(builder: (_) => screen));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final appState = context.watch<AppState>();
    final subscriptions = context.watch<SubscriptionState>().subscriptions;

    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        const SizedBox(height: 8),
        SubscriptionStrip(
          keywords: appState.keywords,
          items: appState.todayItems,
        ),
        const SectionHeader(title: '订阅方案'),
        if (subscriptions.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppStyle.pagePadding,
              vertical: 12,
            ),
            child: Text(
              '暂无订阅方案，可在下方「订阅管理」中创建',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          )
        else
          for (final entry in subscriptions)
            Card(
              margin: const EdgeInsets.symmetric(
                horizontal: AppStyle.pagePadding,
                vertical: 5,
              ),
              elevation: 0,
              color: theme.colorScheme.surfaceContainerLow,
              child: ListTile(
                leading: CircleAvatar(
                  backgroundColor: AppStyle.accentColor(entry.profile.name),
                  child: Icon(
                    AppStyle.accentIcon(entry.profile.name),
                    color: Colors.white,
                    size: 20,
                  ),
                ),
                title: Text(entry.profile.name),
                subtitle: Text(
                  '${entry.sources.length} 个信息源 · ${entry.profile.schedule}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: Icon(
                  entry.profile.enabled
                      ? Icons.check_circle_outline
                      : Icons.pause_circle_outline,
                  color: entry.profile.enabled
                      ? theme.colorScheme.primary
                      : theme.colorScheme.outline,
                ),
                onTap: () => _push(const SubscriptionManagementScreen()),
              ),
            ),
        const SectionHeader(title: '管理入口'),
        EntryTile(
          icon: Icons.bookmark_border,
          title: '订阅管理',
          subtitle: '配置订阅方案与信息源关联',
          onTap: () => _push(const SubscriptionManagementScreen()),
        ),
        EntryTile(
          icon: Icons.key_outlined,
          title: '关键词管理',
          subtitle: '调整关注词与反馈权重',
          onTap: () => _push(const KeywordManagementScreen()),
        ),
        EntryTile(
          icon: Icons.rss_feed_outlined,
          title: '信息源管理',
          subtitle: '发现、校验与管理 RSS / Atom 入口',
          onTap: () => _push(const SourceManagementScreen()),
        ),
        EntryTile(
          icon: Icons.schedule_outlined,
          title: '采集计划',
          subtitle: '查看到期任务与调度状态',
          onTap: () {
            if (subscriptions.isEmpty) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('请先创建一个订阅方案')),
              );
              return;
            }
            final first = subscriptions.first;
            _push(SubscriptionScheduleScreen(
              subscriptionId: first.profile.subscriptionId,
              subscriptionName: first.profile.name,
              sources: first.sources,
            ));
          },
        ),
        EntryTile(
          icon: Icons.tune_outlined,
          title: '订阅规则',
          subtitle: '分类、实体与质量阈值',
          onTap: () => _push(const SubscriptionUpgradeScreen()),
        ),
      ],
    );
  }
}

/// 「发现」Tab：系统分类网格 + 扩展功能入口
class DiscoverTabView extends StatelessWidget {
  const DiscoverTabView({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final categoryState = context.watch<CategoryState>();
    // 只展示顶级分类，避免层级树在网格里过密
    final roots = categoryState.categories
        .where((c) => c.parentId == null && c.isActive)
        .toList()
      ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));

    void push(Widget screen) {
      Navigator.push(context, MaterialPageRoute(builder: (_) => screen));
    }

    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        const SizedBox(height: 8),
        const SectionHeader(title: '分类浏览'),
        if (roots.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppStyle.pagePadding,
              vertical: 12,
            ),
            child: Text(
              '分类加载中…',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppStyle.pagePadding,
            ),
            child: GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                childAspectRatio: 1.8,
              ),
              itemCount: roots.length,
              itemBuilder: (_, i) {
                final c = roots[i];
                final color = AppStyle.accentColor(c.slug);
                final count = categoryState.counts[c.categoryId] ?? 0;
                return InkWell(
                  onTap: () => push(const CategoryScreen()),
                  borderRadius: BorderRadius.circular(AppStyle.cardRadius),
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: color,
                      borderRadius: BorderRadius.circular(AppStyle.cardRadius),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          AppStyle.categoryIcon(c.name),
                          color: Colors.white,
                          size: 22,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          c.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          '$count 篇',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: Colors.white.withValues(alpha: 0.85),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        const SectionHeader(title: '更多功能'),
        EntryTile(
          icon: Icons.event_outlined,
          title: '新闻事件',
          subtitle: '跨来源事件聚合与脉络追踪',
          onTap: () => push(const EventScreen()),
        ),
        EntryTile(
          icon: Icons.hub_outlined,
          title: '搜索任务中心',
          subtitle: '多 Agent 并发搜索与任务记录',
          onTap: () => push(const AgentTaskScreen()),
        ),
        EntryTile(
          icon: Icons.smart_toy_outlined,
          title: 'Agent 配置',
          subtitle: '配置搜索服务商与并发策略',
          onTap: () => push(const AgentConfigScreen()),
        ),
      ],
    );
  }
}

/// 「我的」Tab：本地状态概览 + 常用设置入口
class ProfileTabView extends StatelessWidget {
  const ProfileTabView({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = context.watch<AppState>();

    void push(Widget screen) {
      Navigator.push(context, MaterialPageRoute(builder: (_) => screen));
    }

    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        const SizedBox(height: 12),
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppStyle.pagePadding,
          ),
          child: Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: theme.brightness == Brightness.dark
                  ? AppStyle.bannerDark
                  : AppStyle.bannerLight,
              borderRadius: BorderRadius.circular(AppStyle.heroRadius),
            ),
            child: Row(
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.22),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.person_outline,
                    color: Colors.white,
                    size: 30,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Daily News',
                        style: theme.textTheme.titleMedium?.copyWith(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '本地数据 · 离线可用',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: Colors.white.withValues(alpha: 0.86),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppStyle.pagePadding,
            vertical: 12,
          ),
          child: Row(
            children: [
              _StatCell(label: '今日条目', value: '${state.todayItems.length}'),
              _StatCell(label: '关注关键词', value: '${state.keywords.length}'),
              _StatCell(
                label: '日报状态',
                value: state.offlineMode
                    ? '离线'
                    : state.todayReport == null
                        ? '未生成'
                        : '已就绪',
              ),
            ],
          ),
        ),
        const SectionHeader(title: '常用功能'),
        EntryTile(
          icon: Icons.settings_outlined,
          title: '设置',
          subtitle: '外观、通知、AI 服务商与安全策略',
          onTap: () => push(const SettingsScreen()),
        ),
        EntryTile(
          icon: Icons.history_outlined,
          title: '历史日报',
          subtitle: '回看与对比往期内容',
          onTap: () => push(const HistoryScreen()),
        ),
        EntryTile(
          icon: Icons.calendar_today_outlined,
          title: '本周周报',
          subtitle: '按周汇总关注领域动态',
          onTap: () => push(const WeeklyReportScreen()),
        ),
        EntryTile(
          icon: Icons.storage_outlined,
          title: '数据管理',
          subtitle: '备份、清理与存储统计',
          onTap: () => push(const DataManagementScreen()),
        ),
        EntryTile(
          icon: Icons.article_outlined,
          title: '运行日志',
          subtitle: '查看与复制最近的运行记录',
          onTap: () => push(const LogViewerScreen()),
        ),
      ],
    );
  }
}

class _StatCell extends StatelessWidget {
  const _StatCell({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Expanded(
      child: Column(
        children: [
          Text(
            value,
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w800,
              color: AppStyle.brand,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class SectionHeader extends StatelessWidget {
  const SectionHeader({super.key, required this.title});
  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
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
            title,
            style: theme.textTheme.titleMedium
                ?.copyWith(fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }
}

class EntryTile extends StatelessWidget {
  const EntryTile({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      leading: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: AppStyle.accentColor(title).withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(icon, color: AppStyle.accentColor(title), size: 20),
      ),
      title: Text(title),
      subtitle: subtitle == null
          ? null
          : Text(
              subtitle!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
      trailing: const Icon(Icons.chevron_right, size: 18),
      onTap: onTap,
      contentPadding: const EdgeInsets.symmetric(
        horizontal: AppStyle.pagePadding,
      ),
      minLeadingWidth: 36,
    );
  }
}

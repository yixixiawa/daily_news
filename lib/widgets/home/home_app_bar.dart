import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_style.dart';
import '../../core/log.dart';
import '../../providers/app_state.dart';
import '../../screens/agents/agent_task_screen.dart';
import '../../screens/ai_chat_screen.dart';
import '../../screens/categories/category_screen.dart';
import '../../screens/diagnostics/observability_screen.dart';
import '../../screens/events/event_screen.dart';
import '../../screens/history_screen.dart';
import '../../screens/settings/agent_config_screen.dart';
import '../../screens/settings/data_management_screen.dart';
import '../../screens/settings/subscription_upgrade_screen.dart';
import '../../screens/settings_screen.dart';
import '../../screens/weekly_report_screen.dart';

/// 首页顶栏：品牌 Logo + 搜索 + 刷新 + 更多功能 + 头像
///
/// 保留原 [HomeScreen] AppBar 的全部功能入口，避免 UI 改版造成功能丢失。
class HomeAppBar extends StatefulWidget implements PreferredSizeWidget {
  const HomeAppBar({
    super.key,
    required this.onSearchChanged,
    required this.onAvatarTap,
    this.onResetOnboarding,
  });

  final ValueChanged<String> onSearchChanged;
  final VoidCallback onAvatarTap;
  final VoidCallback? onResetOnboarding;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  State<HomeAppBar> createState() => _HomeAppBarState();
}

class _HomeAppBarState extends State<HomeAppBar> {
  bool _searchOpen = false;
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _toggleSearch() {
    setState(() {
      _searchOpen = !_searchOpen;
      if (!_searchOpen) {
        _controller.clear();
        widget.onSearchChanged('');
      }
    });
  }

  void _push(Widget screen) {
    Navigator.push(context, MaterialPageRoute(builder: (_) => screen));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = context.watch<AppState>();

    return AppBar(
      elevation: 0,
      scrolledUnderElevation: 1,
      // 搜索展开时让出整个中间区域，避免窄屏 AppBar 溢出
      title: _searchOpen
          ? null
          : Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: AppStyle.brand,
              borderRadius: BorderRadius.circular(9),
            ),
            child: const Icon(Icons.auto_awesome, color: Colors.white, size: 18),
          ),
          const SizedBox(width: 9),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Daily News',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall
                      ?.copyWith(fontWeight: FontWeight.w800, height: 1.1),
                ),
                Text(
                  '每日 · 聚合 · 阅读',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    height: 1.2,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      actions: [
        if (_searchOpen)
          SizedBox(
            width: 190,
            child: TextField(
              controller: _controller,
              autofocus: true,
              decoration: InputDecoration(
                hintText: '搜索新闻、订阅或关键词…',
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                filled: true,
                fillColor: theme.colorScheme.surfaceContainerHigh,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(20),
                  borderSide: BorderSide.none,
                ),
                prefixIcon: const Icon(Icons.search, size: 18),
                suffixIcon: IconButton(
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: _toggleSearch,
                ),
              ),
              onChanged: widget.onSearchChanged,
            ),
          )
        else
          IconButton(
            icon: const Icon(Icons.search_outlined),
            tooltip: '搜索',
            onPressed: _toggleSearch,
          ),
        IconButton(
          icon: const Icon(Icons.refresh_outlined),
          tooltip: '生成日报',
          onPressed: state.isLoadingReport
              ? null
              : () {
                  AppLog.enter(Layers.ui, 'Home·刷新日报');
                  state.generateTodayReport();
                },
        ),
        PopupMenuButton<String>(
          icon: const Icon(Icons.more_vert),
          tooltip: '更多功能',
          onSelected: (v) {
            switch (v) {
              case 'chat':
                _push(AiChatScreen(report: state.todayReport));
              case 'weekly':
                _push(const WeeklyReportScreen());
              case 'categories':
                _push(const CategoryScreen());
              case 'events':
                _push(const EventScreen());
              case 'agent_tasks':
                _push(const AgentTaskScreen());
              case 'agent_config':
                _push(const AgentConfigScreen());
              case 'diagnostics':
                _push(const ObservabilityScreen());
              case 'data_management':
                _push(const DataManagementScreen());
              case 'subscription_upgrade':
                _push(const SubscriptionUpgradeScreen());
              case 'history':
                _push(const HistoryScreen());
              case 'settings':
                _push(
                  SettingsScreen(
                    onResetOnboarding: widget.onResetOnboarding,
                  ),
                );
              case 'regenerate':
                AppLog.enter(Layers.ui, 'Home·重新生成日报');
                state.generateTodayReport(forceRefresh: true);
            }
          },
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'chat', child: Text('AI 对话')),
            PopupMenuItem(value: 'history', child: Text('历史日报')),
            PopupMenuItem(value: 'weekly', child: Text('本周周报')),
            PopupMenuItem(value: 'categories', child: Text('分类管理')),
            PopupMenuItem(value: 'agent_tasks', child: Text('搜索任务中心')),
            PopupMenuItem(value: 'events', child: Text('新闻事件')),
            PopupMenuItem(value: 'agent_config', child: Text('Agent 配置')),
            PopupMenuItem(value: 'subscription_upgrade', child: Text('订阅规则')),
            PopupMenuItem(value: 'diagnostics', child: Text('运行诊断')),
            PopupMenuItem(value: 'data_management', child: Text('数据管理')),
            PopupMenuItem(value: 'settings', child: Text('设置')),
            PopupMenuItem(value: 'regenerate', child: Text('重新生成日报')),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(right: 12, left: 2),
          child: InkWell(
            onTap: widget.onAvatarTap,
            borderRadius: BorderRadius.circular(16),
            child: Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: AppStyle.brandDeep,
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.person_outline,
                color: Colors.white,
                size: 19,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

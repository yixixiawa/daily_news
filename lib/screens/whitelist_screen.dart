import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/log.dart';
import '../core/responsive.dart';
import '../models/domain_whitelist_entry.dart';
import '../providers/app_state.dart';
import '../services/database_service.dart';
import '../services/whitelist_learning_service.dart';

/// 域名白名单管理页（「设置 → 数据与安全」入口）
///
/// 解决「无法查看详细域名数据」的问题：
/// 逐条列出放行规则，标注类型（域名后缀 / 正则）、来源（内置 / 自动登记）、
/// 启用状态，并支持搜索、新增、停用与删除。
class WhitelistScreen extends StatefulWidget {
  const WhitelistScreen({super.key});

  @override
  State<WhitelistScreen> createState() => _WhitelistScreenState();
}

class _WhitelistScreenState extends State<WhitelistScreen> {
  final TextEditingController _search = TextEditingController();
  final TextEditingController _add = TextEditingController();
  bool _showAdd = false;

  @override
  void initState() {
    super.initState();
    // 进页面即刷新一次，避免沿用启动时的旧快照
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.read<AppState>().loadWhitelist();
    });
  }

  Future<void> _approve(DomainWhitelistEntry e) async {
    await context.read<AppState>().approveLearnedDomain(e);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('已放行 ${e.domainPattern}')));
  }

  Future<void> _reject(DomainWhitelistEntry e) async {
    await context.read<AppState>().rejectLearnedDomain(e);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text('已忽略 ${e.domainPattern}')));
  }

  /// 从历史日报中补学一次（用户可主动触发，用于"规则太少"时快速补充）
  Future<void> _learnFromHistory() async {
    final state = context.read<AppState>();
    final reports = state.history.isEmpty ? state.todayReport : null;
    final list = reports != null ? [reports] : state.history.take(10).toList();
    if (list.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('暂无历史日报可供学习')),
        );
      }
      return;
    }
    var pending = 0;
    for (final r in list) {
      final outcome =
          await WhitelistLearningService.instance.learnFromReport(r);
      pending += outcome.pending + outcome.approved;
    }
    await state.loadWhitelist();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(pending > 0 ? '已学习到 $pending 条新规则' : '没有发现新域名')),
    );
  }

  @override
  void dispose() {
    _search.dispose();
    _add.dispose();
    super.dispose();
  }

  List<DomainWhitelistEntry> _filtered(List<DomainWhitelistEntry> all) {
    final q = _search.text.trim().toLowerCase();
    if (q.isEmpty) return all;
    return all
        .where((e) => e.domainPattern.toLowerCase().contains(q))
        .toList();
  }

  Future<void> _addEntry() async {
    final pattern = _add.text.trim();
    if (pattern.isEmpty) return;
    AppLog.enter(Layers.ui, 'Whitelist·新增', pattern);
    final n = await context.read<AppState>().addWhitelist(pattern);
    if (!mounted) return;
    _add.clear();
    setState(() => _showAdd = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(n > 0 ? '已放行：$pattern' : '该规则已存在：$pattern')),
    );
  }

  Future<void> _confirmDelete(DomainWhitelistEntry e) async {
    final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('删除这条规则？'),
            content: Text('删除后 ${e.domainPattern} 将被安全策略拦截，'
                '相关网络请求会直接失败。'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('取消')),
              FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('删除')),
            ],
          ),
        ) ??
        false;
    if (!ok || !mounted) return;
    await context.read<AppState>().removeWhitelist(e.id!);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = context.watch<AppState>();
    final all = state.whitelist;
    final pending = state.pendingWhitelist;
    final list = _filtered(all);
    final activeCount =
        all.where((e) => e.isActive && e.status == WhitelistStatus.active).length;

    return Scaffold(
      appBar: AppBar(
        title: const Text('域名白名单'),
        actions: [
          IconButton(
            tooltip: '从历史日报学习',
            icon: const Icon(Icons.school_outlined),
            onPressed: _learnFromHistory,
          ),
          IconButton(
            tooltip: '新增规则',
            icon: const Icon(Icons.add),
            onPressed: () => setState(() => _showAdd = !_showAdd),
          ),
        ],
      ),
      body: Responsive.maxWidth(
        context,
        child: Column(
          children: [
          // 概览
          Container(
            margin: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: theme.colorScheme.primaryContainer.withValues(alpha: 0.6),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                const Icon(Icons.verified_user_outlined),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '共 ${all.length} 条规则，其中启用 $activeCount 条。'
                    '所有对外网络请求都会先经过这张表校验，'
                    '不在表内（或已停用）的域名会被直接拦截。',
                    style: theme.textTheme.bodySmall?.copyWith(height: 1.5),
                  ),
                ),
              ],
            ),
          ),
          // 学习建议（待用户确认）
          if (pending.isNotEmpty)
            Container(
              margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.colorScheme.tertiaryContainer,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.school_outlined, size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '学习建议 · ${pending.length} 条待确认',
                          style: theme.textTheme.titleSmall
                              ?.copyWith(fontWeight: FontWeight.bold),
                        ),
                      ),
                      TextButton(
                        onPressed: () async {
                          for (final e in List.of(pending)) {
                            await _approve(e);
                          }
                        },
                        child: const Text('全部放行'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '这些域名出现在你的日报来源中，但可信度不足以自动放行，'
                    '由你决定是否允许访问。',
                    style: theme.textTheme.labelSmall,
                  ),
                  const SizedBox(height: 8),
                  for (final e in pending.take(5))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(e.domainPattern,
                                    style: theme.textTheme.bodyMedium),
                                Text(
                                  '引用 ${e.hitCount} 次 · 可信度 '
                                  '${e.trustScore.toStringAsFixed(1)}',
                                  style: theme.textTheme.labelSmall,
                                ),
                              ],
                            ),
                          ),
                          TextButton(
                              onPressed: () => _approve(e),
                              child: const Text('放行')),
                          TextButton(
                              onPressed: () => _reject(e),
                              child: const Text('忽略')),
                        ],
                      ),
                    ),
                  if (pending.length > 5)
                    Text('…还有 ${pending.length - 5} 条，可在下方列表中处理',
                        style: theme.textTheme.labelSmall),
                ],
              ),
            ),
          // 搜索
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: TextField(
              controller: _search,
              decoration: InputDecoration(
                isDense: true,
                prefixIcon: const Icon(Icons.search, size: 20),
                hintText: '搜索域名',
                suffixIcon: _search.text.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: () => setState(() => _search.clear()),
                      ),
                border: const OutlineInputBorder(),
              ),
              onChanged: (_) => setState(() {}),
            ),
          ),
          // 新增输入
          if (_showAdd)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _add,
                      autofocus: true,
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText: '域名或正则',
                        hintText: r'example.com  或  re:^sub\.example\.com$',
                        border: OutlineInputBorder(),
                      ),
                      onSubmitted: (_) => _addEntry(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                      onPressed: _addEntry, child: const Text('放行')),
                ],
              ),
            ),
          // 列表
          Expanded(
            child: list.isEmpty
                ? Center(
                    child: Text(
                      all.isEmpty ? '暂无白名单规则' : '没有匹配的域名',
                      style: theme.textTheme.bodyMedium
                          ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.only(bottom: 24),
                    itemCount: list.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, i) {
                      final e = list[i];
                      final builtin =
                          DatabaseService.defaultWhitelist.contains(
                                  e.domainPattern);
                      return ListTile(
                        leading: Icon(
                          e.isRegex ? Icons.code : Icons.language,
                          color: e.isActive
                              ? theme.colorScheme.primary
                              : theme.colorScheme.outline,
                        ),
                        title: Text(
                          e.domainPattern,
                          style: TextStyle(
                            decoration: e.isActive
                                ? null
                                : TextDecoration.lineThrough,
                            color: e.isActive ? null : theme.colorScheme.outline,
                          ),
                        ),
                        subtitle: Text(
                          '${e.isRegex ? '正则匹配' : '域名后缀'} · '
                          '${builtin ? '内置' : e.sourceLabel} · '
                          '${e.statusLabel} · 引用 ${e.hitCount} 次'
                          '${e.trustScore > 0 ? ' · 可信度 ${e.trustScore.toStringAsFixed(1)}' : ''}'
                          ' · #${e.id}',
                          style: theme.textTheme.labelSmall,
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Switch(
                              value: e.isActive,
                              onChanged: (v) => context
                                  .read<AppState>()
                                  .setWhitelistActive(e.id!, v),
                            ),
                            IconButton(
                              icon: const Icon(Icons.delete_outline),
                              tooltip: '删除',
                              onPressed: e.id == null
                                  ? null
                                  : () => _confirmDelete(e),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
        ),
      ),
    );
  }
}

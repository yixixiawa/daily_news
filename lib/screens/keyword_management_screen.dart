import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/user_keyword.dart';
import '../providers/app_state.dart';

/// 关键词管理页：增删改查 + 权重可视化 + 智能推荐采纳
class KeywordManagementScreen extends StatefulWidget {
  const KeywordManagementScreen({super.key});

  @override
  State<KeywordManagementScreen> createState() => _KeywordManagementScreenState();
}

class _KeywordManagementScreenState extends State<KeywordManagementScreen> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _editWeight(UserKeyword kw) async {
    final controller = TextEditingController(text: kw.weight.toString());
    final result = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('调整「${kw.keyword}」权重'),
        content: TextField(
          controller: controller,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(
            labelText: '权重（-10 ~ 20）',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              final v = int.tryParse(controller.text);
              Navigator.pop(ctx, v?.clamp(-10, 20));
            },
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (result != null && mounted) {
      // 直接写入目标权重（范围已在数据库层 clamp 到 -10~20）
      await Provider.of<AppState>(context, listen: false)
          .setKeywordWeight(kw.keyword, result);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final theme = Theme.of(context);
    final maxWeight = state.keywords.isEmpty
        ? 1
        : state.keywords.map((k) => k.weight).reduce((a, b) => a > b ? a : b).abs().clamp(1, 9999);

    return Scaffold(
      appBar: AppBar(title: const Text('关键词管理')),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          // ---------- 新增 ----------
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _controller,
                    decoration: const InputDecoration(
                      hintText: '输入关键词，回车添加',
                      prefixIcon: Icon(Icons.add),
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onSubmitted: (v) async {
                      await state.addKeyword(v);
                      _controller.clear();
                    },
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () async {
                    await state.addKeyword(_controller.text);
                    _controller.clear();
                  },
                  child: const Text('添加'),
                ),
              ],
            ),
          ),

          // ---------- 列表 ----------
          if (state.keywords.isEmpty)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: Text('还没有关键词，先在上方添加几个吧')),
            ),
          for (final kw in state.keywords)
            ListTile(
              leading: Icon(
                kw.weight > 0 ? Icons.trending_up : Icons.label_outline,
                color: kw.weight > 0 ? theme.colorScheme.tertiary : null,
              ),
              title: Text(kw.keyword),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('权重 ${kw.weight}'),
                  const SizedBox(height: 4),
                  LinearProgressIndicator(
                    value: kw.weight.abs() / maxWeight,
                    minHeight: 4,
                    borderRadius: BorderRadius.circular(2),
                    color: kw.weight >= 0
                        ? theme.colorScheme.primary
                        : theme.colorScheme.error,
                  ),
                ],
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: const Icon(Icons.edit_outlined),
                    tooltip: '调整权重',
                    onPressed: () => _editWeight(kw),
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete_outline),
                    tooltip: '删除',
                    onPressed: () => state.removeKeyword(kw.keyword),
                  ),
                ],
              ),
            ),

          const SizedBox(height: 16),

          // ---------- 智能推荐 ----------
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: Row(
              children: [
                Icon(Icons.auto_awesome, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Text('你可能也关注',
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: theme.colorScheme.primary,
                      fontWeight: FontWeight.bold,
                    )),
                const Spacer(),
                TextButton.icon(
                  onPressed: () => state.refreshSuggestions(),
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('刷新推荐'),
                ),
              ],
            ),
          ),
          if (state.suggestions.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text('阅读日报并产生反馈后，这里会推荐相关新关键词',
                  style: TextStyle(color: Colors.grey)),
            )
          else
            for (final s in state.suggestions)
              ListTile(
                leading: const Icon(Icons.recommend_outlined),
                title: Text(s.keyword),
                subtitle: Text(s.reason),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      icon: const Icon(Icons.add_circle_outline),
                      tooltip: '添加',
                      onPressed: () => state.acceptSuggestion(s.keyword),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close),
                      tooltip: '忽略',
                      onPressed: () => state.dismissSuggestion(s.keyword),
                    ),
                  ],
                ),
              ),
        ],
      ),
    );
  }
}

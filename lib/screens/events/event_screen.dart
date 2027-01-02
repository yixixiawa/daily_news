import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/event_state.dart';

/// 新闻事件聚合页（§6.6 / §7.2 E）。
/// 展示事件下全部报道及来源、可解释评分维度与版本、手动合并/拆分与审计。
class EventScreen extends StatefulWidget {
  const EventScreen({super.key});

  @override
  State<EventScreen> createState() => _EventScreenState();
}

class _EventScreenState extends State<EventScreen> {
  final Set<String> _mergeSelection = {};
  final _topicController = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.read<EventState>().load();
    });
  }

  @override
  void dispose() {
    _topicController.dispose();
    super.dispose();
  }

  Future<void> _aggregate() async {
    final state = context.read<EventState>();
    final messenger = ScaffoldMessenger.of(context);
    try {
      final result = await state.aggregate(topic: _topicController.text.trim());
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(
        content: Text(
          '新增 ${result.newEvents} 个事件，复用 ${result.reusedEvents} 个，'
          '新增关联 ${result.linkedArticles} 条，评分 ${result.scoredArticles} 篇，'
          '待确认 ${result.uncertainPairs.length} 组',
        ),
      ));
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text('聚合失败：$e')));
    }
  }

  Future<void> _mergeSelected() async {
    final ids = _mergeSelection.toList();
    if (ids.length < 2) return;
    final state = context.read<EventState>();
    final messenger = ScaffoldMessenger.of(context);
    final target = ids.first;
    for (final source in ids.skip(1)) {
      await state.mergeEvents(source, target);
    }
    if (!mounted) return;
    setState(_mergeSelection.clear);
    await state.selectEvent(target);
    messenger.showSnackBar(
        const SnackBar(content: Text('已完成手动合并并写入审计')));
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<EventState>();
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('新闻事件')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: _topicController,
                    decoration: const InputDecoration(
                      labelText: '关注主题（用于相关性评分）',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: state.busy ? null : _aggregate,
                    icon: state.busy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.merge_type),
                    label: Text(state.busy ? '融合中…' : '融合并评分'),
                  ),
                  if (state.lastAggregation != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        '上次：新增事件 ${state.lastAggregation!.newEvents}'
                        ' · 待确认 ${state.lastAggregation!.uncertainPairs.length}'
                        ' · 文章级重复 ${state.lastAggregation!.articleDuplicates}',
                      ),
                    ),
                  if (state.error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text('错误：${state.error}',
                          style: TextStyle(color: theme.colorScheme.error)),
                    ),
                ],
              ),
            ),
          ),
          if (_mergeSelection.length >= 2)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: OutlinedButton.icon(
                onPressed: _mergeSelected,
                icon: const Icon(Icons.merge),
                label: Text('合并选中的 ${_mergeSelection.length} 个事件'),
              ),
            ),
          const SizedBox(height: 16),
          Text('事件列表', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          if (state.events.isEmpty)
            const Card(
                child: Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('暂无事件，点击「融合并评分」生成'))),
          for (final event in state.events)
            Card(
              child: CheckboxListTile(
                value: _mergeSelection.contains(event['event_id']),
                onChanged: (checked) => setState(() {
                  if (checked == true) {
                    _mergeSelection.add(event['event_id'] as String);
                  } else {
                    _mergeSelection.remove(event['event_id']);
                  }
                }),
                title: Text('${event['title']}'),
                subtitle: Text('状态 ${event['status']} · ${event['merge_version']}'
                    ' · 最近更新 ${event['last_seen_at']}'),
                secondary: IconButton(
                  icon: const Icon(Icons.open_in_new),
                  tooltip: '查看报道',
                  onPressed: () => state.selectEvent(event['event_id'] as String),
                ),
              ),
            ),
          if (state.selectedEventId != null) ...[
            const SizedBox(height: 16),
            Text('事件下报道与评分', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            if (state.selectedEventArticles.isEmpty)
              const Card(child: Padding(
                  padding: EdgeInsets.all(16), child: Text('该事件暂无报道'))),
            for (final row in state.selectedEventArticles)
              Card(
                child: ListTile(
                  title: Text('${row['title']}'),
                  subtitle: Text(
                    '来源 ${row['match_source']} · 置信度 ${row['match_confidence'] ?? '-'}'
                    ' · 评分 ${row['quality_score'] ?? '-'} (${row['scoring_version'] ?? '-'})',
                  ),
                  trailing: TextButton(
                    onPressed: () => state.splitArticle(row['article_id'] as String),
                    child: const Text('拆分'),
                  ),
                ),
              ),
          ],
          const SizedBox(height: 16),
          Text('合并 / 拆分审计', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          if (state.audits.isEmpty)
            const Card(
                child: Padding(
                    padding: EdgeInsets.all(16), child: Text('暂无审计记录'))),
          for (final audit in state.audits)
            ListTile(
              dense: true,
              title: Text('${audit.action.value} · ${audit.sourceEventId} → ${audit.targetEventId}'),
              subtitle: Text('操作者 ${audit.actor.value} · ${audit.reason ?? ''}'
                  ' · ${audit.createdAt.toIso8601String()}'),
            ),
        ],
      ),
    );
  }
}

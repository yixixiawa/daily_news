import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/daily_report.dart';
import '../providers/app_state.dart';
import '../services/preferences_service.dart';
import '../widgets/report_card.dart';
import 'report_compare_screen.dart';

/// 历史日报回顾 + 本周关注焦点复盘 + 搜索 + 对比
class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key});

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  final _search = TextEditingController();
  List<DailyReport> _filtered = [];
  bool _searching = false;

  @override
  void initState() {
    super.initState();
    _search.addListener(_onSearchChanged);
  }

  @override
  void dispose() {
    _search.removeListener(_onSearchChanged);
    _search.dispose();
    super.dispose();
  }

  void _onSearchChanged() {
    final q = _search.text.trim();
    if (q.isEmpty) {
      setState(() {
        _searching = false;
        _filtered = [];
      });
      return;
    }
    setState(() => _searching = true);
    context.read<AppState>().searchHistory(q).then((res) {
      if (mounted) setState(() => _filtered = res);
    });
  }

  String _yesterdayStr() {
    final d = DateTime.now().subtract(const Duration(days: 1));
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final theme = Theme.of(context);
    final list = _searching ? _filtered : state.history;

    // 对比：今日 vs 昨日
    final today = state.todayReport;
    final yesterday = state.history
        .where((r) => r.reportDate == _yesterdayStr())
        .firstOrNull;

    return Scaffold(
      appBar: AppBar(title: const Text('历史日报')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              controller: _search,
              decoration: InputDecoration(
                hintText: '搜索历史日报内容…',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _search.text.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear),
                        onPressed: () => _search.clear(),
                      )
                    : null,
                border: const OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ),
          if (!_searching && today != null && yesterday != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: FilledButton.tonalIcon(
                icon: const Icon(Icons.compare_arrows),
                label: const Text('对比 今日 vs 昨日'),
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => ReportCompareScreen(
                      reportA: today,
                      reportB: yesterday,
                      labelA: '今日',
                      labelB: '昨日',
                    ),
                  ),
                ),
              ),
            ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(vertical: 8),
              children: [
                if (!_searching) _FocusSummary(state: state, theme: theme),
                for (final DailyReport r in list)
                  ReportCard(report: r, compact: true),
                if (list.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(32),
                    child: Center(
                      child: Text(_searching
                          ? '没有匹配「${_search.text}」的日报'
                          : '暂无历史日报（当前保留 '
                              '${formatRetentionDays(state.retentionDays)}）'),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// "本周关注焦点"复盘卡片：基于用户反馈生成摘要
class _FocusSummary extends StatelessWidget {
  const _FocusSummary({required this.state, required this.theme});

  final AppState state;
  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    final counts = state.keywordFeedbackCounts;
    final top = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final topKeywords = top.take(3).toList();

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      elevation: 0,
      color: theme.colorScheme.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Icon(Icons.insights,
                  color: theme.colorScheme.onPrimaryContainer),
              const SizedBox(width: 8),
              Text('本期关注焦点',
                  style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                      color: theme.colorScheme.onPrimaryContainer)),
            ]),
            const SizedBox(height: 12),
            if (topKeywords.isEmpty)
              Text('阅读日报时点击"更多/更少"反馈，这里会生成你的关注轨迹复盘。',
                  style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onPrimaryContainer))
            else
              Text(
                '你最近最关注：${topKeywords.map((e) => '「${e.key}」（互动 ${e.value} 次）').join('、')}',
                style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onPrimaryContainer,
                    height: 1.6),
              ),
            const SizedBox(height: 12),
            if (topKeywords.isNotEmpty)
              Column(
                children: [
                  for (final e in topKeywords)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: _TrendBar(
                        label: e.key,
                        value: e.value,
                        maxValue: topKeywords.first.value,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _TrendBar extends StatelessWidget {
  const _TrendBar({
    required this.label,
    required this.value,
    required this.maxValue,
    required this.color,
  });

  final String label;
  final int value;
  final int maxValue;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        SizedBox(
          width: 80,
          child: Text(label,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: LinearProgressIndicator(
            value: maxValue == 0 ? 0 : value / maxValue,
            minHeight: 8,
            borderRadius: BorderRadius.circular(4),
            color: color,
            backgroundColor: theme.colorScheme.surfaceContainerHighest,
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 24,
          child: Text('$value',
              textAlign: TextAlign.right,
              style: theme.textTheme.labelSmall),
        ),
      ],
    );
  }
}

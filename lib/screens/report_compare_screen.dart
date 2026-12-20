import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';

import '../models/daily_report.dart';

/// 多日报对比：并列展示两份日报的标题/摘要/关键词差异
class ReportCompareScreen extends StatelessWidget {
  const ReportCompareScreen({
    super.key,
    required this.reportA,
    required this.reportB,
    this.labelA = 'A',
    this.labelB = 'B',
  });

  final DailyReport reportA;
  final DailyReport reportB;
  final String labelA;
  final String labelB;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final setA = reportA.keywords.toSet();
    final setB = reportB.keywords.toSet();
    final added = setA.difference(setB).toList(); // 在 A 但不在 B
    final removed = setB.difference(setA).toList(); // 在 B 但不在 A
    final common = setA.intersection(setB).toList();

    return Scaffold(
      appBar: AppBar(title: const Text('日报对比')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // 关键词差异
          Card(
            elevation: 0,
            color: theme.colorScheme.primaryContainer.withValues(alpha: 0.5),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('关键词变化',
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.bold)),
                  const SizedBox(height: 12),
                  _DiffRow(
                    label: '新增',
                    color: theme.colorScheme.primary,
                    keywords: added,
                  ),
                  _DiffRow(
                    label: '消失',
                    color: theme.colorScheme.error,
                    keywords: removed,
                  ),
                  _DiffRow(
                    label: '共同',
                    color: theme.colorScheme.onSurfaceVariant,
                    keywords: common,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          _ReportCompareCard(
            theme: theme,
            label: labelA,
            date: reportA.reportDate,
            title: reportA.title,
            summary: reportA.summary,
            content: reportA.content,
          ),
          const SizedBox(height: 12),
          _ReportCompareCard(
            theme: theme,
            label: labelB,
            date: reportB.reportDate,
            title: reportB.title,
            summary: reportB.summary,
            content: reportB.content,
          ),
        ],
      ),
    );
  }
}

class _DiffRow extends StatelessWidget {
  const _DiffRow({
    required this.label,
    required this.color,
    required this.keywords,
  });
  final String label;
  final Color color;
  final List<String> keywords;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 40,
            child: Text(label,
                style: theme.textTheme.labelMedium
                    ?.copyWith(color: color, fontWeight: FontWeight.bold)),
          ),
          Expanded(
            child: keywords.isEmpty
                ? Text('—',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: theme.colorScheme.onSurfaceVariant))
                : Wrap(
                    spacing: 6,
                    children: keywords
                        .map((k) => Chip(
                              label: Text(k, style: theme.textTheme.labelSmall),
                              visualDensity: VisualDensity.compact,
                              backgroundColor:
                                  theme.colorScheme.surfaceContainerHighest,
                            ))
                        .toList(),
                  ),
          ),
        ],
      ),
    );
  }
}

class _ReportCompareCard extends StatelessWidget {
  const _ReportCompareCard({
    required this.theme,
    required this.label,
    required this.date,
    required this.title,
    required this.summary,
    required this.content,
  });
  final ThemeData theme;
  final String label;
  final String date;
  final String title;
  final String summary;
  final String content;

  @override
  Widget build(BuildContext context) {
    return Card(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primary,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(label,
                      style: theme.textTheme.labelSmall
                          ?.copyWith(color: theme.colorScheme.onPrimary)),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(date,
                      style: theme.textTheme.labelMedium
                          ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(title,
                style: theme.textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            Text(summary,
                style: theme.textTheme.bodyMedium?.copyWith(height: 1.6)),
            const SizedBox(height: 8),
            MarkdownBody(
              data: content.isEmpty ? '（无内容）' : content,
              selectable: true,
              styleSheet: MarkdownStyleSheet.fromTheme(theme).copyWith(
                p: theme.textTheme.bodySmall?.copyWith(height: 1.6),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

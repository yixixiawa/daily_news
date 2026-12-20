import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/daily_report.dart';
import '../providers/app_state.dart';
import '../services/share_export_service.dart';

/// 周报：聚合最近 7 天日报（本地生成，无需联网）
class WeeklyReportScreen extends StatelessWidget {
  const WeeklyReportScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final theme = Theme.of(context);

    final now = DateTime.now();
    final cutoff = now.subtract(const Duration(days: 7));
    final week = state.history.where((r) {
      try {
        final d = DateTime.parse(r.reportDate);
        return d.isAfter(cutoff);
      } catch (_) {
        return false;
      }
    }).toList();

    // 关键词频率统计
    final freq = <String, int>{};
    for (final r in week) {
      for (final k in r.keywords) {
        freq[k] = (freq[k] ?? 0) + 1;
      }
    }
    final topKeywords = freq.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final top = topKeywords.take(8).toList();

    final digest = _buildDigest(week, topKeywords);

    return Scaffold(
      appBar: AppBar(
        title: const Text('本周周报'),
        actions: [
          IconButton(
            icon: const Icon(Icons.share_outlined),
            tooltip: '分享周报',
            onPressed: () => ShareExportService.instance
                .shareText(_asReport(week, digest)),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            elevation: 0,
            color: theme.colorScheme.primaryContainer.withValues(alpha: 0.5),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('近 7 天概览',
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.bold)),
                  const SizedBox(height: 12),
                  Text('共生成 ${week.length} 份日报',
                      style: theme.textTheme.bodyMedium),
                  Text('覆盖 ${freq.length} 个关注关键词',
                      style: theme.textTheme.bodyMedium),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          if (top.isNotEmpty) ...[
            Text('本周高频关注',
                style: theme.textTheme.titleSmall?.copyWith(
                  color: theme.colorScheme.primary,
                  fontWeight: FontWeight.bold,
                )),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final e in top)
                  Chip(
                    label: Text('${e.key} · ${e.value}天'),
                    backgroundColor: theme.colorScheme.secondaryContainer,
                  ),
              ],
            ),
            const SizedBox(height: 16),
          ],
          Card(
            elevation: 0,
            color: theme.colorScheme.surfaceContainerLow,
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Text(digest,
                  style: theme.textTheme.bodyMedium?.copyWith(height: 1.7)),
            ),
          ),
          const SizedBox(height: 16),
          if (week.isEmpty)
            const Center(child: Text('近 7 天还没有日报记录')),
        ],
      ),
    );
  }

  DailyReport _asReport(List<DailyReport> week, String digest) => DailyReport(
        reportDate: DateTime.now()
            .toIso8601String()
            .substring(0, 10),
        title: '本周周报（${week.length} 份日报汇总）',
        summary: digest.length > 80 ? digest.substring(0, 80) : digest,
        content: digest,
      );

  String _buildDigest(
      List<DailyReport> week, List<MapEntry<String, int>> topKeywords) {
    if (week.isEmpty) return '近 7 天暂无日报，生成几份日报后即可自动汇总本周关注轨迹。';
    final buf = StringBuffer();
    buf.writeln('## 本周关注焦点');
    if (topKeywords.isEmpty) {
      buf.writeln('本周未捕捉到明确的关键词主题。');
    } else {
      buf.writeln(topKeywords
          .take(5)
          .map((e) => '- ${e.key}（出现 ${e.value} 天）')
          .join('\n'));
    }
    buf.writeln('\n## 日报清单');
    for (final r in week.reversed) {
      buf.writeln('- ${r.reportDate}：${r.title}');
    }
    return buf.toString();
  }
}

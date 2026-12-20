import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/daily_report.dart';
import '../providers/app_state.dart';
import '../services/ai_service.dart';
import '../services/share_export_service.dart';
import '../services/tts_service.dart';
import 'feedback_buttons.dart';

/// 日报卡片：标题 + 日期 + 摘要 + 关键词标签 + 收藏 + 评分 + 分享/朗读 + 反馈
class ReportCard extends StatelessWidget {
  const ReportCard({
    super.key,
    required this.report,
    this.compact = false,
    this.showRating = false,
  });

  final DailyReport report;
  /// compact 模式用于历史列表，只展示摘要
  final bool compact;
  /// 是否展示 1-5 星评分（仅用于当日主日报）
  final bool showRating;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sentiment = AiService.instance.analyzeSentiment(
      '${report.title} ${report.summary} ${report.content}',
    );

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      elevation: 0,
      color: theme.colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 标题行 + 收藏 + 情绪标签
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    report.title,
                    style: theme.textTheme.titleLarge
                        ?.copyWith(fontWeight: FontWeight.bold),
                  ),
                ),
                Chip(
                  label: Text(sentiment.label,
                      style: theme.textTheme.labelSmall?.copyWith(
                          color: sentiment.isNegative
                              ? theme.colorScheme.error
                              : sentiment.isPositive
                                  ? theme.colorScheme.primary
                                  : theme.colorScheme.onSurfaceVariant)),
                  visualDensity: VisualDensity.compact,
                  backgroundColor: sentiment.isNegative
                      ? theme.colorScheme.errorContainer
                      : sentiment.isPositive
                          ? theme.colorScheme.primaryContainer
                          : theme.colorScheme.surfaceContainerHighest,
                ),
                IconButton(
                  icon: Icon(
                    report.isFavorite ? Icons.star : Icons.star_border,
                    color: report.isFavorite
                        ? theme.colorScheme.tertiary
                        : null,
                  ),
                  tooltip: report.isFavorite ? '取消收藏' : '收藏（长期保存）',
                  onPressed: () => context.read<AppState>().toggleFavorite(report),
                ),
              ],
            ),
            Text(
              report.reportDate,
              style: theme.textTheme.labelMedium
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            const SizedBox(height: 12),
            Text(
              report.summary,
              style: theme.textTheme.bodyMedium?.copyWith(height: 1.6),
            ),
            // 关键词标签
            if (report.keywords.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final kw in report.keywords)
                    Chip(
                      label: Text(kw, style: theme.textTheme.labelSmall),
                      visualDensity: VisualDensity.compact,
                      backgroundColor: theme.colorScheme.secondaryContainer,
                    ),
                ],
              ),
            ],
            // 评分
            if (showRating && report.id != null) ...[
              const SizedBox(height: 12),
              _RatingStars(reportId: report.id!, initial: context.read<AppState>().todayRating),
            ],
            // 操作按钮：朗读 / 分享 / 导出
            if (!compact) ...[
              const Divider(height: 24),
              _ActionRow(report: report),
              const Divider(height: 24),
              FeedbackButtons(
                keywords: report.keywords,
                onFeedback: (kw, type) =>
                    context.read<AppState>().submitFeedback(report.id ?? 0, kw, type),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 1-5 星评分
class _RatingStars extends StatefulWidget {
  const _RatingStars({required this.reportId, this.initial});
  final int reportId;
  final int? initial;

  @override
  State<_RatingStars> createState() => _RatingStarsState();
}

class _RatingStarsState extends State<_RatingStars> {
  int _hover = 0;
  late int _selected;

  @override
  void initState() {
    super.initState();
    _selected = widget.initial ?? 0;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Text('为日报评分：',
            style: theme.textTheme.labelMedium
                ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        const SizedBox(width: 4),
        for (var i = 1; i <= 5; i++)
          InkWell(
            onTap: () {
              setState(() => _selected = i);
              context.read<AppState>().submitRating(i);
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text('已评分：$i 星')),
              );
            },
            onHover: (h) => setState(() => _hover = h ? i : 0),
            child: Icon(
              (i <= (_hover == 0 ? _selected : _hover))
                  ? Icons.star_rounded
                  : Icons.star_outline_rounded,
              color: theme.colorScheme.tertiary,
              size: 28,
            ),
          ),
      ],
    );
  }
}

/// 朗读 / 分享 / 导出 操作行
///
/// 朗读状态统一监听 [TtsService.speaking]，避免在页面内各自维护布尔量
/// 导致「详情页已停止、卡片仍显示停止中」的状态不一致。
class _ActionRow extends StatelessWidget {
  const _ActionRow({required this.report});
  final DailyReport report;

  @override
  Widget build(BuildContext context) {
    final tts = TtsService.instance;
    final textToRead = '${report.title}。${report.summary}';

    return ValueListenableBuilder<bool>(
      valueListenable: tts.speaking,
      builder: (context, speaking, _) => Row(
        children: [
          Expanded(
            child: FilledButton.tonalIcon(
              onPressed: () => tts.toggle(textToRead),
              icon: Icon(speaking ? Icons.stop_circle : Icons.volume_up),
              label: Text(speaking ? '停止朗读' : '朗读摘要'),
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
            tooltip: '分享文本',
            icon: const Icon(Icons.share_outlined),
            onPressed: () => ShareExportService.instance.shareText(report),
          ),
          PopupMenuButton<String>(
            tooltip: '导出',
            icon: const Icon(Icons.download_outlined),
            onSelected: (v) {
              if (v == 'md') {
                ShareExportService.instance.exportMarkdown(report);
              } else if (v == 'pdf') {
                ShareExportService.instance.exportPdf(report);
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'md', child: Text('导出 Markdown')),
              PopupMenuItem(value: 'pdf', child: Text('导出 PDF')),
            ],
          ),
        ],
      ),
    );
  }
}

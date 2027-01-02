import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_style.dart';
import '../../models/daily_report.dart';
import '../../models/news_item.dart';
import '../../screens/news_detail_screen.dart';
import '../../services/tts_service.dart';

/// 最新资讯列表项（对齐设计稿：左纯色缩略图 + 右标题/摘要/元信息）
///
/// 不虚构阅读量、发布时间等数据中不存在的指标；元信息只显示真实存在的
/// 分类、来源与日报内序号。点击整卡进入 [NewsDetailScreen]。
class LatestNewsTile extends StatelessWidget {
  const LatestNewsTile({
    super.key,
    required this.item,
    required this.report,
    this.brief = true,
  });

  final NewsItem item;
  final DailyReport report;
  final bool brief;

  void _openDetail(BuildContext context) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => NewsDetailScreen(item: item, report: report),
      ),
    );
  }

  Future<void> _speak() async {
    final tts = TtsService.instance;
    if (tts.isSpeaking) {
      await tts.stop();
      return;
    }
    await tts.speak(item.speechText);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accent = AppStyle.accentColor(item.category);
    final icon = AppStyle.categoryIcon(item.category);

    final meta = <String>[
      if (item.category.isNotEmpty) item.category,
      if (item.hasSource) item.sourceDisplay,
      '第 ${item.index + 1} 条',
    ];

    return Card(
      margin: const EdgeInsets.symmetric(
        horizontal: AppStyle.pagePadding,
        vertical: 5,
      ),
      elevation: 0,
      color: theme.colorScheme.surfaceContainerLow,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppStyle.cardRadius),
      ),
      child: InkWell(
        onTap: () => _openDetail(context),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 纯色缩略图占位（后续可替换为真实新闻配图）
              Container(
                width: 84,
                height: 68,
                decoration: BoxDecoration(
                  color: accent,
                  borderRadius: BorderRadius.circular(AppStyle.tileRadius),
                ),
                child: Icon(icon, color: Colors.white, size: 28),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        height: 1.4,
                      ),
                    ),
                    if (item.hasDistinctSummary) ...[
                      const SizedBox(height: 4),
                      Text(
                        item.summary,
                        maxLines: brief ? 1 : 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          height: 1.45,
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            meta.join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        ValueListenableBuilder<bool>(
                          valueListenable: TtsService.instance.speaking,
                          builder: (_, speaking, _) => IconButton(
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                              minWidth: 28,
                              minHeight: 28,
                            ),
                            tooltip: speaking ? '停止朗读' : '朗读本条',
                            icon: Icon(
                              speaking
                                  ? Icons.stop_circle_outlined
                                  : Icons.volume_up_outlined,
                              size: 18,
                            ),
                            onPressed: _speak,
                          ),
                        ),
                        PopupMenuButton<String>(
                          padding: EdgeInsets.zero,
                          iconSize: 18,
                          onSelected: (v) async {
                            if (v == 'detail') {
                              _openDetail(context);
                            } else if (v == 'copy') {
                              await Clipboard.setData(
                                ClipboardData(text: item.title),
                              );
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('已复制标题')),
                                );
                              }
                            }
                          },
                          itemBuilder: (_) => const [
                            PopupMenuItem(value: 'detail', child: Text('查看详情')),
                            PopupMenuItem(value: 'copy', child: Text('复制标题')),
                          ],
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

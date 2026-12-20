import 'package:flutter/material.dart';

import '../models/daily_report.dart';
import '../models/news_item.dart';
import '../screens/news_detail_screen.dart';
import '../services/tts_service.dart';

/// 单条新闻卡片（竖屏优先）
///
/// - 精简模式：分类 + 标题 + 一句话要点（maxLines 少）
/// - 详细模式：额外展示正文预览与命中的关注关键词
/// - 整卡可点击 → 跳转 [NewsDetailScreen] 查看详情、来源与追问
class NewsItemCard extends StatefulWidget {
  const NewsItemCard({
    super.key,
    required this.item,
    required this.report,
    this.brief = false,
  });

  final NewsItem item;
  /// 所属日报（详情页用于 AI 追问 / 分享上下文）
  final DailyReport report;
  final bool brief;

  @override
  State<NewsItemCard> createState() => _NewsItemCardState();
}

class _NewsItemCardState extends State<NewsItemCard> {
  /// 当前这条是否由本卡片触发的朗读（避免多卡片共享状态时一起变「停止」）
  bool _mine = false;

  Future<void> _toggleSpeak() async {
    final tts = TtsService.instance;
    if (tts.isSpeaking) {
      await tts.stop();
      if (mounted) setState(() => _mine = false);
      return;
    }
    setState(() => _mine = true);
    await tts.speak(widget.item.speechText);
  }

  void _openDetail() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => NewsDetailScreen(item: widget.item, report: widget.report),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final item = widget.item;

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      elevation: 0,
      color: theme.colorScheme.surfaceContainerLow,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _openDetail,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 分类 + 序号
              Row(
                children: [
                  Icon(Icons.label_outline,
                      size: 14, color: theme.colorScheme.primary),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      item.category,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium
                          ?.copyWith(color: theme.colorScheme.primary),
                    ),
                  ),
                  const Spacer(),
                  Text('第 ${item.index + 1} 条',
                      style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant)),
                  const Icon(Icons.chevron_right, size: 18),
                ],
              ),
              const SizedBox(height: 8),
              // 标题
              Text(
                item.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.w600),
              ),
              // 要点 / 正文预览（与标题重复时不再展示，避免出现两行一样的字）
              if (item.hasDistinctSummary) ...[
                const SizedBox(height: 6),
                Text(
                  widget.brief ? item.summary : _preview(item),
                  maxLines: widget.brief ? 2 : 4,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    height: 1.6,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
              // 来源：这条内容是从哪个网站来的
              if (item.hasSource) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    Icon(Icons.travel_explore_outlined,
                        size: 13, color: theme.colorScheme.tertiary),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        '来源 · ${item.sourceDisplay}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall
                            ?.copyWith(color: theme.colorScheme.tertiary),
                      ),
                    ),
                  ],
                ),
              ],
              // 命中的关注关键词
              if (!widget.brief && item.keywords.isNotEmpty) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final k in item.keywords)
                      Chip(
                        label: Text(k, style: theme.textTheme.labelSmall),
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        backgroundColor: theme.colorScheme.secondaryContainer,
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
              // 操作行：朗读 / 来源 / 详情
              Row(
                children: [
                  ValueListenableBuilder<bool>(
                    valueListenable: TtsService.instance.speaking,
                    builder: (_, speaking, _) {
                      final active = speaking && _mine;
                      return IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: active ? '停止朗读' : '朗读本条',
                        icon: Icon(
                          active ? Icons.stop_circle_outlined : Icons.volume_up_outlined,
                          size: 20,
                        ),
                        onPressed: _toggleSpeak,
                      );
                    },
                  ),
                  if (item.hasUrl)
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: '查看来源',
                      icon: const Icon(Icons.link, size: 20),
                      onPressed: _openDetail,
                    ),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: _openDetail,
                    icon: const Icon(Icons.arrow_outward, size: 16),
                    label: const Text('详情'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 详细模式下的正文预览：去掉来源标注后取正文，比摘要短时回退摘要
  static String _preview(NewsItem item) {
    final body = item.body
        .replaceAll(RegExp(r'来源\s*[:：][^\s，,。;；)）】]*'), '')
        .replaceAll('\n', ' ')
        .trim();
    if (body.length <= item.summary.length) return item.summary;
    return body;
  }
}

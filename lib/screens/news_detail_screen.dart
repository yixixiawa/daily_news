import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';

import '../core/log.dart';
import '../core/responsive.dart';
import '../models/daily_report.dart';
import '../models/news_item.dart';
import '../services/report_parser.dart';
import '../services/share_export_service.dart';
import '../services/tts_service.dart';
import 'ai_chat_screen.dart';

/// 新闻详情路由页：由首页卡片点击进入
///
/// 提供「了解该新闻详细信息」的落地页：
/// 完整正文、来源链接（可复制后在浏览器打开）、朗读、分享、AI 追问。
///
/// 路由参数使用 [NewsItem] 对象（轻量，不走序列化），
/// 与首页共享同一份解析结果，避免二次解析。
class NewsDetailScreen extends StatelessWidget {
  const NewsDetailScreen({
    super.key,
    required this.item,
    required this.report,
  });

  final NewsItem item;
  final DailyReport report;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final plainBody = ReportParser.stripMarkdown(item.body);

    return Scaffold(
      appBar: AppBar(
        title: const Text('新闻详情'),
        actions: [
          ValueListenableBuilder<bool>(
            valueListenable: TtsService.instance.speaking,
            builder: (_, speaking, _) => IconButton(
              tooltip: speaking ? '停止朗读' : '朗读本条',
              icon: Icon(speaking ? Icons.stop_circle : Icons.volume_up),
              onPressed: () async {
                final tts = TtsService.instance;
                if (speaking) {
                  await tts.stop();
                } else {
                  await tts.speak('${item.title}。$plainBody');
                }
              },
            ),
          ),
          IconButton(
            tooltip: '分享',
            icon: const Icon(Icons.share_outlined),
            onPressed: () => _share(context),
          ),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(builder: (context, constraints) {
          final isWide = constraints.maxWidth >= Responsive.wideBreakpoint;

          // 窄屏：单列从上到下滚动
          if (!isWide) {
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: _buildChildren(context, theme, plainBody),
            );
          }

          // 宽屏：左 = 详细正文；右 = 元信息（分类、来源、命中关键词、追问、复制链接）
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 7,
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // 头部信息（分类 + 日期 + 标题）放在左列顶部
                        _buildHeader(context, theme),
                        const SizedBox(height: 16),
                        _buildBodyCard(context, theme),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  flex: 4,
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (item.hasDistinctSummary)
                          _HighlightBox(
                            icon: Icons.lightbulb_outline,
                            color: theme.colorScheme.secondaryContainer,
                            child: Text(item.summary,
                                style: theme.textTheme.bodyMedium
                                    ?.copyWith(height: 1.6)),
                          ),
                        if (item.hasSource)
                          Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: _HighlightBox(
                              icon: Icons.travel_explore_outlined,
                              color: theme.colorScheme.tertiaryContainer,
                              child: Text(
                                '本条内容检索自 ${item.sourceDisplay}'
                                '${item.hasUrl ? '\n${item.url}' : ''}',
                                style: theme.textTheme.bodySmall
                                    ?.copyWith(height: 1.5),
                              ),
                            ),
                          ),
                        const SizedBox(height: 12),
                        if (item.keywords.isNotEmpty)
                          Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            children: [
                              for (final k in item.keywords)
                                Chip(label: Text(k)),
                            ],
                          ),
                        const SizedBox(height: 16),
                        _buildAskButton(context),
                        const SizedBox(height: 12),
                        Text(
                          '提示：来源链接需通过系统浏览器访问，且必须落在「数据与安全」页的域名白名单内。',
                          style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          );
        }),
      ),
    );
  }

  /// 头部：分类 + 日期 + 标题
  Widget _buildHeader(BuildContext context, ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Chip(
              label: Text(item.category),
              visualDensity: VisualDensity.compact,
              backgroundColor: theme.colorScheme.primaryContainer,
            ),
            const SizedBox(width: 8),
            Text(report.reportDate,
                style: theme.textTheme.labelMedium
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          item.title,
          style: theme.textTheme.headlineSmall
              ?.copyWith(fontWeight: FontWeight.bold),
        ),
      ],
    );
  }

  /// 正文卡片（完整 Markdown）
  Widget _buildBodyCard(BuildContext context, ThemeData theme) {
    return Card(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: MarkdownBody(
          data: item.body,
          selectable: true,
          styleSheet: MarkdownStyleSheet.fromTheme(theme).copyWith(
            p: theme.textTheme.bodyMedium?.copyWith(height: 1.7),
          ),
        ),
      ),
    );
  }

  /// 追问 AI 按钮
  Widget _buildAskButton(BuildContext context) {
    return FilledButton.tonalIcon(
      onPressed: () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => AiChatScreen(report: report)),
      ),
      icon: const Icon(Icons.chat_bubble_outline),
      label: const Text('就这条内容追问 AI'),
    );
  }

  /// 窄屏下的完整子节点列表
  List<Widget> _buildChildren(
      BuildContext context, ThemeData theme, String plainBody) {
    return [
      _buildHeader(context, theme),
      const SizedBox(height: 16),
      if (item.hasDistinctSummary)
        _HighlightBox(
          icon: Icons.lightbulb_outline,
          color: theme.colorScheme.secondaryContainer,
          child: Text(item.summary,
              style: theme.textTheme.bodyMedium?.copyWith(height: 1.6)),
        ),
      if (item.hasSource)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: _HighlightBox(
            icon: Icons.travel_explore_outlined,
            color: theme.colorScheme.tertiaryContainer,
            child: Text(
              '本条内容检索自 ${item.sourceDisplay}'
              '${item.hasUrl ? '\n${item.url}' : ''}',
              style: theme.textTheme.bodySmall?.copyWith(height: 1.5),
            ),
          ),
        ),
      const SizedBox(height: 16),
      Text('详细内容',
          style: theme.textTheme.titleSmall
              ?.copyWith(color: theme.colorScheme.primary, fontWeight: FontWeight.bold)),
      const SizedBox(height: 8),
      _buildBodyCard(context, theme),
      if (item.keywords.isNotEmpty) ...[
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          children: [for (final k in item.keywords) Chip(label: Text(k))],
        ),
      ],
      if (item.hasUrl) ...[
        const SizedBox(height: 16),
        Card(
          elevation: 0,
          color: theme.colorScheme.surfaceContainerHighest,
          child: ListTile(
            leading: const Icon(Icons.link),
            title: Text(
              item.url!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall,
            ),
            subtitle: const Text('点击复制，可粘贴到浏览器打开'),
            trailing: const Icon(Icons.copy_all_outlined),
            onTap: () => _copyUrl(context),
          ),
        ),
      ],
      const SizedBox(height: 24),
      _buildAskButton(context),
      const SizedBox(height: 8),
      Text(
        '提示：来源链接需通过系统浏览器访问，且必须落在「数据与安全」页的域名白名单内。',
        style: theme.textTheme.labelSmall
            ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
      ),
    ];
  }

  Future<void> _copyUrl(BuildContext context) async {
    final url = item.url;
    if (url == null) return;
    await Clipboard.setData(ClipboardData(text: url));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('来源链接已复制')));
  }

  Future<void> _share(BuildContext context) async {
    AppLog.enter(Layers.ui, 'NewsDetail·分享');
    final text = '【${item.category}】${item.title}\n\n'
        '${item.summary}\n\n'
        '${item.url ?? ''}\n'
        '—— 来自《${report.title}》';
    await ShareExportService.instance.shareRawText(text, subject: item.title);
  }
}

/// 高亮要点框
class _HighlightBox extends StatelessWidget {
  const _HighlightBox({
    required this.icon,
    required this.color,
    required this.child,
  });

  final IconData icon;
  final Color color;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18),
          const SizedBox(width: 10),
          Expanded(child: child),
        ],
      ),
    );
  }
}

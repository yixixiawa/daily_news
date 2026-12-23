import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/responsive.dart';
import '../models/raw_article.dart';
import '../providers/collection_state.dart';
import '../widgets/source_card.dart';

/// 原始文章独立查询页：与 AI 日报历史互不依赖。
class RawArticlesScreen extends StatefulWidget {
  const RawArticlesScreen({super.key, this.sourceId, this.sourceName});

  final String? sourceId;
  final String? sourceName;

  @override
  State<RawArticlesScreen> createState() => _RawArticlesScreenState();
}

class _RawArticlesScreenState extends State<RawArticlesScreen> {
  final _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    await context.read<CollectionState>().loadArticles(
      sourceId: widget.sourceId,
      keyword: _search.text.trim(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<CollectionState>();
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.sourceName == null ? '原始文章' : '${widget.sourceName} · 原始文章',
        ),
      ),
      body: Center(
        child: Responsive.maxWidth(
          context,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                child: TextField(
                  controller: _search,
                  decoration: InputDecoration(
                    hintText: '按标题、摘要或正文搜索已采集文章',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: IconButton(
                      icon: const Icon(Icons.clear),
                      onPressed: () {
                        _search.clear();
                        _load();
                      },
                    ),
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                  onSubmitted: (_) => _load(),
                ),
              ),
              Expanded(
                child: state.running
                    ? const Center(child: CircularProgressIndicator())
                    : RefreshIndicator(
                        onRefresh: _load,
                        child: state.articles.isEmpty
                            ? ListView(
                                children: [
                                  SizedBox(height: 80),
                                  Center(child: Text('还没有采集到原始文章')),
                                  SizedBox(height: 8),
                                  Center(
                                    child: Text(
                                      '可在信息源详情页点击「立即采集」获取真实内容',
                                      style: TextStyle(fontSize: 12),
                                    ),
                                  ),
                                ],
                              )
                            : ListView.builder(
                                padding: const EdgeInsets.all(12),
                                itemCount: state.articles.length,
                                itemBuilder: (context, index) {
                                  final item = state.articles[index];
                                  return _ArticleCard(item: item);
                                },
                              ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ArticleCard extends StatelessWidget {
  const _ArticleCard({required this.item});

  final RawArticleWithSources item;

  @override
  Widget build(BuildContext context) {
    final article = item.article;
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        title: Text(article.title.isEmpty ? '（无标题）' : article.title),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (article.summary.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                article.summary,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ],
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                Chip(
                  visualDensity: VisualDensity.compact,
                  label: Text(article.extractionStatus.label),
                  backgroundColor:
                      article.extractionStatus == ExtractionStatus.failed
                      ? scheme.errorContainer
                      : null,
                ),
                Text(
                  '来源 ${item.sources.length} 个',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (article.publishedAt != null)
                  Text(
                    '发布 ${formatSourceTime(article.publishedAt!)}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                Text(
                  '采集 ${formatSourceTime(article.fetchedAt)}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
            if (article.extractionError != null)
              Text(
                '提取说明：${article.extractionError}',
                style: TextStyle(fontSize: 12, color: scheme.error),
              ),
          ],
        ),
        onTap: () => showDialog<void>(
          context: context,
          builder: (_) => AlertDialog(
            title: Text(article.title.isEmpty ? '（无标题）' : article.title),
            content: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('原始链接：${article.canonicalUrl}'),
                  Text(
                    '发布时间：${article.publishedAt?.toIso8601String() ?? '未知'}',
                  ),
                  Text('采集时间：${article.fetchedAt.toIso8601String()}'),
                  Text('提取状态：${article.extractionStatus.label}'),
                  if (article.extractionError != null)
                    Text('错误：${article.extractionError}'),
                  const Divider(),
                  Text('关联来源：'),
                  for (final source in item.sources)
                    Text('• ${source.sourceId} / ${source.originalUrl}'),
                  const Divider(),
                  SelectableText(
                    article.content.isEmpty ? '（无正文）' : article.content,
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('关闭'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

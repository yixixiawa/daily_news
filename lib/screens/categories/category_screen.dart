import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/category/news_category.dart';
import '../../providers/category_state.dart';
import '../../services/repositories/category_repository.dart';
import 'category_editor_sheet.dart';

/// 分类管理：分类树、新增/编辑/停用自定义分类、分类文章筛选与手动改分类。
class CategoryScreen extends StatefulWidget {
  const CategoryScreen({super.key});

  @override
  State<CategoryScreen> createState() => _CategoryScreenState();
}

class _CategoryScreenState extends State<CategoryScreen> {
  @override
  Widget build(BuildContext context) {
    final state = context.watch<CategoryState>();
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('分类管理'),
        actions: [
          IconButton(
            icon: const Icon(Icons.add),
            tooltip: '新增自定义分类',
            onPressed: () => _openEditor(context, state, null),
          ),
        ],
      ),
      body: state.loading && state.categories.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: state.load,
              child: ListView(
                padding: const EdgeInsets.all(12),
                children: [
                  if (state.error != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        '加载分类失败：${state.error}',
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ),
                  _CategoryTree(
                    nodes: state.tree,
                    counts: state.counts,
                    selectedId: state.selectedCategoryId,
                    onSelect: (id) => state.selectCategory(id),
                    onEdit: (c) => _openEditor(context, state, c),
                    onToggleActive: (c) => state.setActive(
                      c.categoryId,
                      !c.isActive,
                    ),
                  ),
                  const Divider(height: 24),
                  _FilteredArticles(state: state),
                ],
              ),
            ),
    );
  }

  Future<void> _openEditor(
    BuildContext context,
    CategoryState state,
    NewsCategory? existing,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => CategoryEditorSheet(
        category: existing,
        categories: state.categories,
        onSave: ({
          required String name,
          required String slug,
          String? parentId,
          required String description,
        }) async {
          if (existing == null) {
            await state.createCategory(
              name: name,
              slug: slug,
              parentId: parentId,
              description: description,
            );
          } else {
            await state.updateCategory(
              existing.copyWith(
                name: name,
                parentId: parentId,
                description: description,
              ),
            );
          }
        },
      ),
    );
    if (saved == true && mounted) {
      messenger.showSnackBar(const SnackBar(content: Text('分类已保存')));
    }
  }
}

class _CategoryTree extends StatelessWidget {
  const _CategoryTree({
    required this.nodes,
    required this.counts,
    required this.selectedId,
    required this.onSelect,
    required this.onEdit,
    required this.onToggleActive,
  });

  final List<CategoryNode> nodes;
  final Map<String, int> counts;
  final String? selectedId;
  final void Function(String id) onSelect;
  final void Function(NewsCategory category) onEdit;
  final void Function(NewsCategory category) onToggleActive;

  @override
  Widget build(BuildContext context) {
    if (nodes.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: Text('暂无分类，点击右上角新增')),
      );
    }
    return Column(children: [for (final node in nodes) _node(node, 0)]);
  }

  Widget _node(CategoryNode node, int depth) {
    final c = node.category;
    final selected = c.categoryId == selectedId;
    final count = counts[c.categoryId] ?? 0;
    return Column(
      children: [
        ListTile(
          contentPadding: EdgeInsets.only(left: 12.0 + depth * 18, right: 8),
          selected: selected,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          leading: Icon(
            depth == 0 ? Icons.folder_outlined : Icons.subdirectory_arrow_right,
            size: 18,
          ),
          title: Text(
            c.name,
            style: TextStyle(
              fontWeight: depth == 0 ? FontWeight.w600 : FontWeight.normal,
              decoration: c.isActive ? null : TextDecoration.lineThrough,
            ),
          ),
          subtitle: Text('${c.slug} · $count 篇'),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                icon: const Icon(Icons.edit_outlined, size: 18),
                tooltip: '编辑分类',
                onPressed: () => onEdit(c),
              ),
              IconButton(
                icon: Icon(
                  c.isActive ? Icons.block : Icons.restore,
                  size: 18,
                ),
                tooltip: c.isActive ? '停用分类' : '启用分类',
                onPressed: () => onToggleActive(c),
              ),
            ],
          ),
          onTap: () => onSelect(c.categoryId),
        ),
        for (final child in node.children) _node(child, depth + 1),
      ],
    );
  }
}

class _FilteredArticles extends StatelessWidget {
  const _FilteredArticles({required this.state});

  final CategoryState state;

  @override
  Widget build(BuildContext context) {
    final id = state.selectedCategoryId;
    if (id == null) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Text('选择上方任一分类以筛选新闻与手动调整分类'),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('分类下文章（${state.articleCount}）',
                style: Theme.of(context).textTheme.titleMedium),
            const Spacer(),
            FilterChip(
              label: const Text('含子分类'),
              selected: state.includeChildren,
              onSelected: state.setIncludeChildren,
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (state.articles.isEmpty)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('该分类下暂无文章，未分类文章不会被误删'),
          )
        else
          ...[
            for (final item in state.articles.take(20))
              Card(
                child: ListTile(
                  title: Text(
                    item.article.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    [
                      if (item.article.summary.isNotEmpty) item.article.summary,
                      '来源 ${item.sources.length} 个',
                    ].join(' · '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: const Icon(Icons.label_outline),
                  onTap: () =>
                      _showManualPicker(context, state, item.article.articleId),
                ),
              ),
            if (state.articleCount > 20)
              TextButton(
                onPressed: () => state.loadArticlesPage(limit: 50, offset: 20),
                child: const Text('加载更多（分页）'),
              ),
          ],
      ],
    );
  }

  Future<void> _showManualPicker(
    BuildContext context,
    CategoryState state,
    String articleId,
  ) async {
    final selected = await state.manualCategoriesOf(articleId);
    if (!context.mounted) return;
    final active = state.categories.where((c) => c.isActive).toList();
    final picked = <String>{...selected};
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: const Text('手动调整分类'),
          content: SizedBox(
            width: 320,
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final c in active)
                  CheckboxListTile(
                    title: Text(c.name),
                    value: picked.contains(c.categoryId),
                    onChanged: (v) => setState(() {
                      if (v == true) {
                        picked.add(c.categoryId);
                      } else {
                        picked.remove(c.categoryId);
                      }
                    }),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('保存（手动锁定）'),
            ),
          ],
        ),
      ),
    );
    if (confirmed == true) {
      await state.setManualCategories(articleId, picked.toList());
    }
  }
}

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/category_state.dart';

/// 新闻列表分类筛选条（支持分页与「未分类」筛选）。
class NewsCategoryFilter extends StatelessWidget {
  const NewsCategoryFilter({
    super.key,
    this.onChanged,
    this.includeUncategorized = true,
  });

  final ValueChanged<String?>? onChanged;
  final bool includeUncategorized;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<CategoryState>();
    final categories = state.categories.where((c) => c.isActive).toList();
    return SizedBox(
      height: 44,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        itemCount: categories.length + (includeUncategorized ? 1 : 0),
        separatorBuilder: (_, index) => const SizedBox(width: 8),
        itemBuilder: (_, index) {
          if (includeUncategorized && index == 0) {
            return FilterChip(
              label: const Text('全部/未分类'),
              selected: state.selectedCategoryId == null,
              onSelected: (_) {
                state.selectCategory(null);
                onChanged?.call(null);
              },
            );
          }
          final c = categories[index - (includeUncategorized ? 1 : 0)];
          return FilterChip(
            label: Text('${c.name} (${state.counts[c.categoryId] ?? 0})'),
            selected: state.selectedCategoryId == c.categoryId,
            onSelected: (_) {
              state.selectCategory(c.categoryId);
              onChanged?.call(c.categoryId);
            },
          );
        },
      ),
    );
  }
}

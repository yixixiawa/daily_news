import 'package:flutter/material.dart';

import '../../models/category/news_category.dart';

/// 新增/编辑分类弹窗：系统分类也允许改名与启停，但不允许删除。
class CategoryEditorSheet extends StatefulWidget {
  const CategoryEditorSheet({
    super.key,
    required this.categories,
    this.category,
    required this.onSave,
  });

  final NewsCategory? category;
  final List<NewsCategory> categories;
  final Future<void> Function({
    required String name,
    required String slug,
    String? parentId,
    required String description,
  }) onSave;

  @override
  State<CategoryEditorSheet> createState() => _CategoryEditorSheetState();
}

class _CategoryEditorSheetState extends State<CategoryEditorSheet> {
  late final TextEditingController _name;
  late final TextEditingController _slug;
  late final TextEditingController _description;
  String? _parentId;
  String? _error;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.category?.name ?? '');
    _slug = TextEditingController(text: widget.category?.slug ?? '');
    _description = TextEditingController(text: widget.category?.description ?? '');
    _parentId = widget.category?.parentId;
  }

  @override
  void dispose() {
    _name.dispose();
    _slug.dispose();
    _description.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.categories
        .where((c) => c.isActive && c.categoryId != widget.category?.categoryId)
        .toList();
    return Padding(
      padding: EdgeInsets.only(
        left: 16,
        right: 16,
        top: 16,
        bottom: MediaQuery.of(context).viewInsets.bottom + 16,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.category == null ? '新增自定义分类' : '编辑分类',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _name,
              decoration: const InputDecoration(labelText: '名称', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _slug,
              enabled: widget.category == null,
              decoration: const InputDecoration(
                labelText: 'slug（小写字母/数字/._-）',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _description,
              decoration: const InputDecoration(labelText: '描述', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<String?>(
              initialValue: _parentId,
              decoration: const InputDecoration(
                labelText: '父分类',
                border: OutlineInputBorder(),
              ),
              items: [
                const DropdownMenuItem<String?>(value: null, child: Text('顶级分类')),
                for (final c in active)
                  DropdownMenuItem<String?>(
                    value: c.categoryId,
                    child: Text(c.name),
                  ),
              ],
              onChanged: (v) => setState(() => _parentId = v),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _submit,
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _submit() async {
    if (_name.text.trim().isEmpty) {
      setState(() => _error = '请填写分类名称');
      return;
    }
    if (widget.category == null && _slug.text.trim().isEmpty) {
      setState(() => _error = '请填写 slug');
      return;
    }
    try {
      await widget.onSave(
        name: _name.text.trim(),
        slug: _slug.text.trim(),
        parentId: _parentId,
        description: _description.text.trim(),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      setState(() => _error = '$e');
    }
  }
}

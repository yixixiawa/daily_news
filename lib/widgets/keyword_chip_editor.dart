import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/user_keyword.dart';
import '../providers/app_state.dart';

/// 关键词编辑器：输入框 + Chip 展示 + 热门推荐一键添加
class KeywordChipEditor extends StatefulWidget {
  const KeywordChipEditor({super.key, this.suggestions = const []});

  final List<String> suggestions;

  @override
  State<KeywordChipEditor> createState() => _KeywordChipEditorState();
}

class _KeywordChipEditorState extends State<KeywordChipEditor> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _add(AppState state, String kw) async {
    final trimmed = kw.trim();
    if (trimmed.isEmpty) return;
    _controller.clear();
    _focusNode.requestFocus();
    await state.addKeyword(trimmed);
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _controller,
          focusNode: _focusNode,
          onSubmitted: (v) => _add(state, v),
          decoration: InputDecoration(
            hintText: '输入关键词，回车添加',
            prefixIcon: const Icon(Icons.add),
            suffixIcon: IconButton(
              icon: const Icon(Icons.send),
              onPressed: () => _add(state, _controller.text),
            ),
            border: const OutlineInputBorder(),
            isDense: true,
          ),
        ),
        const SizedBox(height: 16),
        if (state.keywords.isNotEmpty)
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final UserKeyword kw in state.keywords)
                InputChip(
                  label: Text(kw.keyword),
                  avatar: kw.weight > 0
                      ? Icon(Icons.trending_up,
                          size: 16, color: theme.colorScheme.tertiary)
                      : null,
                  deleteIcon: const Icon(Icons.close, size: 18),
                  onDeleted: () => state.removeKeyword(kw.keyword),
                  tooltip: kw.weight != 0 ? '当前权重 ${kw.weight}' : null,
                ),
            ],
          ),
        if (widget.suggestions.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text('试试这些：',
              style: theme.textTheme.labelMedium
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final s in widget.suggestions)
                if (!state.keywordValues.contains(s))
                  ActionChip(
                    label: Text(s),
                    onPressed: () => _add(state, s),
                  ),
            ],
          ),
        ],
      ],
    );
  }
}

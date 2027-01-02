import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/responsive.dart';
import '../models/editorial_run.dart';
import '../models/editorial_template.dart';
import '../providers/editorial_state.dart';

/// 编译模板管理与编译运行记录页。
///
/// - 内置模板只读：可设为当前模板、启停、复制为自定义模板；
/// - 自定义模板可新建、编辑（提示词/输出条数/输出 Token 上限）、删除；
/// - 下方展示最近编译运行：状态、模型、Token 消耗、拒绝数量与拒绝原因，
///   点击可查看逐条来源追溯。
class EditorialTemplateScreen extends StatefulWidget {
  const EditorialTemplateScreen({super.key});

  @override
  State<EditorialTemplateScreen> createState() =>
      _EditorialTemplateScreenState();
}

class _EditorialTemplateScreenState extends State<EditorialTemplateScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<EditorialState>().load();
    });
  }

  Future<void> _run(
    String action,
    Future<void> Function() fn,
    String okMsg,
  ) async {
    try {
      await fn();
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(okMsg)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('操作失败：$e')));
      }
    }
  }

  Future<void> _openEditor({EditorialTemplate? template}) async {
    final draft = await showDialog<_TemplateDraft>(
      context: context,
      builder: (_) => _TemplateEditorDialog(template: template),
    );
    if (draft == null || !mounted) return;
    final state = context.read<EditorialState>();
    if (template == null) {
      await _run(
        'create',
        () => state.createCustom(
          name: draft.name,
          description: draft.description,
          systemPrompt: draft.systemPrompt,
          maxOutputItems: draft.maxOutputItems,
          maxOutputTokens: draft.maxOutputTokens,
        ),
        '自定义模板已创建',
      );
    } else {
      await _run(
        'update',
        () => state.updateTemplate(
          template.copyWith(
            name: draft.name,
            description: draft.description,
            systemPrompt: draft.systemPrompt,
            maxOutputItems: draft.maxOutputItems,
            maxOutputTokens: draft.maxOutputTokens,
          ),
        ),
        '模板已更新',
      );
    }
  }

  Future<void> _duplicate(EditorialTemplate source) async {
    final controller = TextEditingController(text: '${source.name} 副本');
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('复制为自定义模板'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(labelText: '新模板名称'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty || !mounted) return;
    await _run(
      'duplicate',
      () =>
          context.read<EditorialState>().duplicateAsCustom(source, name: name),
      '已复制为自定义模板',
    );
  }

  Future<void> _confirmDelete(EditorialTemplate template) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除自定义模板？'),
        content: Text('将删除“${template.name}”。历史编译记录不会被删除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _run(
      'delete',
      () => context.read<EditorialState>().deleteTemplate(template.templateId),
      '模板已删除',
    );
  }

  void _previewTemplate(EditorialTemplate template) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('模板预览：${template.name}'),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '最多输出 ${template.maxOutputItems} 条 · '
                  '最大输出 ${template.maxOutputTokens} Token · '
                  '版本 v${template.version}',
                ),
                const SizedBox(height: 12),
                const Text(
                  '编辑指令',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 4),
                SelectableText(template.systemPrompt),
                const SizedBox(height: 12),
                const Text(
                  '公共强制规则（不可被模板覆盖）',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 4),
                SelectableText(EditorialTemplate.baseRules),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  void _showRun(EditorialRun run) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('编译记录 · ${run.status.label}'),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('运行 ID：${run.runId}'),
                Text('模板：${run.templateId}'),
                Text('模型：${run.model.isEmpty ? '（未记录）' : run.model}'),
                Text('时间：${_formatTime(run.createdAt)}'),
                Text(
                  '文章 ${run.articleCount} 篇 · 输出 ${run.outputCount} 条 · '
                  '拒绝 ${run.rejectedCount} 条',
                ),
                Text('Token：输入 ${run.inputTokens} / 输出 ${run.outputTokens}'),
                if (run.error != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    '错误/拒绝原因：${run.error}',
                    style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                  ),
                ],
                if (run.warnings.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  const Text(
                    '提示',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                  for (final w in run.warnings) Text('· $w'),
                ],
                if (run.itemTrace.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  const Text(
                    '来源追溯',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                  for (var i = 0; i < run.itemTrace.length; i++)
                    _traceTile(i + 1, run.itemTrace[i]),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Widget _traceTile(int index, Map<String, Object?> trace) {
    final ids = (trace['article_ids'] as List? ?? const []).join(', ');
    final urls = (trace['source_urls'] as List? ?? const []).join('\n');
    final claim = trace['claim_type'] == 'inference' ? '推断' : '事实';
    final confidence = switch (trace['confidence']) {
      'high' => '高',
      'low' => '低',
      _ => '中',
    };
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Text(
        '$index. ${trace['title'] ?? ''}\n'
        '   [$claim · 可信度$confidence] 文章：$ids\n'
        '   来源：$urls',
        style: const TextStyle(fontSize: 12),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<EditorialState>();
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('编译模板'),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: state.loading ? null : state.load,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Center(
        child: Responsive.maxWidth(
          context,
          child: state.loading && state.templates.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : RefreshIndicator(
                  onRefresh: state.load,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Text(
                          'AI 只能基于已采集的原始文章编译；模板决定整理方式，'
                          '不改变采集范围和来源校验规则。',
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                      const SizedBox(height: 8),
                      for (final template in state.templates)
                        _templateCard(template, state, theme),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: state.mutating ? null : () => _openEditor(),
                        icon: const Icon(Icons.add),
                        label: const Text('新建自定义模板'),
                      ),
                      const SizedBox(height: 20),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Row(
                          children: [
                            Text('最近编译记录', style: theme.textTheme.titleMedium),
                            const Spacer(),
                            TextButton(
                              onPressed: state.refreshRuns,
                              child: const Text('刷新记录'),
                            ),
                          ],
                        ),
                      ),
                      if (state.runs.isEmpty)
                        const Padding(
                          padding: EdgeInsets.all(16),
                          child: Text('暂无编译记录。生成日报后会在此显示模型、Token 消耗与拒绝原因。'),
                        )
                      else
                        for (final run in state.runs) _runTile(run, theme),
                    ],
                  ),
                ),
        ),
      ),
      floatingActionButton: state.mutating
          ? null
          : FloatingActionButton.extended(
              onPressed: () => _openEditor(),
              icon: const Icon(Icons.add),
              label: const Text('新建模板'),
            ),
    );
  }

  Widget _templateCard(
    EditorialTemplate template,
    EditorialState state,
    ThemeData theme,
  ) {
    final isActive = state.activeTemplateId == template.templateId;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        title: Row(
          children: [
            Flexible(child: Text(template.name)),
            const SizedBox(width: 6),
            if (template.isBuiltin)
              _badge(
                '内置',
                theme.colorScheme.secondaryContainer,
                theme.colorScheme.onSecondaryContainer,
              ),
            if (isActive) ...[
              const SizedBox(width: 4),
              _badge(
                '当前',
                theme.colorScheme.primaryContainer,
                theme.colorScheme.onPrimaryContainer,
              ),
            ],
            if (!template.enabled) ...[
              const SizedBox(width: 4),
              _badge(
                '已停用',
                theme.colorScheme.errorContainer,
                theme.colorScheme.onErrorContainer,
              ),
            ],
          ],
        ),
        subtitle: Text(
          '${template.description.isEmpty ? '（无说明）' : template.description}\n'
          '最多 ${template.maxOutputItems} 条 · ${template.maxOutputTokens} Token · '
          'v${template.version}',
        ),
        isThreeLine: true,
        onTap: () => _previewTemplate(template),
        trailing: PopupMenuButton<String>(
          tooltip: '模板操作',
          enabled: !state.mutating,
          onSelected: (value) async {
            switch (value) {
              case 'activate':
                await _run(
                  'activate',
                  () => state.setActiveTemplate(template.templateId),
                  '已设为当前编译模板：${template.name}',
                );
              case 'toggle':
                await _run(
                  'toggle',
                  () =>
                      state.setEnabled(template.templateId, !template.enabled),
                  template.enabled ? '模板已停用' : '模板已启用',
                );
              case 'duplicate':
                await _duplicate(template);
              case 'edit':
                await _openEditor(template: template);
              case 'delete':
                await _confirmDelete(template);
            }
          },
          itemBuilder: (_) => [
            if (!isActive && template.enabled)
              const PopupMenuItem(value: 'activate', child: Text('设为当前模板')),
            PopupMenuItem(
              value: 'toggle',
              child: Text(template.enabled ? '停用' : '启用'),
            ),
            const PopupMenuItem(value: 'duplicate', child: Text('复制为自定义模板')),
            if (!template.isBuiltin)
              const PopupMenuItem(value: 'edit', child: Text('编辑')),
            if (!template.isBuiltin)
              const PopupMenuItem(value: 'delete', child: Text('删除')),
          ],
        ),
      ),
    );
  }

  Widget _runTile(EditorialRun run, ThemeData theme) {
    final color = switch (run.status) {
      EditorialRunStatus.completed => theme.colorScheme.primary,
      EditorialRunStatus.budgetExceeded => theme.colorScheme.tertiary,
      EditorialRunStatus.rejected ||
      EditorialRunStatus.failed => theme.colorScheme.error,
      _ => theme.colorScheme.outline,
    };
    return Card(
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        leading: Icon(Icons.edit_note, color: color),
        title: Row(
          children: [
            Text(run.status.label, style: TextStyle(color: color)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                run.templateId,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall,
              ),
            ),
          ],
        ),
        subtitle: Text(
          '${_formatTime(run.createdAt)} · 输出 ${run.outputCount} 条 · '
          '拒绝 ${run.rejectedCount} 条 · Token ${run.inputTokens}/${run.outputTokens}'
          '${run.error == null ? '' : '\n${run.error}'}',
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
        ),
        onTap: () => _showRun(run),
      ),
    );
  }

  Widget _badge(String text, Color bg, Color fg) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
    decoration: BoxDecoration(
      color: bg,
      borderRadius: BorderRadius.circular(6),
    ),
    child: Text(text, style: TextStyle(fontSize: 11, color: fg)),
  );

  static String _formatTime(DateTime time) {
    final t = time.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} '
        '${two(t.hour)}:${two(t.minute)}';
  }
}

class _TemplateDraft {
  const _TemplateDraft({
    required this.name,
    required this.description,
    required this.systemPrompt,
    required this.maxOutputItems,
    required this.maxOutputTokens,
  });

  final String name;
  final String description;
  final String systemPrompt;
  final int maxOutputItems;
  final int maxOutputTokens;
}

class _TemplateEditorDialog extends StatefulWidget {
  const _TemplateEditorDialog({this.template});

  final EditorialTemplate? template;

  @override
  State<_TemplateEditorDialog> createState() => _TemplateEditorDialogState();
}

class _TemplateEditorDialogState extends State<_TemplateEditorDialog> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _description;
  late final TextEditingController _prompt;
  late final TextEditingController _maxItems;
  late final TextEditingController _maxTokens;

  @override
  void initState() {
    super.initState();
    final t = widget.template;
    _name = TextEditingController(text: t?.name ?? '');
    _description = TextEditingController(text: t?.description ?? '');
    _prompt = TextEditingController(text: t?.systemPrompt ?? '按我的方式整理输入材料：');
    _maxItems = TextEditingController(text: '${t?.maxOutputItems ?? 15}');
    _maxTokens = TextEditingController(text: '${t?.maxOutputTokens ?? 2000}');
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    _prompt.dispose();
    _maxItems.dispose();
    _maxTokens.dispose();
    super.dispose();
  }

  void _save() {
    if (!_form.currentState!.validate()) return;
    Navigator.pop(
      context,
      _TemplateDraft(
        name: _name.text.trim(),
        description: _description.text.trim(),
        systemPrompt: _prompt.text.trim(),
        maxOutputItems: int.parse(_maxItems.text.trim()),
        maxOutputTokens: int.parse(_maxTokens.text.trim()),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.template == null ? '新建自定义模板' : '编辑自定义模板'),
      content: SizedBox(
        width: 560,
        child: Form(
          key: _form,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFormField(
                  controller: _name,
                  decoration: const InputDecoration(labelText: '模板名称'),
                  validator: (v) =>
                      v == null || v.trim().isEmpty ? '请输入名称' : null,
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: _description,
                  decoration: const InputDecoration(labelText: '说明（可选）'),
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: _prompt,
                  minLines: 4,
                  maxLines: 8,
                  decoration: const InputDecoration(
                    labelText: '编辑指令',
                    helperText: '只描述整理方式；来源追溯与事实/推断等强制规则不可关闭',
                  ),
                  validator: (v) =>
                      v == null || v.trim().isEmpty ? '请输入编辑指令' : null,
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextFormField(
                        controller: _maxItems,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: '最多输出条数'),
                        validator: (v) {
                          final n = int.tryParse(v?.trim() ?? '');
                          if (n == null || n < 1) return '需为 ≥1 的整数';
                          return null;
                        },
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextFormField(
                        controller: _maxTokens,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: '最大输出 Token',
                        ),
                        validator: (v) {
                          final n = int.tryParse(v?.trim() ?? '');
                          if (n == null || n < 64) return '需为 ≥64 的整数';
                          return null;
                        },
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _save, child: const Text('保存')),
      ],
    );
  }
}

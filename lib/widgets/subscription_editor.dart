import 'package:flutter/material.dart';

import '../models/source_registry.dart';
import '../services/repositories/subscription_repository.dart';

class SubscriptionDraft {
  const SubscriptionDraft({
    required this.name,
    required this.description,
    required this.sourceIds,
    required this.enabled,
  });

  final String name;
  final String description;
  final List<String> sourceIds;
  final bool enabled;
}

class SubscriptionEditorSheet extends StatefulWidget {
  const SubscriptionEditorSheet({
    super.key,
    this.subscription,
    required this.sources,
  });

  final SubscriptionWithSources? subscription;
  final List<SourceWithEndpoints> sources;

  @override
  State<SubscriptionEditorSheet> createState() =>
      _SubscriptionEditorSheetState();
}

class _SubscriptionEditorSheetState extends State<SubscriptionEditorSheet> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _description;
  late final Set<String> _selected;
  late bool _enabled;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(
      text: widget.subscription?.profile.name ?? '',
    );
    _description = TextEditingController(
      text: widget.subscription?.profile.description ?? '',
    );
    _selected = {
      for (final source
          in widget.subscription?.sources ?? <SourceWithEndpoints>[])
        source.source.sourceId,
    };
    _enabled = widget.subscription?.profile.enabled ?? true;
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    super.dispose();
  }

  void _save() {
    if (!_form.currentState!.validate()) return;
    if (_selected.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('请至少选择一个信息源')));
      return;
    }
    Navigator.pop(
      context,
      SubscriptionDraft(
        name: _name.text.trim(),
        description: _description.text.trim(),
        sourceIds: _selected.toList(),
        enabled: _enabled,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.subscription == null ? '新建订阅方案' : '编辑订阅方案'),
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
                  decoration: const InputDecoration(labelText: '订阅名称'),
                  validator: (v) =>
                      v == null || v.trim().isEmpty ? '请输入名称' : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _description,
                  minLines: 1,
                  maxLines: 3,
                  decoration: const InputDecoration(labelText: '说明（可选）'),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('启用订阅'),
                  value: _enabled,
                  onChanged: (v) => setState(() => _enabled = v),
                ),
                const SizedBox(height: 8),
                Text(
                  '选择信息源（已选 ${_selected.length} 个）',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                if (widget.sources.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Text('尚无信息源，请先取消并添加信息源。'),
                  )
                else
                  for (final source in widget.sources)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: _selected.contains(source.source.sourceId),
                      onChanged: (checked) => setState(() {
                        if (checked == true) {
                          _selected.add(source.source.sourceId);
                        } else {
                          _selected.remove(source.source.sourceId);
                        }
                      }),
                      title: Text(source.source.name),
                      subtitle: Text(
                        source.source.enabled
                            ? '${source.source.baseDomain} · ${source.enabledEndpointCount} 个启用入口'
                            : '${source.source.baseDomain} · 来源已暂停',
                      ),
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

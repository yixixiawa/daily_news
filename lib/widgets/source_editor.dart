import 'package:flutter/material.dart';

import '../models/source_endpoint.dart';
import '../models/source_registry.dart';
import '../services/discovery/endpoint_inspector.dart';
import '../services/discovery/source_detector.dart';
import 'source_card.dart';

class SourceEditSheet extends StatefulWidget {
  const SourceEditSheet({super.key, required this.source});

  final SourceRegistry source;

  @override
  State<SourceEditSheet> createState() => _SourceEditSheetState();
}

class _SourceEditSheetState extends State<SourceEditSheet> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _description;
  late bool _enabled;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.source.name);
    _description = TextEditingController(text: widget.source.description);
    _enabled = widget.source.enabled;
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    super.dispose();
  }

  void _save() {
    if (!_form.currentState!.validate()) return;
    Navigator.pop(
      context,
      widget.source.copyWith(
        name: _name.text.trim(),
        description: _description.text.trim(),
        enabled: _enabled,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('编辑信息源'),
      content: SizedBox(
        width: 520,
        child: Form(
          key: _form,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: _name,
                  decoration: const InputDecoration(labelText: '信息源名称'),
                  validator: (v) =>
                      v == null || v.trim().isEmpty ? '请输入名称' : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  initialValue: widget.source.baseDomain,
                  readOnly: true,
                  decoration: const InputDecoration(labelText: '基础域名（由入口确定）'),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _description,
                  minLines: 1,
                  maxLines: 4,
                  decoration: const InputDecoration(labelText: '说明'),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('启用信息源'),
                  value: _enabled,
                  onChanged: (v) => setState(() => _enabled = v),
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

class SourceDraft {
  const SourceDraft({
    required this.name,
    required this.url,
    required this.description,
    required this.endpointType,
    required this.enabled,
  });

  final String name;
  final String url;
  final String description;
  final String endpointType;
  final bool enabled;
}

class SourceEditorSheet extends StatefulWidget {
  const SourceEditorSheet({super.key, this.url});

  final String? url;

  @override
  State<SourceEditorSheet> createState() => _SourceEditorSheetState();
}

class _SourceEditorSheetState extends State<SourceEditorSheet> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _url = TextEditingController();
  final _description = TextEditingController();
  String _type = 'webpage';
  bool _enabled = true;
  bool _checking = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    final initial = widget.url;
    if (initial != null) {
      _url.text = initial;
      _type = SourceDetector.detectFromUrl(initial) ?? 'webpage';
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    _description.dispose();
    super.dispose();
  }

  Future<void> _inspect() async {
    setState(() {
      _checking = true;
      _message = null;
    });
    try {
      final result = await EndpointInspector().inspect(_url.text);
      if (!mounted) return;
      setState(() {
        _type = result.detectedType;
        _message = '识别成功：${sourceTypeLabels[_type]}（HTTP ${result.statusCode}）';
      });
    } catch (e) {
      if (mounted) setState(() => _message = '识别失败：$e\n可手动指定获取方式后保存。');
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  void _save() {
    if (!_form.currentState!.validate()) return;
    try {
      SourceDetector.requireSafeUrl(_url.text);
    } on FormatException catch (e) {
      setState(() => _message = e.message);
      return;
    }
    Navigator.pop(
      context,
      SourceDraft(
        name: _name.text.trim(),
        url: _url.text.trim(),
        description: _description.text,
        endpointType: _type,
        enabled: _enabled,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('添加信息源'),
      content: SizedBox(
        width: 520,
        child: Form(
          key: _form,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: _name,
                  decoration: const InputDecoration(labelText: '信息源名称'),
                  validator: (v) =>
                      v == null || v.trim().isEmpty ? '请输入名称' : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _url,
                  keyboardType: TextInputType.url,
                  decoration: const InputDecoration(
                    labelText: '入口 URL',
                    hintText: 'https://example.com/feed.xml',
                  ),
                  onChanged: (_) {
                    final detected = SourceDetector.detectFromUrl(_url.text);
                    if (detected != null) setState(() => _type = detected);
                  },
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _checking ? null : _inspect,
                    icon: _checking
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.travel_explore),
                    label: Text(_checking ? '正在检测…' : '自动识别入口'),
                  ),
                ),
                DropdownButtonFormField<String>(
                  initialValue: _type,
                  decoration: const InputDecoration(
                    labelText: '获取方式（识别失败可手动指定）',
                  ),
                  items: [
                    for (final type in ['rss', 'atom', 'webpage', 'sitemap'])
                      DropdownMenuItem(
                        value: type,
                        child: Text(sourceTypeLabels[type]!),
                      ),
                  ],
                  onChanged: (v) => setState(() => _type = v!),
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
                  title: const Text('启用信息源'),
                  value: _enabled,
                  onChanged: (v) => setState(() => _enabled = v),
                ),
                if (_message != null)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      _message!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _checking ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _checking ? null : _save,
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class EndpointDraft {
  const EndpointDraft({
    required this.url,
    required this.type,
    required this.enabled,
  });

  final String url;
  final String type;
  final bool enabled;
}

class EndpointEditorSheet extends StatefulWidget {
  const EndpointEditorSheet({super.key, this.endpoint});

  final SourceEndpoint? endpoint;

  @override
  State<EndpointEditorSheet> createState() => _EndpointEditorSheetState();
}

class _EndpointEditorSheetState extends State<EndpointEditorSheet> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _url;
  late String _type;
  late bool _enabled;
  String? _message;

  @override
  void initState() {
    super.initState();
    final endpoint = widget.endpoint;
    _url = TextEditingController(text: endpoint?.endpointUrl ?? '');
    _type =
        endpoint?.endpointType ??
        (SourceDetector.detectFromUrl(_url.text) ?? 'webpage');
    _enabled = endpoint?.enabled ?? true;
  }

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  void _save() {
    if (!_form.currentState!.validate()) return;
    try {
      SourceDetector.requireSafeUrl(_url.text);
    } on FormatException catch (e) {
      setState(() => _message = e.message);
      return;
    }
    Navigator.pop(
      context,
      EndpointDraft(url: _url.text.trim(), type: _type, enabled: _enabled),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.endpoint == null ? '添加入口' : '编辑入口'),
      content: SizedBox(
        width: 520,
        child: Form(
          key: _form,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: _url,
                  keyboardType: TextInputType.url,
                  decoration: const InputDecoration(labelText: '入口 URL'),
                  onChanged: (_) {
                    final detected = SourceDetector.detectFromUrl(_url.text);
                    if (detected != null) setState(() => _type = detected);
                  },
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: _type,
                  decoration: const InputDecoration(labelText: '获取方式'),
                  items: [
                    for (final type in ['rss', 'atom', 'webpage', 'sitemap'])
                      DropdownMenuItem(
                        value: type,
                        child: Text(sourceTypeLabels[type]!),
                      ),
                  ],
                  onChanged: (v) => setState(() => _type = v!),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('启用入口'),
                  value: _enabled,
                  onChanged: (v) => setState(() => _enabled = v),
                ),
                if (_message != null)
                  Text(
                    _message!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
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

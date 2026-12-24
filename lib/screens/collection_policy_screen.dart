import 'package:flutter/material.dart';

import '../models/collection_policy.dart';
import '../models/source_registry.dart';
import '../services/database_service.dart';
import '../services/policies/natural_language_policy_parser.dart';
import '../services/repositories/policy_repository.dart';

/// 订阅级采集规则编辑页：关键词 AND/OR/NOT、正则、内容类型、语言、
/// 时间窗口与相关度阈值；支持自然语言转草稿后人工核对修改。
class CollectionPolicyScreen extends StatefulWidget {
  const CollectionPolicyScreen({
    super.key,
    required this.subscriptionId,
    required this.subscriptionName,
    this.sources = const [],
    this.repository,
  });

  final String subscriptionId;
  final String subscriptionName;
  final List<SourceWithEndpoints> sources;
  final PolicyRepository? repository;

  @override
  State<CollectionPolicyScreen> createState() => _CollectionPolicyScreenState();
}

class _CollectionPolicyScreenState extends State<CollectionPolicyScreen> {
  PolicyRepository? _repo;
  List<CollectionPolicy> _policies = [];
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final repo =
          widget.repository ??
          PolicyRepository(await DatabaseService.instance.database);
      _repo = repo;
      _policies = await repo.getAll(subscriptionId: widget.subscriptionId);
      _error = null;
    } catch (e) {
      _error = '$e';
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _openEditor({CollectionPolicy? existing}) async {
    final repo = _repo;
    if (repo == null) return;
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _PolicyEditorDialog(
        subscriptionId: widget.subscriptionId,
        sources: widget.sources,
        existing: existing,
        repo: repo,
      ),
    );
    if (saved == true) await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('${widget.subscriptionName} · 采集规则')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openEditor(),
        icon: const Icon(Icons.add),
        label: const Text('添加规则'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(child: Text('加载失败：$_error'))
          : _policies.isEmpty
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  '还没有采集规则。未配置规则时采集全部入口内容；'
                  '添加规则后可精确筛选标题、正文、时间范围和内容类型。',
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : ListView.builder(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
              itemCount: _policies.length,
              itemBuilder: (context, index) {
                final p = _policies[index];
                return Card(
                  child: ListTile(
                    title: Text(_scopeLabel(p)),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (p.includeKeywords.isNotEmpty)
                          Text(
                            '包含(${p.keywordMode.value})：${p.includeKeywords.join('、')}',
                          ),
                        if (p.excludeKeywords.isNotEmpty)
                          Text('排除：${p.excludeKeywords.join('、')}'),
                        if (p.timeWindowHours != null)
                          Text('时间窗口：最近 ${p.timeWindowHours} 小时'),
                        if (p.customSince != null || p.customUntil != null)
                          Text(
                            '自定义范围：${p.customSince?.toIso8601String() ?? '不限'} ~ '
                            '${p.customUntil?.toIso8601String() ?? '不限'}',
                          ),
                        if (p.contentTypes.isNotEmpty)
                          Text('内容类型：${p.contentTypes.join('、')}'),
                        Text('优先级 ${p.priority} · 相关度 ≥ ${p.minRelevance}'),
                      ],
                    ),
                    isThreeLine: true,
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Switch(
                          value: p.enabled,
                          onChanged: (v) async {
                            await _repo!.setEnabled(p.policyId, v);
                            await _load();
                          },
                        ),
                        IconButton(
                          icon: const Icon(Icons.edit_outlined),
                          onPressed: () => _openEditor(existing: p),
                        ),
                        IconButton(
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () async {
                            await _repo!.delete(p.policyId);
                            await _load();
                          },
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }

  String _scopeLabel(CollectionPolicy p) {
    if (p.endpointId != null) {
      for (final s in widget.sources) {
        for (final e in s.endpoints) {
          if (e.endpointId == p.endpointId) {
            return '${s.source.name} · ${e.endpointUrl}';
          }
        }
      }
      return '指定入口';
    }
    if (p.sourceId != null) {
      for (final s in widget.sources) {
        if (s.source.sourceId == p.sourceId) return s.source.name;
      }
      return '指定信息源';
    }
    return '订阅全局规则';
  }
}

class _PolicyEditorDialog extends StatefulWidget {
  const _PolicyEditorDialog({
    required this.subscriptionId,
    required this.sources,
    required this.repo,
    this.existing,
  });

  final String subscriptionId;
  final List<SourceWithEndpoints> sources;
  final PolicyRepository repo;
  final CollectionPolicy? existing;

  @override
  State<_PolicyEditorDialog> createState() => _PolicyEditorDialogState();
}

class _PolicyEditorDialogState extends State<_PolicyEditorDialog> {
  final _nl = TextEditingController();
  final _include = TextEditingController();
  final _exclude = TextEditingController();
  final _includePatterns = TextEditingController();
  final _excludePatterns = TextEditingController();
  final _contentTypes = TextEditingController();
  final _language = TextEditingController();
  final _hours = TextEditingController();
  final _customSince = TextEditingController();
  final _customUntil = TextEditingController();
  final _minRelevance = TextEditingController();
  final _priority = TextEditingController();
  String? _sourceId;
  String? _endpointId;
  KeywordMode _mode = KeywordMode.or;
  List<String> _notes = [];
  String? _error;

  @override
  void initState() {
    super.initState();
    final p = widget.existing;
    if (p != null) {
      _sourceId = p.sourceId;
      _endpointId = p.endpointId;
      _mode = p.keywordMode;
      _include.text = p.includeKeywords.join('、');
      _exclude.text = p.excludeKeywords.join('、');
      _includePatterns.text = p.includePatterns.join('\n');
      _excludePatterns.text = p.excludePatterns.join('\n');
      _contentTypes.text = p.contentTypes.join('、');
      _language.text = p.language ?? '';
      _hours.text = p.timeWindowHours?.toString() ?? '';
      _customSince.text = p.customSince?.toIso8601String() ?? '';
      _customUntil.text = p.customUntil?.toIso8601String() ?? '';
      _minRelevance.text = p.minRelevance.toString();
      _priority.text = p.priority.toString();
    } else {
      _minRelevance.text = '0';
      _priority.text = '0';
    }
  }

  @override
  void dispose() {
    for (final c in [
      _nl,
      _include,
      _exclude,
      _includePatterns,
      _excludePatterns,
      _contentTypes,
      _language,
      _hours,
      _customSince,
      _customUntil,
      _minRelevance,
      _priority,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  static List<String> _split(String s) => s
      .split(RegExp(r'[、,，\n;；]+'))
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();

  void _parseNaturalLanguage() {
    final draft = NaturalLanguagePolicyParser.parse(
      _nl.text,
      subscriptionId: widget.subscriptionId,
      sourceId: _sourceId,
      endpointId: _endpointId,
    );
    final p = draft.policy;
    setState(() {
      _notes = draft.notes;
      if (p.includeKeywords.isNotEmpty) {
        _include.text = p.includeKeywords.join('、');
      }
      if (p.excludeKeywords.isNotEmpty) {
        _exclude.text = p.excludeKeywords.join('、');
      }
      if (p.contentTypes.isNotEmpty) {
        _contentTypes.text = p.contentTypes.join('、');
      }
      if (p.language != null) _language.text = p.language!;
      if (p.timeWindowHours != null) _hours.text = p.timeWindowHours.toString();
    });
  }

  static DateTime? _parseDate(String raw, String label) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    final parsed = DateTime.tryParse(text);
    if (parsed == null) {
      throw FormatException('$label 格式应为 ISO8601，例如 2026-12-23T00:00:00Z');
    }
    return parsed.toUtc();
  }

  Future<void> _save() async {
    try {
      setState(() => _error = null);
      final sourceId = _sourceId;
      final endpointId = _endpointId;
      final policy = CollectionPolicy(
        policyId: widget.existing?.policyId,
        subscriptionId: widget.subscriptionId,
        sourceId: sourceId,
        endpointId: endpointId,
        includeKeywords: _split(_include.text),
        excludeKeywords: _split(_exclude.text),
        keywordMode: _mode,
        includePatterns: _split(_includePatterns.text),
        excludePatterns: _split(_excludePatterns.text),
        contentTypes: _split(_contentTypes.text)
            .map((e) => e.toLowerCase())
            .toList(),
        language: _language.text.trim().isEmpty ? null : _language.text.trim(),
        timeWindowHours: int.tryParse(_hours.text.trim()),
        customSince: _parseDate(_customSince.text, '自定义开始时间'),
        customUntil: _parseDate(_customUntil.text, '自定义结束时间'),
        minRelevance: double.tryParse(_minRelevance.text.trim()) ?? 0,
        priority: int.tryParse(_priority.text.trim()) ?? 0,
        enabled: widget.existing?.enabled ?? true,
        createdAt: widget.existing?.createdAt,
      );
      if (widget.existing == null) {
        await widget.repo.create(policy);
      } else {
        await widget.repo.update(policy);
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final endpoints = widget.sources
        .where((s) => _sourceId == null || s.source.sourceId == _sourceId)
        .expand((s) => s.endpoints)
        .toList();
    return AlertDialog(
      title: Text(widget.existing == null ? '添加采集规则' : '编辑采集规则'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('自然语言快速生成草稿（需人工核对后保存）'),
            const SizedBox(height: 6),
            TextField(
              controller: _nl,
              maxLines: 3,
              decoration: const InputDecoration(
                hintText: '例：获取最近24小时内有关Agent开发的内容。重点关注MCP、工具调用。排除营销软文。',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            TextButton.icon(
              onPressed: _parseNaturalLanguage,
              icon: const Icon(Icons.auto_awesome_outlined),
              label: const Text('解析为规则草稿'),
            ),
            for (final note in _notes)
              Text('• $note', style: const TextStyle(fontSize: 12)),
            const Divider(),
            DropdownButtonFormField<String?>(
              initialValue: _sourceId,
              decoration: const InputDecoration(labelText: '适用范围：信息源'),
              items: [
                const DropdownMenuItem<String?>(
                  value: null,
                  child: Text('订阅全局'),
                ),
                for (final s in widget.sources)
                  DropdownMenuItem<String?>(
                    value: s.source.sourceId,
                    child: Text(s.source.name),
                  ),
              ],
              onChanged: (v) => setState(() {
                _sourceId = v;
                _endpointId = null;
              }),
            ),
            if (_sourceId != null)
              DropdownButtonFormField<String?>(
                initialValue: _endpointId,
                decoration: const InputDecoration(labelText: '适用范围：入口（可选）'),
                items: [
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text('该来源全部入口'),
                  ),
                  for (final e in endpoints)
                    DropdownMenuItem<String?>(
                      value: e.endpointId,
                      child: Text(e.endpointUrl),
                    ),
                ],
                onChanged: (v) => setState(() => _endpointId = v),
              ),
            TextField(
              controller: _include,
              decoration: const InputDecoration(labelText: '包含关键词（顿号/逗号分隔）'),
            ),
            DropdownButtonFormField<KeywordMode>(
              initialValue: _mode,
              decoration: const InputDecoration(labelText: '包含关键词组合'),
              items: const [
                DropdownMenuItem(
                  value: KeywordMode.or,
                  child: Text('OR（任一命中）'),
                ),
                DropdownMenuItem(
                  value: KeywordMode.and,
                  child: Text('AND（全部命中）'),
                ),
              ],
              onChanged: (v) => setState(() => _mode = v ?? KeywordMode.or),
            ),
            TextField(
              controller: _exclude,
              decoration: const InputDecoration(labelText: '排除关键词（NOT）'),
            ),
            TextField(
              controller: _includePatterns,
              maxLines: 2,
              decoration: const InputDecoration(labelText: '包含正则（每行一条）'),
            ),
            TextField(
              controller: _excludePatterns,
              maxLines: 2,
              decoration: const InputDecoration(labelText: '排除正则（每行一条）'),
            ),
            TextField(
              controller: _contentTypes,
              decoration: const InputDecoration(
                labelText: '内容类型（news/release/issue/docs/report…）',
              ),
            ),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _language,
                    decoration: const InputDecoration(labelText: '语言（zh/en）'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _hours,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: '最近 N 小时'),
                  ),
                ),
              ],
            ),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _customSince,
                    decoration: const InputDecoration(
                      labelText: '自定义开始（ISO8601，可选）',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _customUntil,
                    decoration: const InputDecoration(
                      labelText: '自定义结束（ISO8601，可选）',
                    ),
                  ),
                ),
              ],
            ),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _minRelevance,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: '最低相关度'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _priority,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: '优先级'),
                  ),
                ),
              ],
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _save, child: const Text('保存规则')),
      ],
    );
  }
}

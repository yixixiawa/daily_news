import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/agent/agent_config.dart';
import '../../providers/agent_task_state.dart';

/// Agent 运行配置页（§7.2 B）。
/// 不开放任意 System Prompt 编辑；所有数值均受 [AgentConfig] 硬上限夹取。
class AgentConfigScreen extends StatefulWidget {
  const AgentConfigScreen({super.key});

  @override
  State<AgentConfigScreen> createState() => _AgentConfigScreenState();
}

class _AgentConfigScreenState extends State<AgentConfigScreen> {
  static const _angleLabels = [
    '技术进展 / 模型 / 发布',
    '企业动态 / 融资 / 合作',
    '产品发布 / 开源 / 工具',
    '政策 / 产业 / 国际',
    '最新报道',
  ];
  static const _knownProviders = ['google_news_rss', 'bing_news_rss'];

  late AgentConfig _draft;

  @override
  void initState() {
    super.initState();
    _draft = context.read<AgentTaskState>().config;
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AgentTaskState>();
    final theme = Theme.of(context);
    final enabledAngles = _draft.enabledAngleIndices.toSet();
    final enabledProviders = _draft.enabledProviderIds.toSet();
    final providerOptions = <String>{
      ..._knownProviders,
      ...enabledProviders,
    }.toList();

    return Scaffold(
      appBar: AppBar(title: const Text('Agent 配置')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('Worker 搜索角度模板', style: theme.textTheme.titleMedium),
          for (var i = 0; i < _angleLabels.length; i++)
            SwitchListTile(
              title: Text(_angleLabels[i]),
              value: enabledAngles.contains(i),
              onChanged: (on) => setState(() {
                final next = enabledAngles.toSet();
                if (on) {
                  next.add(i);
                } else if (next.length > 1) {
                  next.remove(i);
                }
                _draft = _draft.copyWith(enabledAngleIndices: next.toList()..sort());
              }),
            ),
          const Divider(),
          Text('启用的搜索服务（未勾选表示全部启用）',
              style: theme.textTheme.titleMedium),
          for (final provider in providerOptions)
            CheckboxListTile(
              title: Text(provider),
              value: enabledProviders.isEmpty || enabledProviders.contains(provider),
              onChanged: (_) => setState(() {
                if (enabledProviders.isEmpty) {
                  // 首次点击：仅保留除当前项之外的其余供应商
                  _draft = _draft.copyWith(
                    enabledProviderIds: providerOptions
                        .where((p) => p != provider)
                        .toList(),
                  );
                } else {
                  final next = enabledProviders.toSet();
                  if (!next.remove(provider)) next.add(provider);
                  _draft = _draft.copyWith(
                    enabledProviderIds: next.isEmpty ? const [] : next.toList(),
                  );
                }
              }),
            ),
          const Divider(),
          _limitRow('单 Worker 最大调用', _draft.maxRequestsPerWorker, 1,
              AgentConfig.hardMaxRequestsPerWorker, (v) =>
                  setState(() => _draft = _draft.copyWith(maxRequestsPerWorker: v))),
          _limitRow('并发 Worker 上限', _draft.maxConcurrentWorkers, 1,
              AgentConfig.hardMaxConcurrentWorkers, (v) =>
                  setState(() => _draft = _draft.copyWith(maxConcurrentWorkers: v))),
          _limitRow('批次 Worker 上限', _draft.maxWorkers, 1,
              AgentConfig.hardMaxWorkers, (v) =>
                  setState(() => _draft = _draft.copyWith(maxWorkers: v))),
          _limitRow('批次成本上限（请求单位）', _draft.maxCostUnits, 1,
              AgentConfig.hardMaxCostUnits, (v) =>
                  setState(() => _draft = _draft.copyWith(maxCostUnits: v))),
          _limitRow('失败重试次数', _draft.retryMaxAttempts, 1,
              AgentConfig.hardMaxRetryAttempts, (v) =>
                  setState(() => _draft = _draft.copyWith(retryMaxAttempts: v))),
          const SizedBox(height: 16),
          Row(
            children: [
              FilledButton(
                onPressed: () async {
                  final messenger = ScaffoldMessenger.of(context);
                  final saved = await state.updateConfig(_draft);
                  if (!mounted) return;
                  setState(() => _draft = saved);
                  messenger.showSnackBar(
                      const SnackBar(content: Text('Agent 配置已保存并应用硬上限')));
                },
                child: const Text('保存配置'),
              ),
              const SizedBox(width: 12),
              TextButton(
                onPressed: () async {
                  final restored = await state.updateConfig(AgentConfig.defaults);
                  if (!mounted) return;
                  setState(() => _draft = restored);
                },
                child: const Text('恢复默认'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text('所有上限均强制受硬边界约束，配置不会绕过预算与并发安全策略。',
              style: theme.textTheme.bodySmall),
        ],
      ),
    );
  }

  Widget _limitRow(
    String label,
    int value,
    int min,
    int max,
    void Function(int) onChanged,
  ) =>
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(child: Text('$label：$value / $max')),
          IconButton(
            icon: const Icon(Icons.remove_circle_outline),
            onPressed: value > min ? () => onChanged(value - 1) : null,
          ),
          IconButton(
            icon: const Icon(Icons.add_circle_outline),
            onPressed: value < max ? () => onChanged(value + 1) : null,
          ),
        ],
      );
}

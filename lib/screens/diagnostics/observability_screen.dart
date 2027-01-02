import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/observability_state.dart';

/// 运行可观测性页（§7.2 E）：批次/Worker 状态、费用、Token、下载量与错误。
class ObservabilityScreen extends StatefulWidget {
  const ObservabilityScreen({super.key});

  @override
  State<ObservabilityScreen> createState() => _ObservabilityScreenState();
}

class _ObservabilityScreenState extends State<ObservabilityScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.read<ObservabilityState>().refresh();
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<ObservabilityState>();
    final s = state.snapshot;
    return Scaffold(
      appBar: AppBar(
        title: const Text('运行诊断'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: '刷新指标',
            onPressed: state.refresh,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('批次状态', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 8),
                  for (final entry in s.batchStatusCounts.entries)
                    ListTile(
                      dense: true,
                      title: Text('${entry.key}：${entry.value}'),
                    ),
                  if (s.batchStatusCounts.isEmpty) const Text('暂无批次'),
                ],
              ),
            ),
          ),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('资源与产出', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 8),
                  Text('搜索 API 调用：${s.searchRequests}'),
                  Text('LLM 调用 / Token：${s.aiCalls} / '
                      '${s.aiInputTokens + s.aiOutputTokens}'),
                  Text('费用估算：${s.cost.toStringAsFixed(4)}'),
                  Text('下载字节数：${s.downloadBytes}'),
                  Text('采集文章数：${s.collectedArticles}'),
                  Text('去重 / 拒绝候选：${s.dedupeCount} / ${s.rejectedCandidates}'),
                  Text('分类失败数：${s.classificationFailures}'),
                  Text('批次平均耗时：${s.avgBatchDurationMs} ms'),
                ],
              ),
            ),
          ),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Worker 状态', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 8),
                  for (final entry in s.workerStatusCounts.entries)
                    Text('${entry.key}：${entry.value}'),
                  if (s.workerStatusCounts.isEmpty) const Text('暂无 Worker 记录'),
                ],
              ),
            ),
          ),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('最近可重试错误', style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 8),
                  for (final error in s.recentRetryableErrors) Text('· $error'),
                  if (s.recentRetryableErrors.isEmpty) const Text('无'),
                ],
              ),
            ),
          ),
          if (state.error != null)
            Text('加载失败：${state.error}',
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ],
      ),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/responsive.dart';
import '../models/source_endpoint.dart';
import '../models/source_registry.dart';
import '../providers/collection_state.dart';
import '../providers/source_state.dart';
import '../providers/subscription_state.dart';
import '../services/collectors/collection_service.dart';
import '../widgets/source_card.dart';
import 'raw_articles_screen.dart';
import '../widgets/source_editor.dart';

class SourceDetailScreen extends StatelessWidget {
  const SourceDetailScreen({super.key, required this.sourceId});

  final String sourceId;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<SourceState>();
    final source = state.sources
        .where((s) => s.source.sourceId == sourceId)
        .firstOrNull;
    return Scaffold(
      appBar: AppBar(
        title: Text(source?.source.name ?? '信息源详情'),
        actions: [
          if (source != null)
            IconButton(
              tooltip: '编辑信息源',
              icon: const Icon(Icons.edit_outlined),
              onPressed: () => _editSource(context, source.source),
            ),
          if (source != null)
            IconButton(
              tooltip: '查看原始文章',
              icon: const Icon(Icons.article_outlined),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => RawArticlesScreen(
                    sourceId: source.source.sourceId,
                    sourceName: source.source.name,
                  ),
                ),
              ),
            ),
          if (source != null)
            IconButton(
              tooltip: '删除信息源',
              icon: const Icon(Icons.delete_outline),
              onPressed: () => _deleteSource(context, source.source.sourceId),
            ),
        ],
      ),
      body: source == null
          ? Center(
              child: state.loading
                  ? const CircularProgressIndicator()
                  : Text('信息源不存在或已删除\n${state.error ?? ''}'),
            )
          : _content(context, state, source),
    );
  }

  Widget _content(
    BuildContext context,
    SourceState state,
    SourceWithEndpoints source,
  ) {
    return Center(
      child: Responsive.maxWidth(
        context,
        child: ListView(
          padding: const EdgeInsets.all(12),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      source.source.name,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 6),
                    Text(source.source.baseDomain),
                    if (source.source.description.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Text(source.source.description),
                    ],
                    const SizedBox(height: 8),
                    Text(
                      '${source.endpoints.length} 个入口，${source.enabledEndpointCount} 个启用',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text('采集入口', style: Theme.of(context).textTheme.titleMedium),
            const Text(
              '各入口可独立启停。类型识别与连通性检测不会采集或保存文章。',
              style: TextStyle(fontSize: 12),
            ),
            for (final endpoint in source.endpoints)
              _EndpointCard(state: state, endpoint: endpoint),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed:
                      context.watch<CollectionState?>()?.running == true ||
                          source.enabledEndpointCount == 0
                      ? null
                      : () => _collectSource(context, source),
                  icon: const Icon(Icons.download_for_offline_outlined),
                  label: Text(
                    context.watch<CollectionState?>()?.running == true
                        ? '采集中…'
                        : '立即采集全部启用入口',
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: state.mutating
                      ? null
                      : () => _addEndpoint(context, source.source.sourceId),
                  icon: const Icon(Icons.add),
                  label: const Text('添加采集入口'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            _TaskBudgetSummary(
              result: context.watch<CollectionState?>()?.lastResult,
            ),
            const SizedBox(height: 12),
            const Text(
              '采集会读取真实入口内容并保存原始文章；失败会记录明确原因，不会用 AI 补写正文。',
              style: TextStyle(fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _editSource(BuildContext context, SourceRegistry source) async {
    final updated = await showDialog(
      context: context,
      builder: (_) => SourceEditSheet(source: source),
    );
    if (updated == null || !context.mounted) return;
    await _run(
      context,
      () => context.read<SourceState>().updateSource(updated),
      '信息源已更新',
    );
  }

  Future<void> _addEndpoint(BuildContext context, String sourceId) async {
    final draft = await showDialog<EndpointDraft>(
      context: context,
      builder: (_) => const EndpointEditorSheet(),
    );
    if (draft == null || !context.mounted) return;
    await _run(
      context,
      () => context.read<SourceState>().addEndpoint(
        sourceId: sourceId,
        url: draft.url,
        endpointType: draft.type,
        enabled: draft.enabled,
      ),
      '入口已添加',
    );
  }

  Future<void> _collectSource(
    BuildContext context,
    SourceWithEndpoints source,
  ) async {
    final collection = context.read<CollectionState>();
    try {
      final results = await collection.collectSource(source);
      if (context.mounted) await context.read<SourceState>().load();
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(_summarizeResults(results))));
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('采集失败：$e')));
      }
    }
  }

  String _summarizeResults(List<CollectionRunResult> results) {
    if (results.isEmpty) return '没有启用的采集入口';
    final inserted = results.fold<int>(0, (s, r) => s + r.inserted);
    final updated = results.fold<int>(0, (s, r) => s + r.updated);
    final failed = results.fold<int>(0, (s, r) => s + r.failedArticles);
    final errors = results
        .where((r) => r.error != null)
        .map((r) => r.error!)
        .toList();
    final summary = '采集完成：新增 $inserted 篇，补全 $updated 篇，失败 $failed 篇';
    return errors.isEmpty ? summary : '$summary；${errors.first}';
  }

  Future<void> _deleteSource(BuildContext context, String sourceId) async {
    final state = context.read<SourceState>();
    final impact = await state.getDeleteImpact(sourceId);
    if (!context.mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除信息源？'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '将删除“${impact.sourceName}”及其 ${impact.endpointCount} 个入口，此操作不可撤销。',
              ),
              const SizedBox(height: 12),
              Text(
                impact.subscriptions.isEmpty
                    ? '当前没有订阅方案使用此来源。'
                    : '以下 ${impact.subscriptions.length} 个订阅将移除该来源，订阅本身不会被删除：',
              ),
              for (final sub in impact.subscriptions) Text('• ${sub.name}'),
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
            child: const Text('确认删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final subscriptions = context.read<SubscriptionState>();
    await _run(context, () async {
      await state.deleteSource(sourceId);
      await subscriptions.load();
    }, '信息源已删除');
    if (context.mounted) Navigator.pop(context);
  }

  Future<void> _run(
    BuildContext context,
    Future<void> Function() action,
    String success,
  ) async {
    try {
      await action();
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(success)));
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('操作失败：$e')));
      }
    }
  }
}

class _TaskBudgetSummary extends StatelessWidget {
  const _TaskBudgetSummary({required this.result});

  final CollectionRunResult? result;

  @override
  Widget build(BuildContext context) {
    final snapshot = result?.budgetSnapshot;
    final usage = result?.budgetUsage;
    if (result == null || snapshot == null || usage == null) {
      return const SizedBox.shrink();
    }
    final stopReason = result!.budgetStopReason ?? usage.stopReason;
    final remainingArticles = snapshot.maxArticlesPerJob - usage.articles < 0
        ? 0
        : snapshot.maxArticlesPerJob - usage.articles;
    final remainingRequests = snapshot.maxRequestsPerJob - usage.requests < 0
        ? 0
        : snapshot.maxRequestsPerJob - usage.requests;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '最近一次采集任务（计划量 / 实际量 / 剩余量）',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 6),
            Text(
              '任务文章：计划 ${snapshot.maxArticlesPerJob} 篇 · 实际 ${usage.articles} 篇 · '
              '剩余 $remainingArticles 篇',
            ),
            Text(
              '请求次数：计划 ${snapshot.maxRequestsPerJob} 次 · 实际 ${usage.requests} 次 · '
              '剩余 $remainingRequests 次',
            ),
            Text(
              '下载字节：计划 ${snapshot.maxDownloadBytesPerJob} B · 实际 ${usage.bytes} B · '
              '剩余 ${(snapshot.maxDownloadBytesPerJob - usage.bytes) < 0 ? 0 : snapshot.maxDownloadBytesPerJob - usage.bytes} B',
            ),
            const SizedBox(height: 4),
            Text(
              '停止原因：${stopReason ?? '无'}',
              style: TextStyle(
                color: stopReason == null
                    ? null
                    : Theme.of(context).colorScheme.error,
              ),
            ),
            if (usage.warnings.isNotEmpty)
              Text('提示：${usage.warnings.join('；')}'),
          ],
        ),
      ),
    );
  }
}

class _EndpointCard extends StatelessWidget {
  const _EndpointCard({required this.state, required this.endpoint});

  final SourceState state;
  final SourceEndpoint endpoint;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Chip(
                  label: Text(
                    sourceTypeLabels[endpoint.endpointType] ??
                        endpoint.endpointType,
                  ),
                ),
                const Spacer(),
                Switch(
                  value: endpoint.enabled,
                  onChanged: state.mutating
                      ? null
                      : (v) => _run(
                          context,
                          () =>
                              state.setEndpointEnabled(endpoint.endpointId, v),
                        ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SelectableText(endpoint.endpointUrl),
            if (endpoint.lastCheckedAt != null) ...[
              const SizedBox(height: 8),
              Text(
                '最近检测：${formatSourceTime(endpoint.lastCheckedAt!)}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if (endpoint.lastSuccessAt != null)
              Text(
                '最近成功：${formatSourceTime(endpoint.lastSuccessAt!)}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            if (endpoint.lastError != null)
              Text(
                '最近错误：${endpoint.lastError}',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            Wrap(
              spacing: 8,
              children: [
                TextButton.icon(
                  onPressed:
                      !endpoint.enabled ||
                          context.watch<CollectionState?>()?.running == true ||
                          state.testing ||
                          state.mutating
                      ? null
                      : () => _collect(context),
                  icon: const Icon(Icons.download_outlined),
                  label: Text(
                    context.watch<CollectionState?>()?.running == true
                        ? '采集中…'
                        : '立即采集',
                  ),
                ),
                TextButton.icon(
                  onPressed: state.testing || state.mutating
                      ? null
                      : () => _test(context),
                  icon: const Icon(Icons.wifi_tethering),
                  label: Text(state.testing ? '检测中…' : '测试连通性'),
                ),
                TextButton(
                  onPressed: state.mutating ? null : () => _edit(context),
                  child: const Text('编辑'),
                ),
                TextButton(
                  onPressed: state.mutating ? null : () => _delete(context),
                  child: const Text('删除入口'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _collect(BuildContext context) async {
    try {
      final collection = context.read<CollectionState>();
      final result = await collection.collectEndpoint(endpoint);
      if (context.mounted) await context.read<SourceState>().load();
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '${result.status.value}：新增 ${result.inserted} 篇，复用 ${result.linked - result.inserted} 次'
              '${result.error == null ? '' : '；${result.error}'}'
              '${result.budgetStopReason == null ? '' : '；停止原因：${result.budgetStopReason}'}',
            ),
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('采集失败：$e')));
      }
    }
  }

  Future<void> _test(BuildContext context) async {
    try {
      final result = await state.testEndpoint(endpoint);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '连接成功：${sourceTypeLabels[result.detectedType]}，HTTP ${result.statusCode}',
            ),
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('检测失败：$e')));
      }
    }
  }

  Future<void> _edit(BuildContext context) async {
    final draft = await showDialog<EndpointDraft>(
      context: context,
      builder: (_) => EndpointEditorSheet(endpoint: endpoint),
    );
    if (draft == null || !context.mounted) return;
    await _run(
      context,
      () => state.updateEndpoint(
        endpoint.copyWith(
          endpointUrl: draft.url,
          endpointType: draft.type,
          parserType: draft.type == 'rss' || draft.type == 'atom'
              ? 'feed'
              : draft.type == 'sitemap'
              ? 'sitemap'
              : 'html',
          enabled: draft.enabled,
        ),
      ),
    );
  }

  Future<void> _delete(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除入口？'),
        content: const Text('仅删除此入口，不删除信息源或其他入口。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) {
      await _run(context, () => state.deleteEndpoint(endpoint.endpointId));
    }
  }

  Future<void> _run(
    BuildContext context,
    Future<void> Function() action,
  ) async {
    try {
      await action();
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('操作失败：$e')));
      }
    }
  }
}

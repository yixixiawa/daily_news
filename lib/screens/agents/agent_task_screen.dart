import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/agent/agent_models.dart';
import '../../providers/agent_task_state.dart';
import '../../services/repositories/agent_repository.dart';

/// 多 Agent 搜索任务中心（§7.2 A / §5.8）。
///
/// 页面只通过 [AgentTaskState] 发起、取消和查询任务，
/// 状态文案区分 pending / running / partial_success / failed / cancelled / interrupted。
class AgentTaskScreen extends StatefulWidget {
  const AgentTaskScreen({super.key, this.repository});

  final AgentRepository? repository;

  @override
  State<AgentTaskScreen> createState() => _AgentTaskScreenState();
}

class _AgentTaskScreenState extends State<AgentTaskScreen> {
  final _controller = TextEditingController();
  int _maxResults = 20;
  int _maxWorkers = 3;
  String? _selectedBatchId;
  List<AgentTaskRun> _runs = [];
  bool _loadingRuns = false;
  int _page = 0;
  static const _pageSize = 15;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      context.read<AgentTaskState>().loadHistory(limit: _pageSize, offset: 0);
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    final query = _controller.text.trim();
    if (query.isEmpty) {
      _snack('请输入搜索主题');
      return;
    }
    final state = context.read<AgentTaskState>();
    try {
      final result = await state.startSearch(
        query: query,
        scope: SearchScope(maxResults: _maxResults, maxWorkers: _maxWorkers),
      );
      if (!mounted) return;
      _snack(result.error == null
          ? '搜索完成：有效候选 ${result.validCandidates}，入库 ${result.collectedArticleIds.length} 篇'
          : '批次结束（${batchStatusLabel(result.status)}）：${result.error}');
      await _loadRuns(result.batchId);
    } catch (e) {
      if (!mounted) return;
      _snack('搜索失败：$e');
    }
  }

  Future<void> _loadRuns(String batchId) async {
    final repo = widget.repository;
    if (repo == null) return;
    setState(() {
      _selectedBatchId = batchId;
      _loadingRuns = true;
    });
    try {
      final runs = await repo.listRuns(batchId);
      if (!mounted) return;
      setState(() => _runs = runs);
    } finally {
      if (mounted) setState(() => _loadingRuns = false);
    }
  }

  void _snack(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AgentTaskState>();
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('搜索任务中心'),
        actions: [
          IconButton(
            icon: const Icon(Icons.restore),
            tooltip: '恢复中断批次',
            onPressed: state.running
                ? null
                : () async {
                    final count = await state.recoverInterrupted();
                    if (mounted) _snack('已恢复 $count 个中断批次');
                  },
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
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: _controller,
                    decoration: const InputDecoration(
                      labelText: '搜索主题',
                      hintText: '例如：人工智能 最新进展',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 16,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      _buildCounter('候选上限', _maxResults, 5, 30,
                          (v) => setState(() => _maxResults = v)),
                      _buildCounter('Worker 数', _maxWorkers, 1, 5,
                          (v) => setState(() => _maxWorkers = v)),
                    ],
                  ),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: state.running ? null : _start,
                    icon: state.running
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.search),
                    label: Text(state.running ? '搜索进行中…' : '发起搜索'),
                  ),
                  if (state.running)
                    TextButton.icon(
                      onPressed: () async {
                        final ok = await state.cancelCurrent();
                        if (mounted) _snack(ok ? '已发出取消信号' : '取消失败：批次未就绪');
                      },
                      icon: const Icon(Icons.cancel_outlined),
                      label: const Text('停止后续请求'),
                    ),
                  if (state.error != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      '最近错误：${state.error}',
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (state.lastResult != null) ...[
            const SizedBox(height: 12),
            _buildResultSummary(state.lastResult!),
          ],
          if (_selectedBatchId != null) ...[
            const SizedBox(height: 12),
            _buildRunsCard(),
          ],
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('历史任务', style: theme.textTheme.titleMedium),
              Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.chevron_left),
                    onPressed: _page == 0
                        ? null
                        : () {
                            setState(() => _page--);
                            state.loadHistory(
                                limit: _pageSize, offset: _page * _pageSize);
                          },
                  ),
                  Text('${_page + 1}'),
                  IconButton(
                    icon: const Icon(Icons.chevron_right),
                    onPressed: state.batches.length < _pageSize
                        ? null
                        : () {
                            setState(() => _page++);
                            state.loadHistory(
                                limit: _pageSize, offset: _page * _pageSize);
                          },
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (state.batches.isEmpty)
            const Card(child: Padding(
              padding: EdgeInsets.all(16),
              child: Text('暂无搜索批次'),
            )),
          for (final batch in state.batches)
            Card(
              child: ListTile(
                title: Text('${batch['query'] ?? ''}'),
                subtitle: Text(
                  '${batchStatusLabel(AgentBatchStatus.from(batch['status'] as String? ?? ''))}'
                  ' · 候选 ${batch['total_candidates'] ?? 0}'
                  ' · 成功 Worker ${batch['successful_workers'] ?? 0}'
                  ' · 失败 Worker ${batch['failed_workers'] ?? 0}'
                  ' · ${batch['created_at'] ?? ''}',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _loadRuns(batch['batch_id'] as String),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildCounter(
    String label,
    int value,
    int min,
    int max,
    void Function(int) onChanged,
  ) =>
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('$label：$value'),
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

  Widget _buildResultSummary(AgentBatchResult result) => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('最近批次结果',
                  style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 6),
              Text(
                '状态：${batchStatusLabel(result.status)} · 有效候选 ${result.validCandidates}'
                ' · 入库文章 ${result.collectedArticleIds.length}'
                ' · 成功 Worker ${result.successfulWorkers}'
                ' · 失败 Worker ${result.failedWorkers}',
              ),
              if (result.error != null) ...[
                const SizedBox(height: 4),
                Text('失败原因：${result.error}'),
              ],
            ],
          ),
        ),
      );

  Widget _buildRunsCard() => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('批次 Worker 明细',
                  style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              if (_loadingRuns)
                const LinearProgressIndicator()
              else if (_runs.isEmpty)
                const Text('暂无 Worker 记录')
              else
                for (final run in _runs)
                  ListTile(
                    dense: true,
                    title: Text('${run.workerKey} · ${run.providerId ?? '未配置'}'
                        ' · ${runStatusLabel(run.status)}'),
                    subtitle: Text(
                      '${run.query} · 结果 ${run.resultCount} · 尝试 ${run.attempt}'
                      '${run.errorMessage == null ? '' : ' · ${run.errorMessage}'}',
                    ),
                    trailing: run.startedAt != null && run.finishedAt != null
                        ? Text(
                            '${run.finishedAt!.difference(run.startedAt!).inMilliseconds}ms')
                        : null,
                  ),
            ],
          ),
        ),
      );
}

String batchStatusLabel(AgentBatchStatus status) => switch (status) {
      AgentBatchStatus.pending => '等待中',
      AgentBatchStatus.planning => '规划中',
      AgentBatchStatus.searching => '搜索中',
      AgentBatchStatus.collecting => '采集中',
      AgentBatchStatus.editorial => '编译中',
      AgentBatchStatus.completed => '已完成',
      AgentBatchStatus.partialSuccess => '部分成功',
      AgentBatchStatus.failed => '失败',
      AgentBatchStatus.cancelling => '停止中',
      AgentBatchStatus.cancelled => '已取消',
      AgentBatchStatus.interrupted => '已中断',
    };

String runStatusLabel(AgentRunStatus status) => switch (status) {
      AgentRunStatus.pending => '等待中',
      AgentRunStatus.queued => '排队中',
      AgentRunStatus.running => '执行中',
      AgentRunStatus.completed => '已完成',
      AgentRunStatus.partialSuccess => '部分成功',
      AgentRunStatus.failed => '失败',
      AgentRunStatus.cancelled => '已取消',
      AgentRunStatus.interrupted => '已中断',
    };

import 'package:flutter/material.dart';

import '../models/resource_budget.dart';
import '../services/database_service.dart';
import '../services/repositories/budget_repository.dart';

/// 资源预算配置页：单来源限制、全局采集限制、AI 编译限制与最终日报限制分别设置。
/// 明确区分「采集量 / Token 量 / 最终输出量」，互不混用。
class ResourceBudgetScreen extends StatefulWidget {
  const ResourceBudgetScreen({
    super.key,
    required this.subscriptionId,
    required this.subscriptionName,
    this.repository,
  });

  final String subscriptionId;
  final String subscriptionName;
  final BudgetRepository? repository;

  @override
  State<ResourceBudgetScreen> createState() => _ResourceBudgetScreenState();
}

class _ResourceBudgetScreenState extends State<ResourceBudgetScreen> {
  final _controllers = <String, TextEditingController>{};
  final _dailyCost = TextEditingController();
  bool _mergeDuplicates = true;
  BudgetRepository? _repo;
  ResourceBudget? _budget;
  Map<String, Object?>? _usage;
  BudgetOverflowPolicy _policy = BudgetOverflowPolicy.stop;
  String? _error;
  String? _message;
  bool _loading = true;

  static const _groups = <(String, List<(String, String)>)>[
    (
      'A · 单来源限制',
      [
        ('per_endpoint_max_articles', '每入口单次最大文章数'),
        ('per_endpoint_daily_max_articles', '每入口每日最大文章数'),
        ('per_source_daily_max_articles', '单来源每日最大文章数'),
        ('max_requests_per_source', '单来源最大请求次数'),
        ('source_request_interval_seconds', '单来源请求间隔（秒）'),
      ],
    ),
    (
      'B · 全局采集限制',
      [
        ('max_articles_per_job', '单次任务最大文章数'),
        ('max_articles_per_day', '每日最大文章数'),
        ('max_requests_per_job', '单次任务最大请求次数'),
        ('max_concurrency', '最大并发数'),
        ('max_article_bytes', '单篇正文最大字节数'),
        ('max_download_bytes_per_job', '单次任务最大下载字节数'),
      ],
    ),
    (
      'C · AI 编译限制',
      [
        ('max_input_tokens', '单次最大输入 Token'),
        ('max_output_tokens', '单次最大输出 Token'),
        ('max_daily_tokens', '每日最大 Token'),
        ('max_daily_ai_calls', '每日 AI 调用次数'),
      ],
    ),
    (
      'D · 最终日报限制',
      [
        ('max_output_items', '最多输出条数'),
        ('max_items_per_category', '每分类最多条数'),
        ('max_items_per_source', '每来源最多条数'),
        ('min_relevance', '最低相关度'),
      ],
    ),
  ];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    _dailyCost.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final repo =
          widget.repository ??
          BudgetRepository(await DatabaseService.instance.database);
      _repo = repo;
      final budget = await repo.getOrCreate(widget.subscriptionId);
      _budget = budget;
      _usage = await repo.getDailyUsage(budget.budgetId, DateTime.now());
      _policy = budget.overLimitPolicy;
      _mergeDuplicates = budget.mergeDuplicateEvents;
      _dailyCost.text = budget.dailyCostBudget?.toString() ?? '';
      for (final group in _groups) {
        for (final item in group.$2) {
          _controllers[item.$1] ??= TextEditingController();
          _controllers[item.$1]!.text = _valueOf(budget, item.$1);
        }
      }
      _error = null;
    } catch (e) {
      _error = '$e';
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _valueOf(ResourceBudget b, String key) => switch (key) {
    'per_endpoint_max_articles' => '${b.perEndpointMaxArticles}',
    'per_endpoint_daily_max_articles' => '${b.perEndpointDailyMaxArticles}',
    'per_source_daily_max_articles' => '${b.perSourceDailyMaxArticles}',
    'max_requests_per_source' => '${b.maxRequestsPerSource}',
    'source_request_interval_seconds' => '${b.sourceRequestIntervalSeconds}',
    'max_articles_per_job' => '${b.maxArticlesPerJob}',
    'max_articles_per_day' => '${b.maxArticlesPerDay}',
    'max_requests_per_job' => '${b.maxRequestsPerJob}',
    'max_concurrency' => '${b.maxConcurrency}',
    'max_article_bytes' => '${b.maxArticleBytes}',
    'max_download_bytes_per_job' => '${b.maxDownloadBytesPerJob}',
    'max_input_tokens' => '${b.maxInputTokens}',
    'max_output_tokens' => '${b.maxOutputTokens}',
    'max_daily_tokens' => '${b.maxDailyTokens}',
    'max_daily_ai_calls' => '${b.maxDailyAiCalls}',
    'max_output_items' => '${b.maxOutputItems}',
    'max_items_per_category' => '${b.maxItemsPerCategory}',
    'max_items_per_source' => '${b.maxItemsPerSource}',
    'min_relevance' => '${b.minRelevance}',
    _ => '',
  };

  int _int(String key, int fallback) =>
      int.tryParse(_controllers[key]?.text.trim() ?? '') ?? fallback;

  double _double(String key, double fallback) =>
      double.tryParse(_controllers[key]?.text.trim() ?? '') ?? fallback;

  int _intOf(Object? value) => value is int ? value : 0;

  /// 一行显示某个每日维度的计划量、实际量与剩余量。
  Widget _usageLine(
    BuildContext context, {
    required String label,
    required Object planned,
    required Object actual,
    bool numeric = true,
  }) {
    var remainingText = '—';
    if (numeric) {
      final plannedNum = planned as num;
      final actualNum = actual as num;
      final remaining = plannedNum - actualNum;
      remainingText = (remaining < 0 ? 0 : remaining).toString();
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Text(
        '$label：计划 $planned · 实际 $actual · 剩余 $remainingText',
        style: Theme.of(context).textTheme.bodyMedium,
      ),
    );
  }

  Future<void> _save() async {
    final base = _budget;
    if (base == null || _repo == null) return;
    final updated = base.copyWith(
      perEndpointMaxArticles: _int('per_endpoint_max_articles', 20),
      perEndpointDailyMaxArticles: _int('per_endpoint_daily_max_articles', 100),
      perSourceDailyMaxArticles: _int('per_source_daily_max_articles', 100),
      maxRequestsPerSource: _int('max_requests_per_source', 10),
      sourceRequestIntervalSeconds: _int('source_request_interval_seconds', 1),
      maxArticlesPerJob: _int('max_articles_per_job', 50),
      maxArticlesPerDay: _int('max_articles_per_day', 300),
      maxRequestsPerJob: _int('max_requests_per_job', 30),
      maxConcurrency: _int('max_concurrency', 2),
      maxArticleBytes: _int('max_article_bytes', 1024 * 1024),
      maxDownloadBytesPerJob: _int(
        'max_download_bytes_per_job',
        4 * 1024 * 1024,
      ),
      maxInputTokens: _int('max_input_tokens', 16000),
      maxOutputTokens: _int('max_output_tokens', 2000),
      maxDailyTokens: _int('max_daily_tokens', 80000),
      maxDailyAiCalls: _int('max_daily_ai_calls', 20),
      maxOutputItems: _int('max_output_items', 15),
      maxItemsPerCategory: _int('max_items_per_category', 5),
      maxItemsPerSource: _int('max_items_per_source', 5),
      minRelevance: _double('min_relevance', 0),
      dailyCostBudget: _dailyCost.text.trim().isEmpty
          ? _budget?.dailyCostBudget
          : double.tryParse(_dailyCost.text.trim()),
      mergeDuplicateEvents: _mergeDuplicates,
      overLimitPolicy: _policy,
    );
    try {
      await _repo!.save(updated);
      final usage = await _repo!.getDailyUsage(
        updated.budgetId,
        DateTime.now(),
      );
      if (mounted) {
        setState(() {
          _budget = updated;
          _usage = usage;
          _message =
              '预算已保存（仅影响后续任务）。今日已采集 ${usage['articles_collected']} 篇、'
              '请求 ${usage['requests_made']} 次、Token ${(usage['ai_input_tokens'] as int) + (usage['ai_output_tokens'] as int)}。';
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('${widget.subscriptionName} · 资源预算')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(child: Text('加载失败：$_error'))
          : ListView(
              padding: const EdgeInsets.all(12),
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          '采集 100 条、AI 输入 32000 Token、最终输出 15 条是三个独立限制；'
                          '任务启动时生成预算快照，后续修改不会篡改历史任务。',
                        ),
                        const SizedBox(height: 10),
                        DropdownButtonFormField<BudgetOverflowPolicy>(
                          initialValue: _policy,
                          decoration: const InputDecoration(labelText: '超限策略'),
                          items: const [
                            DropdownMenuItem(
                              value: BudgetOverflowPolicy.stop,
                              child: Text('stop · 达到限制立即停止'),
                            ),
                            DropdownMenuItem(
                              value: BudgetOverflowPolicy.truncate,
                              child: Text('truncate · 保留优先级最高内容'),
                            ),
                            DropdownMenuItem(
                              value: BudgetOverflowPolicy.warn,
                              child: Text('warn · 接近限制时提示（不绕过硬上限）'),
                            ),
                          ],
                          onChanged: (v) => setState(
                            () => _policy = v ?? BudgetOverflowPolicy.stop,
                          ),
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: _dailyCost,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: const InputDecoration(
                            labelText: '每日费用预算（可选，留空表示不限）',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('合并重复事件'),
                          value: _mergeDuplicates,
                          onChanged: (v) =>
                              setState(() => _mergeDuplicates = v),
                        ),
                      ],
                    ),
                  ),
                ),
                if (_usage != null && _budget != null) ...[
                  const SizedBox(height: 10),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '今日预算执行（计划量 / 实际量 / 剩余量）',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          const SizedBox(height: 8),
                          _usageLine(
                            context,
                            label: '每日文章（篇）',
                            planned: _budget!.maxArticlesPerDay,
                            actual: _intOf(_usage!['articles_collected']),
                          ),
                          _usageLine(
                            context,
                            label: '每日 Token',
                            planned: _budget!.maxDailyTokens,
                            actual:
                                _intOf(_usage!['ai_input_tokens']) +
                                _intOf(_usage!['ai_output_tokens']),
                          ),
                          _usageLine(
                            context,
                            label: '每日 AI 调用（次）',
                            planned: _budget!.maxDailyAiCalls,
                            actual: _intOf(_usage!['ai_calls']),
                          ),
                          if (_budget!.dailyCostBudget != null)
                            _usageLine(
                              context,
                              label: '每日费用',
                              planned: _budget!.dailyCostBudget!
                                  .toStringAsFixed(2),
                              actual: ((_usage!['cost'] as num?) ?? 0)
                                  .toDouble()
                                  .toStringAsFixed(2),
                              numeric: false,
                            ),
                          Text(
                            '今日请求次数：实际 ${_intOf(_usage!['requests_made'])} 次'
                            '（单次任务请求上限 ${_budget!.maxRequestsPerJob} 次）',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          Text(
                            '今日输入 Token：实际 ${_intOf(_usage!['ai_input_tokens'])}；'
                            '今日输出 Token：实际 ${_intOf(_usage!['ai_output_tokens'])}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                for (final group in _groups) ...[
                  const SizedBox(height: 10),
                  Text(
                    group.$1,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        children: [
                          for (final item in group.$2)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: TextField(
                                controller: _controllers[item.$1],
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                      decimal: true,
                                    ),
                                decoration: InputDecoration(
                                  labelText: item.$2,
                                  border: const OutlineInputBorder(),
                                  isDense: true,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
                if (_message != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      _message!,
                      style: const TextStyle(color: Colors.green),
                    ),
                  ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                const SizedBox(height: 8),
                FilledButton.icon(
                  onPressed: _save,
                  icon: const Icon(Icons.save_outlined),
                  label: const Text('保存预算'),
                ),
              ],
            ),
    );
  }
}

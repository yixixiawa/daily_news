import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../providers/data_management_state.dart';
import '../../services/maintenance/data_maintenance_service.dart';

/// 数据管理页（§7.2 F）：清理预览与确认、导出新闻/日报、备份与恢复。
class DataManagementScreen extends StatefulWidget {
  const DataManagementScreen({super.key});

  @override
  State<DataManagementScreen> createState() => _DataManagementScreenState();
}

class _DataManagementScreenState extends State<DataManagementScreen> {
  bool _confirmed = false;
  bool _includeReports = false;
  bool _includeArticles = false;
  String? _backupPayload;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.read<DataManagementState>().refreshPreview();
    });
  }

  Future<void> _confirmCleanup(DataManagementState state) async {
    if (!_confirmed) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('请先勾选确认，再执行清理')));
      return;
    }
    await state.confirmCleanup(
      clearOldReports: _includeReports,
      clearOldArticles: _includeArticles,
    );
    if (!mounted) return;
    setState(() => _confirmed = false);
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<DataManagementState>();
    final p = state.preview;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('数据管理')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('过期数据清理预览', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 8),
                  Text('保留天数：${state.retentionDays} 天'),
                  Slider(
                    value: state.retentionDays.toDouble(),
                    min: 7,
                    max: 365,
                    divisions: 51,
                    label: '${state.retentionDays} 天',
                    onChanged: (v) => state.retentionDays = v.round(),
                    onChangeEnd: (_) => state.refreshPreview(),
                  ),
                  Text('过期搜索候选：${p.expiredCandidates}'),
                  Text('已结束任务记录：${p.finishedTasks}'),
                  Text('旧阶段指标：${p.oldMetrics}'),
                  Text('旧日报：${p.oldReports}'),
                  Text('过期文章正文：${p.oldArticles}'),
                  Text('合计可清理：${p.total}',
                      style: theme.textTheme.titleSmall),
                  Text('dry-run 分类：可再生 ${p.byCategory['renewable'] ?? 0} / '
                      '审计 ${p.byCategory['audit'] ?? 0} / '
                      '用户资产 ${p.byCategory['userAsset'] ?? 0} / '
                      '文章正文 ${p.byCategory['renewableValuable'] ?? 0}'),
                  Text('受保护不清理：日报 ${p.protectedReports} / '
                      '文章 ${p.protectedArticles}；在途任务 ${p.activeTasks}'),
                  CheckboxListTile(
                    dense: true,
                    title: const Text('同时清理旧日报'),
                    value: _includeReports,
                    onChanged: (v) => setState(() => _includeReports = v ?? false),
                  ),
                  CheckboxListTile(
                    dense: true,
                    title: const Text('同时清理过期文章正文（保留来源与订阅）'),
                    value: _includeArticles,
                    onChanged: (v) => setState(() => _includeArticles = v ?? false),
                  ),
                  CheckboxListTile(
                    dense: true,
                    title: const Text('我已知晓并确认执行清理'),
                    value: _confirmed,
                    onChanged: (v) => setState(() => _confirmed = v ?? false),
                  ),
                  FilledButton.tonal(
                    onPressed: _confirmed ? () => _confirmCleanup(state) : null,
                    child: const Text('执行清理'),
                  ),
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
                  Text('导出', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      OutlinedButton(
                        onPressed: () async {
                          final json = await state.exportNews();
                          if (mounted) setState(() => _backupPayload = json);
                        },
                        child: const Text('导出新闻 JSON'),
                      ),
                      OutlinedButton(
                        onPressed: () async {
                          final json = await state.exportBackup();
                          if (mounted) setState(() => _backupPayload = json);
                        },
                        child: const Text('生成全库备份'),
                      ),
                    ],
                  ),
                  if (_backupPayload != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text('已生成 ${_backupPayload!.length} 字符，'
                          '可复制到外部文件或通过备份恢复导入。'),
                    ),
                  TextField(
                    minLines: 3,
                    maxLines: 6,
                    decoration: const InputDecoration(
                      labelText: '备份内容（用于恢复粘贴）',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (v) => _backupPayload = v,
                  ),
                  const SizedBox(height: 8),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    children: [
                      TextButton.icon(
                        onPressed: (_backupPayload ?? '').isEmpty
                            ? null
                            : () async {
                                final messenger = ScaffoldMessenger.of(context);
                                await state.restoreFromJson(
                                  _backupPayload!,
                                  mode: RestoreMode.merge,
                                );
                                if (mounted && state.error == null) {
                                  messenger.showSnackBar(const SnackBar(
                                      content: Text('合并导入完成')));
                                }
                              },
                        icon: const Icon(Icons.merge_type),
                        label: const Text('合并导入（保留旧数据）'),
                      ),
                      TextButton.icon(
                        onPressed: (_backupPayload ?? '').isEmpty
                            ? null
                            : () async {
                                final messenger = ScaffoldMessenger.of(context);
                                await state.restoreFromJson(
                                  _backupPayload!,
                                  mode: RestoreMode.full,
                                );
                                if (mounted && state.error == null) {
                                  messenger.showSnackBar(const SnackBar(
                                      content: Text('完整恢复完成')));
                                }
                              },
                        icon: const Icon(Icons.restore_from_trash),
                        label: const Text('完整恢复（覆盖并预备份）'),
                      ),
                    ],
                  ),
                  if (state.lastRestoreReport != null)
                    Text('上次恢复：${state.lastRestoreReport!.summary}'),
                ],
              ),
            ),
          ),
          if (state.status != null) Text('状态：${state.status}'),
          if (state.error != null)
            Text('错误：${state.error}',
                style: TextStyle(color: theme.colorScheme.error)),
        ],
      ),
    );
  }
}

import 'package:flutter/material.dart';

import '../models/scheduled_task_run.dart';
import '../models/source_registry.dart';
import '../models/subscription_schedule.dart';
import '../services/database_service.dart';
import '../services/repositories/schedule_repository.dart';

/// 订阅调度配置：整个订阅或单个来源可独立配置频率、时间、星期与网络条件。
/// 暂停单个调度不会影响同一订阅的其他来源，也不会影响其他订阅。
class SubscriptionScheduleScreen extends StatefulWidget {
  const SubscriptionScheduleScreen({
    super.key,
    required this.subscriptionId,
    required this.subscriptionName,
    required this.sources,
    this.repository,
  });

  final String subscriptionId;
  final String subscriptionName;
  final List<SourceWithEndpoints> sources;
  final ScheduleRepository? repository;

  @override
  State<SubscriptionScheduleScreen> createState() =>
      _SubscriptionScheduleScreenState();
}

class _SubscriptionScheduleScreenState
    extends State<SubscriptionScheduleScreen> {
  ScheduleRepository? _repo;
  List<SubscriptionSchedule> _schedules = [];
  List<ScheduledTaskRun> _runs = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final repo =
          widget.repository ??
          ScheduleRepository(await DatabaseService.instance.database);
      _repo = repo;
      final schedules = await repo.getAll(
        subscriptionId: widget.subscriptionId,
      );
      final runs = await repo.getRunsForSubscription(
        widget.subscriptionId,
        limit: 20,
      );
      if (!mounted) return;
      setState(() {
        _schedules = schedules;
        _runs = runs;
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  SubscriptionSchedule? _scheduleFor(String? sourceId) =>
      _schedules.where((s) => s.sourceId == sourceId).firstOrNull;

  Future<void> _editScope(String? sourceId, String scopeName) async {
    final existing = _scheduleFor(sourceId);
    final draft = await showDialog<SubscriptionSchedule>(
      context: context,
      builder: (_) => _ScheduleEditorDialog(
        subscriptionId: widget.subscriptionId,
        sourceId: sourceId,
        existing: existing,
      ),
    );
    if (draft == null || !mounted) return;
    try {
      await _repo!.upsert(draft);
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$scopeName 调度已保存')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('保存失败：$e')));
      }
    }
  }

  Future<void> _toggleScope(
    String? sourceId,
    String scopeName,
    bool enabled,
  ) async {
    final existing = _scheduleFor(sourceId);
    try {
      if (existing == null) {
        final created = SubscriptionSchedule(
          subscriptionId: widget.subscriptionId,
          sourceId: sourceId,
          frequency: ScheduleFrequency.daily,
          minuteOfDay: 8 * 60,
          enabled: enabled,
        );
        await _repo!.upsert(created);
      } else if (enabled && existing.frequency == ScheduleFrequency.manual) {
        // 手动配置的调度打开开关时，转为每日默认时间，避免开关无效果。
        await _repo!.upsert(
          existing.copyWith(frequency: ScheduleFrequency.daily, enabled: true),
        );
      } else {
        await _repo!.setEnabled(existing.scheduleId, enabled);
      }
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('操作失败：$e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('定时调度 · ${widget.subscriptionName}')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(child: Text('加载失败：$_error'))
          : ListView(
              padding: const EdgeInsets.all(12),
              children: [
                const Text(
                  '每个来源可独立配置调度；同一时间槽只会自动执行一次，'
                  '手动执行会覆盖当前时间槽。仅 WiFi 调度在移动网络下自动跳过。',
                ),
                const SizedBox(height: 12),
                Text('调度范围', style: Theme.of(context).textTheme.titleMedium),
                _scopeCard(null, '全部来源'),
                for (final source in widget.sources)
                  _scopeCard(source.source.sourceId, source.source.name),
                const SizedBox(height: 16),
                Text('最近执行', style: Theme.of(context).textTheme.titleMedium),
                if (_runs.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: Text('暂无执行记录'),
                  )
                else
                  for (final run in _runs)
                    Card(
                      child: ListTile(
                        dense: true,
                        title: Text(
                          '${run.trigger.label} · ${run.status.label}',
                        ),
                        subtitle: Text(
                          '${_formatTime(run.startedAt.toLocal())}'
                          ' · ${_sourceLabel(run.sourceId)}'
                          ' · 新增 ${run.articlesInserted} 篇'
                          '${run.attempts > 1 ? ' · 第 ${run.attempts} 次' : ''}'
                          '${run.error == null ? '' : '\n${run.error}'}',
                        ),
                      ),
                    ),
              ],
            ),
    );
  }

  Widget _scopeCard(String? sourceId, String name) {
    final schedule = _scheduleFor(sourceId);
    final enabled =
        schedule != null &&
        schedule.enabled &&
        schedule.frequency != ScheduleFrequency.manual;
    return Card(
      child: ListTile(
        title: Text(name),
        subtitle: Text(
          schedule == null
              ? '未配置调度（手动执行）'
              : '${schedule.summary}${schedule.enabled ? '' : ' · 已暂停'}',
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Switch(
              value: enabled,
              onChanged: (v) => _toggleScope(sourceId, name, v),
            ),
            IconButton(
              tooltip: '编辑调度',
              icon: const Icon(Icons.edit_outlined),
              onPressed: () => _editScope(sourceId, name),
            ),
          ],
        ),
      ),
    );
  }

  String _sourceLabel(String? sourceId) {
    if (sourceId == null) return '全部来源';
    for (final item in widget.sources) {
      if (item.source.sourceId == sourceId) return item.source.name;
    }
    return sourceId;
  }

  static String _formatTime(DateTime t) =>
      '${t.month.toString().padLeft(2, '0')}-'
      '${t.day.toString().padLeft(2, '0')} '
      '${t.hour.toString().padLeft(2, '0')}:'
      '${t.minute.toString().padLeft(2, '0')}';
}

class _ScheduleEditorDialog extends StatefulWidget {
  const _ScheduleEditorDialog({
    required this.subscriptionId,
    required this.sourceId,
    this.existing,
  });

  final String subscriptionId;
  final String? sourceId;
  final SubscriptionSchedule? existing;

  @override
  State<_ScheduleEditorDialog> createState() => _ScheduleEditorDialogState();
}

class _ScheduleEditorDialogState extends State<_ScheduleEditorDialog> {
  late ScheduleFrequency _frequency;
  late NetworkRequirement _network;
  late bool _enabled;
  late int? _weekday;
  late final TextEditingController _time;
  String? _error;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _frequency = e?.frequency ?? ScheduleFrequency.daily;
    _network = e?.networkRequirement ?? NetworkRequirement.any;
    _enabled = e?.enabled ?? true;
    _weekday = e?.weekday ?? 1;
    _time = TextEditingController(text: e?.timeLabel ?? '08:00');
  }

  @override
  void dispose() {
    _time.dispose();
    super.dispose();
  }

  void _submit() {
    final match = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(_time.text.trim());
    if (match == null) {
      setState(() => _error = '时间格式应为 HH:mm，例如 08:30');
      return;
    }
    final hour = int.parse(match.group(1)!);
    final minute = int.parse(match.group(2)!);
    if (hour > 23 || minute > 59) {
      setState(() => _error = '时间超出范围（00:00 - 23:59）');
      return;
    }
    final schedule = SubscriptionSchedule(
      scheduleId: widget.existing?.scheduleId,
      subscriptionId: widget.subscriptionId,
      sourceId: widget.sourceId,
      frequency: _frequency,
      minuteOfDay: hour * 60 + minute,
      weekday: _frequency == ScheduleFrequency.weekly ? _weekday : null,
      networkRequirement: _network,
      enabled: _enabled,
      createdAt: widget.existing?.createdAt,
    );
    try {
      schedule.validate();
    } on FormatException catch (e) {
      setState(() => _error = e.message);
      return;
    }
    Navigator.pop(context, schedule);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('${widget.sourceId == null ? '全部来源' : '单个来源'} · 调度配置'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<ScheduleFrequency>(
                initialValue: _frequency,
                decoration: const InputDecoration(labelText: '执行频率'),
                items: [
                  for (final f in ScheduleFrequency.values)
                    DropdownMenuItem(value: f, child: Text(f.label)),
                ],
                onChanged: (v) => setState(() {
                  _frequency = v ?? ScheduleFrequency.manual;
                  if (_frequency == ScheduleFrequency.weekly &&
                      _weekday == null) {
                    _weekday = 1;
                  }
                }),
              ),
              if (_frequency == ScheduleFrequency.weekly)
                DropdownButtonFormField<int>(
                  initialValue: _weekday ?? 1,
                  decoration: const InputDecoration(labelText: '星期'),
                  items: [
                    for (var i = 1; i <= 7; i++)
                      DropdownMenuItem(value: i, child: Text('周$i')),
                  ],
                  onChanged: (v) => setState(() => _weekday = v ?? 1),
                ),
              if (_frequency != ScheduleFrequency.manual)
                TextField(
                  controller: _time,
                  decoration: const InputDecoration(
                    labelText: '执行时间（HH:mm）',
                    hintText: '08:30',
                  ),
                ),
              DropdownButtonFormField<NetworkRequirement>(
                initialValue: _network,
                decoration: const InputDecoration(labelText: '网络条件'),
                items: [
                  for (final n in NetworkRequirement.values)
                    DropdownMenuItem(value: n, child: Text(n.label)),
                ],
                onChanged: (v) =>
                    setState(() => _network = v ?? NetworkRequirement.any),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('启用此调度'),
                value: _enabled,
                onChanged: (v) => setState(() => _enabled = v),
              ),
              if (_error != null)
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('保存')),
      ],
    );
  }
}

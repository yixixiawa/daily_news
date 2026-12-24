import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/responsive.dart';
import '../models/subscription_schedule.dart';
import '../providers/source_state.dart';
import '../providers/subscription_state.dart';
import '../services/database_service.dart';
import '../services/repositories/budget_repository.dart';
import '../services/repositories/policy_repository.dart';
import '../services/repositories/schedule_repository.dart';
import '../services/repositories/subscription_repository.dart';
import '../services/scheduling/scheduled_collection_runner.dart';
import '../services/scheduling/subscription_scheduler.dart';
import '../widgets/subscription_editor.dart';
import 'collection_policy_screen.dart';
import 'resource_budget_screen.dart';
import 'subscription_schedule_screen.dart';

class SubscriptionManagementScreen extends StatefulWidget {
  const SubscriptionManagementScreen({
    super.key,
    this.policyRepository,
    this.budgetRepository,
    this.scheduleRepository,
    this.scheduler,
  });

  /// 测试或宿主可注入已打开的数据库 Repository / 调度器；正常运行时由页面按需打开。
  final PolicyRepository? policyRepository;
  final BudgetRepository? budgetRepository;
  final ScheduleRepository? scheduleRepository;
  final SubscriptionScheduler? scheduler;

  @override
  State<SubscriptionManagementScreen> createState() =>
      _SubscriptionManagementScreenState();
}

class _SubscriptionManagementScreenState
    extends State<SubscriptionManagementScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<SubscriptionState>().load();
      context.read<SourceState>().load();
    });
  }

  Future<void> _edit({SubscriptionWithSources? subscription}) async {
    final sourceState = context.read<SourceState>();
    if (sourceState.loading || sourceState.sources.isEmpty) {
      await sourceState.load();
    }
    if (!mounted) return;
    final draft = await showDialog<SubscriptionDraft>(
      context: context,
      builder: (_) => SubscriptionEditorSheet(
        subscription: subscription,
        sources: sourceState.sources,
      ),
    );
    if (draft == null || !mounted) return;
    final state = context.read<SubscriptionState>();
    try {
      if (subscription == null) {
        await state.create(
          name: draft.name,
          description: draft.description,
          sourceIds: draft.sourceIds,
        );
      } else {
        await state.update(
          subscription.profile.copyWith(
            name: draft.name,
            description: draft.description,
            enabled: draft.enabled,
          ),
          sourceIds: draft.sourceIds,
        );
      }
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('订阅方案已保存')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('保存失败：$e')));
      }
    }
  }

  Future<void> _openSchedule(SubscriptionWithSources subscription) async {
    final repo =
        widget.scheduleRepository ??
        ScheduleRepository(await DatabaseService.instance.database);
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => SubscriptionScheduleScreen(
          subscriptionId: subscription.profile.subscriptionId,
          subscriptionName: subscription.profile.name,
          sources: subscription.sources,
          repository: repo,
        ),
      ),
    );
    if (mounted) await context.read<SubscriptionState>().load();
  }

  Future<void> _runNow(SubscriptionWithSources subscription) async {
    final state = context.read<SubscriptionState>();
    if (state.mutating) return;
    final scheduler =
        widget.scheduler ??
        createSubscriptionScheduler(await DatabaseService.instance.database);
    if (!mounted) return;
    try {
      final run = await scheduler.runNow(subscription.profile.subscriptionId);
      if (mounted) {
        await context.read<SourceState>().load();
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '${subscription.profile.name} 手动执行：${run.status.label}，'
              '新增 ${run.articlesInserted} 篇'
              '${run.error == null ? '' : '；${run.error}'}',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('执行失败：$e')));
      }
    }
  }

  Future<void> _delete(SubscriptionWithSources subscription) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除订阅方案？'),
        content: Text(
          '将删除“${subscription.profile.name}”及其来源关联。'
          '它使用的 ${subscription.sources.length} 个信息源会保留，不影响其他订阅。',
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
    if (confirmed != true || !mounted) return;
    try {
      await context.read<SubscriptionState>().delete(
        subscription.profile.subscriptionId,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('删除失败：$e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<SubscriptionState>();
    return Scaffold(
      appBar: AppBar(title: const Text('订阅方案')),
      body: Center(child: Responsive.maxWidth(context, child: _body(state))),
      floatingActionButton: state.mutating
          ? null
          : FloatingActionButton.extended(
              onPressed: () => _edit(),
              icon: const Icon(Icons.add),
              label: const Text('新建订阅'),
            ),
    );
  }

  Widget _body(SubscriptionState state) {
    if (state.loading && state.subscriptions.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (state.error != null && state.subscriptions.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('订阅加载失败'),
            Text('${state.error}'),
            FilledButton(onPressed: state.load, child: const Text('重试')),
          ],
        ),
      );
    }
    if (state.subscriptions.isEmpty) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.view_week_outlined, size: 56),
            SizedBox(height: 16),
            Text('还没有订阅方案'),
            Text('订阅用于组合多个信息源；同一个来源可以被多套订阅复用'),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: state.load,
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
        itemCount: state.subscriptions.length,
        itemBuilder: (context, index) {
          final subscription = state.subscriptions[index];
          final profile = subscription.profile;
          return Card(
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              title: Text(profile.name),
              subtitle: Text(
                '${subscription.sources.length} 个信息源 · '
                '${ScheduleFrequency.from(profile.schedule).label}\n'
                '${subscription.sources.map((s) => s.source.name).join('、')}',
              ),
              isThreeLine: true,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Switch(
                    value: profile.enabled,
                    onChanged: state.mutating
                        ? null
                        : (v) async {
                            try {
                              await state.setEnabled(profile.subscriptionId, v);
                            } catch (e) {
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text('操作失败：$e')),
                                );
                              }
                            }
                          },
                  ),
                  PopupMenuButton<String>(
                    tooltip: '订阅操作',
                    onSelected: (value) {
                      if (value == 'edit') {
                        _edit(subscription: subscription);
                      } else if (value == 'run') {
                        _runNow(subscription);
                      } else if (value == 'schedule') {
                        _openSchedule(subscription);
                      } else if (value == 'policy') {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => CollectionPolicyScreen(
                              subscriptionId: profile.subscriptionId,
                              subscriptionName: profile.name,
                              sources: subscription.sources,
                              repository: widget.policyRepository,
                            ),
                          ),
                        );
                      } else if (value == 'budget') {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => ResourceBudgetScreen(
                              subscriptionId: profile.subscriptionId,
                              subscriptionName: profile.name,
                              repository: widget.budgetRepository,
                            ),
                          ),
                        );
                      } else {
                        _delete(subscription);
                      }
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'edit', child: Text('编辑')),
                      PopupMenuItem(value: 'run', child: Text('立即执行')),
                      PopupMenuItem(value: 'schedule', child: Text('定时调度')),
                      PopupMenuItem(value: 'policy', child: Text('采集规则')),
                      PopupMenuItem(value: 'budget', child: Text('资源预算')),
                      PopupMenuItem(value: 'delete', child: Text('删除')),
                    ],
                  ),
                ],
              ),
              onTap: () => _edit(subscription: subscription),
            ),
          );
        },
      ),
    );
  }
}

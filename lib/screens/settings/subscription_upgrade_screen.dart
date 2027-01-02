import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/subscription/subscription_filters.dart';
import '../../providers/subscription_state.dart';
import '../../providers/subscription_upgrade_state.dart';

/// 分类订阅与关注规则页（§7.2 C/D）。
class SubscriptionUpgradeScreen extends StatefulWidget {
  const SubscriptionUpgradeScreen({
    super.key,
    this.autoLoadSubscriptions = true,
  });

  /// 是否在首帧自动加载订阅列表（测试可关闭以避免额外数据库并发）。
  final bool autoLoadSubscriptions;

  @override
  State<SubscriptionUpgradeScreen> createState() =>
      _SubscriptionUpgradeScreenState();
}

class _SubscriptionUpgradeScreenState extends State<SubscriptionUpgradeScreen> {
  final _entityController = TextEditingController();

  @override
  void initState() {
    super.initState();
    if (!widget.autoLoadSubscriptions) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      context.read<SubscriptionState>().load().then((_) {
        if (!mounted) return;
        final subs = context.read<SubscriptionState>().subscriptions;
        if (subs.isNotEmpty) {
          context
              .read<SubscriptionUpgradeState>()
              .load(subs.first.profile.subscriptionId);
        }
      });
    });
  }

  @override
  void dispose() {
    _entityController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final subs = context.watch<SubscriptionState>();
    final upgrade = context.watch<SubscriptionUpgradeState>();
    final filters = upgrade.filters;
    final selectedCategories = filters.categoryIds.toSet();

    return Scaffold(
      appBar: AppBar(title: const Text('分类订阅与关注规则')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          DropdownButtonFormField<String>(
            initialValue: upgrade.subscriptionId,
            decoration: const InputDecoration(labelText: '选择订阅方案'),
            items: [
              for (final sub in subs.subscriptions)
                DropdownMenuItem(
                  value: sub.profile.subscriptionId,
                  child: Text(sub.profile.name),
                ),
            ],
            onChanged: (id) {
              if (id != null) upgrade.load(id);
            },
          ),
          if (upgrade.subscriptionId == null)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('请先创建一个订阅方案'),
            ),
          if (upgrade.subscriptionId != null) ...[
            const SizedBox(height: 12),
            Text('关注分类', style: Theme.of(context).textTheme.titleMedium),
            for (final cat in upgrade.categories)
              CheckboxListTile(
                dense: true,
                title: Text('${cat['name']}'),
                value: selectedCategories.contains(cat['category_id']),
                onChanged: (checked) {
                  final next = selectedCategories.toSet();
                  if (checked == true) {
                    next.add(cat['category_id'] as String);
                  } else {
                    next.remove(cat['category_id']);
                  }
                  upgrade.setCategories(next.toList());
                },
              ),
            const Divider(),
            Text('关注实体 / 关键词 / 项目',
                style: Theme.of(context).textTheme.titleMedium),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _entityController,
                    decoration: const InputDecoration(labelText: '输入关注词'),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.add),
                  onPressed: () {
                    final text = _entityController.text.trim();
                    if (text.isEmpty) return;
                    upgrade.addEntity(text);
                    _entityController.clear();
                  },
                ),
              ],
            ),
            for (final entity in filters.entities)
              ListTile(
                dense: true,
                title: Text('${entity.$1}（${entity.$2}）'),
                trailing: IconButton(
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () => upgrade.removeEntity(entity.$1, type: entity.$2),
                ),
              ),
            const Divider(),
            Text('质量阈值与推送上限',
                style: Theme.of(context).textTheme.titleMedium),
            Slider(
              value: filters.minQualityScore,
              min: 0,
              max: 1,
              divisions: 20,
              label: filters.minQualityScore.toStringAsFixed(2),
              onChanged: (v) => upgrade.updateFilters(
                  filters.copyWith(minQualityScore: v)),
            ),
            Text('最低质量分：${filters.minQualityScore.toStringAsFixed(2)}'),
            _stepper('时间范围（小时，0 表示不限）', filters.sinceHours, 0,
                SubscriptionFilters.hardMaxSinceHours,
                (v) => upgrade.updateFilters(filters.copyWith(sinceHours: v))),
            _stepper('每日推送上限', filters.maxPushPerDay, 1,
                SubscriptionFilters.hardMaxPushPerDay,
                (v) => upgrade.updateFilters(filters.copyWith(maxPushPerDay: v))),
          ],
          if (upgrade.error != null)
            Text('错误：${upgrade.error}',
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ],
      ),
    );
  }

  Widget _stepper(
    String label,
    int value,
    int min,
    int max,
    void Function(int) onChanged,
  ) =>
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(child: Text('$label：$value')),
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

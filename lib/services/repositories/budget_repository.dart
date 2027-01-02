import 'package:sqflite/sqflite.dart';

import '../../core/log.dart';
import '../../models/resource_budget.dart';

/// 资源预算 Repository。预算与订阅一一对应，修改只影响后续任务，
/// 历史任务的预算以 BudgetSnapshot 为准；每日消耗独立落库。
class BudgetRepository {
  BudgetRepository(this._db);

  final Database _db;

  /// 供事务级预算预留服务使用（不向 UI 暴露原始数据库句柄）。
  Database get database => _db;

  Future<List<ResourceBudget>> getAll() async {
    final rows = await _db.query('resource_budgets', orderBy: 'created_at ASC');
    return rows.map(ResourceBudget.fromMap).toList();
  }

  Future<ResourceBudget?> getForSubscription(String subscriptionId) async {
    final rows = await _db.query(
      'resource_budgets',
      where: 'subscription_id = ?',
      whereArgs: [subscriptionId],
      limit: 1,
    );
    return rows.isEmpty ? null : ResourceBudget.fromMap(rows.first);
  }

  Future<ResourceBudget> getOrCreate(
    String subscriptionId, {
    String name = '默认预算',
  }) async {
    final existing = await getForSubscription(subscriptionId);
    if (existing != null) return existing;
    final sub = await _db.query(
      'subscription_profiles',
      columns: ['name'],
      where: 'subscription_id = ?',
      whereArgs: [subscriptionId],
      limit: 1,
    );
    if (sub.isEmpty) throw StateError('订阅方案不存在');
    final budget = ResourceBudget(
      name: '$name · ${sub.first['name']}',
      subscriptionId: subscriptionId,
    );
    await save(budget);
    return budget;
  }

  Future<void> save(ResourceBudget budget) async {
    budget.validate();
    await AppLog.trace(Layers.db, 'BudgetRepository.save', () async {
      if (budget.subscriptionId != null) {
        final sub = await _db.query(
          'subscription_profiles',
          columns: ['subscription_id'],
          where: 'subscription_id = ?',
          whereArgs: [budget.subscriptionId],
          limit: 1,
        );
        if (sub.isEmpty) throw StateError('订阅方案不存在');
      }
      // 不能用 INSERT OR REPLACE：它会先删旧行再插入，触发外键级联删除
      // budget_daily_usage，导致修改预算后历史消耗记录丢失。
      final existing = await _db.query(
        'resource_budgets',
        columns: ['budget_id'],
        where: 'budget_id = ?',
        whereArgs: [budget.budgetId],
        limit: 1,
      );
      if (existing.isEmpty) {
        await _db.insert('resource_budgets', budget.toMap());
      } else {
        await _db.update(
          'resource_budgets',
          budget.toMap(),
          where: 'budget_id = ?',
          whereArgs: [budget.budgetId],
        );
      }
      if (budget.subscriptionId != null) {
        await _db.rawUpdate(
          'UPDATE subscription_profiles '
          'SET resource_budget_id = ?, '
          'config_version = config_version + 1, updated_at = ? '
          'WHERE subscription_id = ?',
          [
            budget.budgetId,
            DateTime.now().toUtc().toIso8601String(),
            budget.subscriptionId,
          ],
        );
      }
    }, detail: budget.budgetId);
  }

  Future<int> delete(String budgetId) async {
    return _db.transaction((txn) async {
      await txn.rawUpdate(
        'UPDATE subscription_profiles '
        'SET resource_budget_id = NULL, '
        'config_version = config_version + 1, updated_at = ? '
        'WHERE resource_budget_id = ?',
        [DateTime.now().toUtc().toIso8601String(), budgetId],
      );
      return txn.delete(
        'resource_budgets',
        where: 'budget_id = ?',
        whereArgs: [budgetId],
      );
    });
  }

  /// 读取某预算在某日的累计消耗（不存在时返回零值 map）
  Future<Map<String, Object?>> getDailyUsage(
    String budgetId,
    DateTime date, {
    String sourceId = '',
    String endpointId = '',
  }) async {
    final key = _dayKey(date);
    final rows = await _db.query(
      'budget_daily_usage',
      where: 'budget_id = ? AND usage_date = ? AND source_id = ? AND endpoint_id = ?',
      whereArgs: [budgetId, key, sourceId, endpointId],
      limit: 1,
    );
    if (rows.isEmpty) {
      return {
        'budget_id': budgetId,
        'usage_date': key,
        'source_id': sourceId,
        'endpoint_id': endpointId,
        'articles_collected': 0,
        'requests_made': 0,
        'ai_input_tokens': 0,
        'ai_output_tokens': 0,
        'ai_calls': 0,
        'cost': 0.0,
      };
    }
    return rows.first;
  }

  /// 在事务中原子累加当日消耗，保证任务中途失败时已消耗预算不丢失，
  /// 并发任务也不会突破共享预算。
  Future<void> addDailyUsage(
    String budgetId,
    DateTime date, {
    int articles = 0,
    int requests = 0,
    int inputTokens = 0,
    int outputTokens = 0,
    int aiCalls = 0,
    double cost = 0,
    String sourceId = '',
    String endpointId = '',
  }) async {
    await _db.transaction((txn) async {
      final key = _dayKey(date);
      final rows = await txn.query(
        'budget_daily_usage',
        where: 'budget_id = ? AND usage_date = ? AND source_id = ? AND endpoint_id = ?',
        whereArgs: [budgetId, key, sourceId, endpointId],
        limit: 1,
      );
      if (rows.isEmpty) {
        await txn.insert('budget_daily_usage', {
          'budget_id': budgetId,
          'usage_date': key,
          'source_id': sourceId,
          'endpoint_id': endpointId,
          'articles_collected': articles,
          'requests_made': requests,
          'ai_input_tokens': inputTokens,
          'ai_output_tokens': outputTokens,
          'ai_calls': aiCalls,
          'cost': cost,
        });
      } else {
        final row = rows.first;
        await txn.update(
          'budget_daily_usage',
          {
            'articles_collected':
                (row['articles_collected'] as int? ?? 0) + articles,
            'requests_made': (row['requests_made'] as int? ?? 0) + requests,
            'ai_input_tokens':
                (row['ai_input_tokens'] as int? ?? 0) + inputTokens,
            'ai_output_tokens':
                (row['ai_output_tokens'] as int? ?? 0) + outputTokens,
            'ai_calls': (row['ai_calls'] as int? ?? 0) + aiCalls,
            'cost': (row['cost'] as num? ?? 0).toDouble() + cost,
          },
          where: 'budget_id = ? AND usage_date = ? AND source_id = ? AND endpoint_id = ?',
          whereArgs: [budgetId, key, sourceId, endpointId],
        );
      }
    });
  }

  static String _dayKey(DateTime date) {
    final d = date.toUtc();
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }
}

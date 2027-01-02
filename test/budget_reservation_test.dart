import 'package:daily_news/models/resource_budget.dart';
import 'package:daily_news/services/policies/budget_reservation_service.dart';
import 'package:daily_news/services/repositories/budget_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/migration_test_db.dart';

void main() {
  setUpAll(initTestFfi);

  test('预留→提交/释放区分 reserved、consumed、released 且不超硬上限', () async {
    final db = await openMigratedTestDb();
    addTearDown(db.close);
    final repo = BudgetRepository(db);
    final budget = ResourceBudget(name: '批次预算', maxDailyTokens: 5);
    await repo.save(budget);
    final service = BudgetReservationService(db);
    final now = DateTime.utc(2026, 12, 25, 10);

    final r1 = await service.reserve(
      budgetId: budget.budgetId,
      now: now,
      scope: 'ai_calls',
      amount: 3,
      hardLimit: 5,
      batchId: 'batch_1',
      workerKey: 'w1',
      metadata: {'aiCalls': 1, 'cost': 0.1},
    );
    expect(r1, isNotNull);
    expect(r1!.status, ReservationStatus.reserved);
    final r2 = await service.reserve(
      budgetId: budget.budgetId,
      now: now,
      scope: 'ai_calls',
      amount: 3,
      hardLimit: 5,
      batchId: 'batch_1',
    );
    expect(r2, isNull, reason: '3 + 3 > 5 必须拒绝');
    expect(await service.reservedAmount(budget.budgetId, now), 3);

    expect(await service.commit(r1.reservationId, now: now), isTrue);
    expect(await service.release(r1.reservationId), isFalse);
    expect(await service.reservedAmount(budget.budgetId, now), 0);
    final usage = await repo.getDailyUsage(budget.budgetId, now);
    expect(usage['ai_calls'], 1);
    expect(usage['cost'], closeTo(0.1, 0.0001));

    final r3 = await service.reserve(
      budgetId: budget.budgetId,
      now: now,
      scope: 'ai_calls',
      amount: 2,
      hardLimit: 5,
    );
    expect(r3, isNotNull);
    expect(await service.release(r3!.reservationId, now: now), isTrue);
    expect(await service.reservedAmount(budget.budgetId, now), 0);
  });

  test('并发申请的累计额度不会超过硬上限', () async {
    final db = await openMigratedTestDb();
    addTearDown(db.close);
    final repo = BudgetRepository(db);
    final budget = ResourceBudget(name: '并发预算', maxDailyAiCalls: 4);
    await repo.save(budget);
    final service = BudgetReservationService(db);
    final now = DateTime.utc(2026, 12, 25, 11);

    final results = await Future.wait([
      for (var i = 0; i < 8; i++)
        service.reserve(
          budgetId: budget.budgetId,
          now: now,
          scope: 'ai_calls',
          amount: 1,
          hardLimit: 4,
          batchId: 'batch_concurrent',
        ),
    ]);
    expect(results.whereType<BudgetReservation>().length, 4);
    expect(results.where((r) => r == null).length, 4);
    expect(await service.reservedAmount(budget.budgetId, now), 4);

    // 过期预留可恢复清理
    final expired = await service.expireStale(
      ttl: const Duration(minutes: 1),
      now: now.add(const Duration(minutes: 10)),
    );
    expect(expired, 4);
    expect(await service.reservedAmount(budget.budgetId, now), 0);
  });

  test('SharedBudgetHandle 同时受 Worker 软配额与批次硬上限约束', () async {
    final db = await openMigratedTestDb();
    addTearDown(db.close);
    final repo = BudgetRepository(db);
    final budget = ResourceBudget(name: '共享', maxDailyTokens: 10);
    await repo.save(budget);
    final service = BudgetReservationService(db);
    final now = DateTime.utc(2026, 12, 25, 12);
    final handle = SharedBudgetHandle(
      service: service,
      budgetId: budget.budgetId,
      batchId: 'batch_shared',
      snapshot: budget.snapshot(),
      now: now,
      batchHardLimit: 2,
    );

    final a = await handle.reserveWorkerRequest('w1', workerSoftQuota: 2);
    final b = await handle.reserveWorkerRequest('w1', workerSoftQuota: 2);
    expect(a, isNotNull);
    expect(b, isNotNull);
    expect(await handle.reserveWorkerRequest('w1', workerSoftQuota: 2), isNull);
    final c = await handle.reserveWorkerRequest('w2', workerSoftQuota: 5);
    expect(c, isNull, reason: '批次硬上限 3 已满');
    await handle.commit(a!);
    expect(handle.spentBy('w1'), 1);
    await handle.release(b!);
  });
}

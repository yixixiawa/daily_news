import 'dart:async';

import 'package:daily_news/core/task/task_cancellation.dart';
import 'package:daily_news/models/task/task_record.dart';
import 'package:daily_news/services/collectors/collector_interface.dart';
import 'package:daily_news/services/repositories/task_repository.dart';
import 'package:daily_news/services/scheduling/queue_scheduling_bridge.dart';
import 'package:daily_news/services/task/task_executor.dart';
import 'package:daily_news/services/task/task_orchestrator.dart';
import 'package:daily_news/services/task/task_queue.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/migration_test_db.dart';

void main() {
  setUpAll(initTestFfi);

  test('调度器认领时间槽后通过统一队列投递，重复时间槽不重复执行', () async {
    final db = await openMigratedTestDb();
    addTearDown(db.close);
    final executed = <String>[];
    final repo = TaskRepository(db);
    final queue = TaskQueue(
      executor: TaskExecutor({
        TaskType.subscriptionCollection: (cmd, token, progress) async {
          executed.add('${cmd.subscriptionId}:${cmd.payload['trigger']}');
          return TaskOutcome(
            status: TaskStatus.completed,
            summary: {'inserted': 3, 'updated': 0, 'filtered': 0, 'requests': 1},
          );
        },
      }),
      repository: repo,
    );
    final orchestrator = TaskOrchestrator(queue: queue, executor: queue.executor);

    // 用队列桥接构造调度器（注入 Mock fetcher 避免真实网络）
    final bridge = QueueSchedulingBridge(
      db: db,
      orchestrator: orchestrator,
      fetcher: _NoopFetcher(),
    );
    // 注册验证用处理器覆盖桥接的订阅执行器，以断言投递路径
    orchestrator.register(
      TaskType.subscriptionCollection,
      (cmd, token, progress) async {
        executed.add('${cmd.subscriptionId}:${cmd.payload['trigger']}');
        return TaskOutcome(
          status: TaskStatus.completed,
          summary: {'inserted': 3, 'updated': 0, 'filtered': 0, 'requests': 1},
        );
      },
    );

    final now = DateTime.utc(2026, 12, 25, 8, 0);
    await db.insert('subscription_profiles', {
      'subscription_id': 'sub_q',
      'name': '队列订阅',
      'enabled': 1,
      'config_version': 1,
      'created_at': now.toIso8601String(),
      'updated_at': now.toIso8601String(),
    });
    await db.insert('subscription_schedules', {
      'schedule_id': 'sched_q',
      'subscription_id': 'sub_q',
      'frequency': 'daily',
      'minute_of_day': 480,
      'enabled': 1,
      'created_at': now.toIso8601String(),
      'updated_at': now.toIso8601String(),
    });

    final first = await bridge.scheduler.runDue(now);
    expect(first, hasLength(1));
    expect(first.single.status.name, 'completed');
    expect(executed, ['sub_q:scheduled']);

    final second = await bridge.scheduler.runDue(now.add(const Duration(minutes: 1)));
    expect(second, isEmpty);
    expect(executed, hasLength(1));
    expect(await repo.list(type: TaskType.subscriptionCollection), hasLength(1));
  });

  test('取消订阅批量任务时传播到排队与执行中任务', () async {
    final started = <String>[];
    final release = Completer<void>();
    final queue = TaskQueue(
      config: const TaskQueueConfig(maxConcurrentTasks: 1),
      executor: TaskExecutor({
        TaskType.subscriptionCollection: (cmd, token, progress) async {
          started.add(cmd.taskId);
          await release.future;
          return 'ok';
        },
      }),
    );
    final f1 = queue.submit(TaskCommand(
      type: TaskType.subscriptionCollection,
      subscriptionId: 'sub_cancel',
    ));
    final f2 = queue.submit(TaskCommand(
      type: TaskType.subscriptionCollection,
      subscriptionId: 'sub_cancel',
    ));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await queue.cancelSubscription('sub_cancel');
    release.complete();
    final r1 = await f1;
    final r2 = await f2;
    expect(r1.status, TaskStatus.cancelled);
    expect(r2.status, TaskStatus.cancelled);
    expect(started, hasLength(1));
  });
}

class _NoopFetcher implements ContentFetcher {
  @override
  Future<HttpPayload> fetch(
    Uri uri, {
    int maxBytes = SafeContentFetcher.defaultMaxBytes,
    Duration timeout = SafeContentFetcher.defaultTimeout,
    TaskCancellationToken? token,
  }) async =>
      HttpPayload(uri: uri, bytes: const [], contentType: 'text/plain', statusCode: 200);
}

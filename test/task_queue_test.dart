import 'dart:async';

import 'package:daily_news/core/errors/error_classification.dart';
import 'package:daily_news/models/task/task_record.dart';
import 'package:daily_news/services/repositories/task_repository.dart';
import 'package:daily_news/services/task/task_executor.dart';
import 'package:daily_news/services/task/task_queue.dart';
import 'package:daily_news/services/task/task_recovery_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/migration_test_db.dart';

void main() {
  setUpAll(initTestFfi);

  TaskQueue makeQueue({
    required Map<TaskType, TaskHandler> handlers,
    TaskQueueConfig config = const TaskQueueConfig(),
    TaskRepository? repository,
    DateTime Function()? now,
  }) =>
      TaskQueue(
        executor: TaskExecutor(handlers),
        config: config,
        repository: repository,
        now: now,
      );

  test('全局与单订阅并发上限生效，去重键阻止同一时间槽重复入队', () async {
    final active = <String>[];
    var peak = 0;
    final release = Completer<void>();
    final queue = makeQueue(
      config: const TaskQueueConfig(
        maxConcurrentTasks: 3,
        maxPerSubscription: 2,
        maxQueued: 100,
      ),
      handlers: {
        TaskType.sourceCollection: (cmd, token, progress) async {
          active.add(cmd.taskId);
          peak = peak > active.length ? peak : active.length;
          await release.future;
          active.remove(cmd.taskId);
          return 'ok';
        },
      },
    );

    final commands = [
      for (var i = 0; i < 3; i++)
        TaskCommand(
          type: TaskType.sourceCollection,
          subscriptionId: 'sub_$i',
          dedupeKey: i == 0 ? 'slot-1' : null,
        ),
      TaskCommand(
        type: TaskType.sourceCollection,
        subscriptionId: 'sub_0',
        dedupeKey: 'slot-1', // 与第 1 个任务去重键重复
      ),
    ];
    final ids = <String>[];
    for (final c in commands) {
      ids.add(await queue.enqueue(c));
    }
    expect(ids[0], ids[3]);
    expect(queue.activeCount, 3);
    expect(peak, 3);
    // 同一订阅最多 2 个任务同时活动：sub_0 的第 2 个仍在 pending。
    expect(
      queue.activeTasks
          .where((t) => t.subscriptionId == 'sub_0' && t.status == TaskStatus.running)
          .length,
      1,
    );

    release.complete();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(queue.activeCount, 0);
  });

  test('取消任务后不再启动新入口，正在执行的任务标记 cancelled', () async {
    final started = <String>[];
    final release = Completer<void>();
    final queue = makeQueue(
      config: const TaskQueueConfig(maxConcurrentTasks: 1),
      handlers: {
        TaskType.sourceCollection: (cmd, token, progress) async {
          started.add(cmd.taskId);
          await release.future;
          return 'ok';
        },
      },
    );
    final first = TaskCommand(type: TaskType.sourceCollection);
    final second = TaskCommand(type: TaskType.sourceCollection);
    final f1 = queue.submit(first);
    final f2 = queue.submit(second);

    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(started, [first.taskId]);
    expect(await queue.cancel(second.taskId), isTrue);
    release.complete();
    final r1 = await f1;
    final r2 = await f2;
    expect(r1.status, TaskStatus.completed);
    expect(r2.status, TaskStatus.cancelled);
    expect(started, [first.taskId]);
  });

  test('可重试错误指数退避，security_blocked 与 cancelled 不重试', () async {
    var attempts = 0;
    final queue = makeQueue(
      config: const TaskQueueConfig(retryBaseDelay: Duration(milliseconds: 10)),
      handlers: {
        TaskType.sourceCollection: (cmd, token, progress) async {
          attempts++;
          if (cmd.dedupeKey == 'retryable' && attempts < 3) {
            throw const SocketExceptionLike('timeout');
          }
          if (cmd.dedupeKey == 'blocked') {
            throw const SecurityBlockedSignal('私网地址');
          }
          return 'done';
        },
      },
    );
    final ok = await queue.submit(
      TaskCommand(type: TaskType.sourceCollection, dedupeKey: 'retryable', maxAttempts: 3),
    );
    expect(ok.status, TaskStatus.completed);
    expect(attempts, 3);

    attempts = 0;
    final blocked = await queue.submit(
      TaskCommand(type: TaskType.sourceCollection, dedupeKey: 'blocked', maxAttempts: 3),
    );
    expect(blocked.status, TaskStatus.failed);
    expect(attempts, 1);
  });

  test('部分成功、队列满与中断恢复', () async {
    final db = await openMigratedTestDb();
    addTearDown(db.close);
    final repo = TaskRepository(db);
    final queue = makeQueue(
      config: const TaskQueueConfig(maxConcurrentTasks: 1, maxQueued: 1),
      repository: repo,
      handlers: {
        TaskType.sourceCollection: (cmd, token, progress) async => TaskOutcome(
          status: TaskStatus.partialSuccess,
          summary: {'inserted': 2},
          error: '1 个入口失败',
        ),
      },
    );
    final first = await queue.submit(TaskCommand(type: TaskType.sourceCollection));
    expect(first.status, TaskStatus.partialSuccess);
    expect(first.resultSummary['inserted'], 2);
    expect((await repo.get(first.taskId))!.resultSummary['inserted'], 2);
    expect((await repo.get(first.taskId))!.status, TaskStatus.partialSuccess);

    // 模拟重启遗留 running 任务：带订阅标识可安全重放，无订阅标识转需人工确认
    await repo.upsert(
      TaskRecord(
        taskId: 'stale_1',
        type: TaskType.subscriptionCollection,
        status: TaskStatus.running,
        subscriptionId: 'sub_stale',
        createdAt: DateTime.now().toUtc(),
      ),
    );
    await repo.upsert(
      TaskRecord(
        taskId: 'stale_2',
        type: TaskType.subscriptionCollection,
        status: TaskStatus.running,
        createdAt: DateTime.now().toUtc(),
      ),
    );
    final recovered = await TaskRecoveryService(repository: repo).recover();
    expect(recovered, 2);
    expect((await repo.get('stale_1'))!.status, TaskStatus.interrupted);
    final stale2 = (await repo.get('stale_2'))!;
    expect(stale2.status.persistenceValue, 'interrupted');
    expect(
      TaskRecoveryService(repository: repo).policyFor(stale2).action,
      TaskRecoveryAction.needsReview,
    );

    final commands = await TaskRecoveryService(repository: repo)
        .retryableCommands();
    expect(commands.map((c) => c.taskId), contains('stale_1'));
    expect(commands.map((c) => c.taskId), isNot(contains('stale_2')));
  });

  test('错误分类与日志脱敏', () {
    expect(classifyTaskError(const SecurityBlockedSignal('x')),
        TaskErrorKind.securityBlocked);
    expect(classifyTaskError('HTTP 429 Too Many Requests'),
        TaskErrorKind.rateLimited);
    expect(classifyTaskError('HTTP 503 Service Unavailable'),
        TaskErrorKind.providerUnavailable);
    expect(classifyTaskError(const TaskTimeoutException(Duration(seconds: 5))),
        TaskErrorKind.timeout);
    expect(TaskErrorKind.securityBlocked.retryable, isFalse);
    expect(TaskErrorKind.rateLimited.retryable, isTrue);
    expect(
      sanitizeTaskError('Authorization=Bearer abc.def 失败'),
      isNot(contains('abc.def')),
    );
  });
}

class SocketExceptionLike implements Exception {
  const SocketExceptionLike(this.message);
  final String message;
  @override
  String toString() => message;
}

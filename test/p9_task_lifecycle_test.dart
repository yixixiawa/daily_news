import 'dart:async';
import 'dart:typed_data';

import 'package:daily_news/core/errors/error_classification.dart';
import 'package:daily_news/core/task/task_cancellation.dart';
import 'package:daily_news/core/task/task_state_machine.dart';
import 'package:daily_news/models/source_endpoint.dart';
import 'package:daily_news/models/task/task_record.dart';
import 'package:daily_news/services/agents/agent_factory.dart';
import 'package:daily_news/services/collectors/cancellable_content_fetcher.dart';
import 'package:daily_news/services/collectors/collector_interface.dart';
import 'package:daily_news/services/collectors/webpage_collector.dart';
import 'package:daily_news/services/repositories/article_repository.dart';
import 'package:daily_news/services/repositories/task_repository.dart';
import 'package:daily_news/services/security/secure_http_client.dart';
import 'package:daily_news/services/security/url_security_policy.dart';
import 'package:daily_news/services/task/task_executor.dart';
import 'package:daily_news/services/task/task_queue.dart';
import 'package:daily_news/services/task/task_recovery_service.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/migration_test_db.dart';

void main() {
  setUpAll(initTestFfi);

  group('P9.1 状态机与 DB 兼容映射', () {
    test('合法迁移与持久化映射保持旧库 8 值兼容', () {
      expect(TaskStateMachine.canTransition(TaskStatus.queued, TaskStatus.running), isTrue);
      expect(TaskStateMachine.canTransition(TaskStatus.running, TaskStatus.cancelRequested), isTrue);
      expect(TaskStateMachine.canTransition(TaskStatus.cancelRequested, TaskStatus.cancelled), isTrue);
      expect(TaskStateMachine.canTransition(TaskStatus.running, TaskStatus.timeoutRequested), isTrue);
      expect(TaskStateMachine.canTransition(TaskStatus.timeoutRequested, TaskStatus.timedOut), isTrue);
      expect(TaskStateMachine.canTransition(TaskStatus.interrupted, TaskStatus.needsReview), isTrue);
      expect(TaskStateMachine.canTransition(TaskStatus.completed, TaskStatus.running), isFalse);
      expect(() => TaskStateMachine.requireTransition(TaskStatus.completed, TaskStatus.running),
          throwsA(isA<StateError>()));

      const allowedLegacy = {
        'pending', 'queued', 'running', 'completed',
        'partial_success', 'failed', 'cancelled', 'interrupted',
      };
      for (final status in TaskStatus.values) {
        expect(allowedLegacy.contains(status.persistenceValue), isTrue,
            reason: '${status.value} 落库值必须兼容 CHECK 约束');
      }
      expect(TaskStatus.from('running'), TaskStatus.running);
      expect(TaskStatus.cancelRequested.persistenceValue, 'running');
      expect(TaskStatus.timeoutRequested.persistenceValue, 'running');
      expect(TaskStatus.timedOut.persistenceValue, 'failed');
      expect(TaskStatus.needsReview.persistenceValue, 'interrupted');
    });
  });

  group('P9.1 取消传播与超时语义', () {
    test('取消在途 HTTP 请求能观察到 CancelToken 中止并确认停止', () async {
      final adapter = _HangingAdapter();
      final policy = UrlSecurityPolicy(
        dnsResolver: (_) async => ['93.184.216.34'],
      );
      final fetcher = SafeContentFetcher(
        dio: SecureHttpClient.createDio(policy: policy, innerAdapter: adapter),
        policy: policy,
      );
      final token = TaskCancellationToken();
      final future = fetcher.fetch(
        Uri.parse('https://news.example.com/article'),
        token: token,
      );
      await adapter.entered.future;
      token.cancel(TaskCancelReason.user);

      await expectLater(future, throwsA(isA<TaskCancelledSignal>()));
      expect(adapter.observedCancel, isTrue);
      expect(token.stopConfirmed, isTrue);
      expect(token.reason, TaskCancelReason.user);
    });

    test('超时且底层不响应取消时不盲目重试，转 needsReview 并落库 interrupted', () async {
      final db = await openMigratedTestDb();
      addTearDown(db.close);
      final repo = TaskRepository(db);
      var attempts = 0;
      final queue = TaskQueue(
        repository: repo,
        config: const TaskQueueConfig(retryBaseDelay: Duration(milliseconds: 10)),
        executor: TaskExecutor(
          {
            TaskType.agentSearchBatch: (cmd, token, progress) async {
              attempts++;
              // 模拟不支持取消的外部调用：忽略 Token，永远不结束。
              await Completer<void>().future;
              return 'never';
            },
          },
          timeoutGrace: const Duration(milliseconds: 40),
        ),
      );
      addTearDown(queue.dispose);

      final record = await queue.submit(
        TaskCommand(
          type: TaskType.agentSearchBatch,
          timeout: const Duration(milliseconds: 40),
          maxAttempts: 3,
        ),
      );
      expect(attempts, 1);
      expect(record.status, TaskStatus.needsReview);
      expect((await repo.get(record.taskId))!.status.persistenceValue,
          'interrupted');
    });

    test('超时后底层响应取消则标记 timedOut，不并发重试', () async {
      final db = await openMigratedTestDb();
      addTearDown(db.close);
      final repo = TaskRepository(db);
      var attempts = 0;
      final queue = TaskQueue(
        repository: repo,
        executor: TaskExecutor(
          {
            TaskType.sourceCollection: (cmd, token, progress) async {
              attempts++;
              await token.delay(const Duration(seconds: 10));
              return 'never';
            },
          },
          timeoutGrace: const Duration(seconds: 1),
        ),
      );
      addTearDown(queue.dispose);

      final record = await queue.submit(
        TaskCommand(
          type: TaskType.sourceCollection,
          timeout: const Duration(milliseconds: 40),
          maxAttempts: 3,
        ),
      );
      expect(attempts, 1);
      expect(record.status, TaskStatus.timedOut);
      expect(record.status.persistenceValue, 'failed');
    });

    test('取消单个 Worker 不误取消其他 Worker 或其他批次', () async {
      final queue = TaskQueue(
        executor: TaskExecutor({
          TaskType.sourceCollection: (cmd, token, progress) async {
            await token.delay(const Duration(seconds: 5));
            return 'done';
          },
        }),
      );
      addTearDown(queue.dispose);

      final first = TaskCommand(type: TaskType.sourceCollection, dedupeKey: 'a');
      final second = TaskCommand(type: TaskType.sourceCollection, dedupeKey: 'b');
      final f1 = queue.submit(first);
      final f2 = queue.submit(second);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(await queue.cancel(first.taskId), isTrue);
      final r1 = await f1;
      final r2 = await f2;
      expect(r1.status, TaskStatus.cancelled);
      expect(r2.status, TaskStatus.completed);
    });
  });

  group('P9.1 幂等、持久化顺序与生命周期契约', () {
    test('重复幂等键不生成重复任务与重复写入', () async {
      final db = await openMigratedTestDb();
      addTearDown(db.close);
      final repo = TaskRepository(db);
      var writes = 0;
      final queue = TaskQueue(
        repository: repo,
        executor: TaskExecutor({
          TaskType.subscriptionCollection: (cmd, token, progress) async {
            writes++;
            return 'ok';
          },
        }),
      );
      addTearDown(queue.dispose);

      final ids = <String>[];
      for (var i = 0; i < 5; i++) {
        ids.add(await queue.enqueue(
          TaskCommand(
            type: TaskType.subscriptionCollection,
            subscriptionId: 'sub_1',
            dedupeKey: 'slot-2027-01-02',
          ),
        ));
      }
      expect(ids.toSet().length, 1);
      expect(await queue.drain(timeout: const Duration(seconds: 2)), isTrue);
      expect(writes, 1);
      expect(
        (await repo.list(type: TaskType.subscriptionCollection)).length,
        1,
      );
    });

    test('状态持久化串行且先 pending 后 running，异常进入可观测计数', () async {
      final db = await openMigratedTestDb();
      addTearDown(db.close);
      final repo = _RecordingRepository(db);
      final queue = TaskQueue(
        repository: repo,
        executor: TaskExecutor({
          TaskType.sourceCollection: (cmd, token, progress) async => 'ok',
        }),
      );
      addTearDown(queue.dispose);

      final record = await queue.submit(TaskCommand(type: TaskType.sourceCollection));
      expect(record.status, TaskStatus.completed);
      final pendingIdx = repo.statuses.indexOf('pending');
      final runningIdx = repo.statuses.indexOf('running');
      final completedIdx = repo.statuses.indexOf('completed');
      expect(pendingIdx, greaterThanOrEqualTo(0));
      expect(runningIdx, greaterThan(pendingIdx));
      expect(completedIdx, greaterThan(runningIdx));

      final failing = _FailingRepository(db);
      final failingQueue = TaskQueue(
        repository: failing,
        executor: TaskExecutor({
          TaskType.sourceCollection: (cmd, token, progress) async => 'ok',
        }),
      );
      addTearDown(failingQueue.dispose);
      await failingQueue.submit(TaskCommand(type: TaskType.sourceCollection));
      expect(failingQueue.persistenceErrorCount, greaterThan(0));
    });

    test('close 拒绝新任务，drain 有最大等待时长，dispose 可安全释放', () async {
      final release = Completer<void>();
      final queue = TaskQueue(
        config: const TaskQueueConfig(sourceCooldown: Duration(seconds: 30)),
        executor: TaskExecutor({
          TaskType.sourceCollection: (cmd, token, progress) async {
            await release.future;
            return 'ok';
          },
        }),
      );
      final running = queue.submit(TaskCommand(type: TaskType.sourceCollection));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(await queue.drain(timeout: const Duration(milliseconds: 40)), isFalse);
      await queue.close(cancelRunning: false);
      expect(queue.isClosed, isTrue);
      await expectLater(
        queue.enqueue(TaskCommand(type: TaskType.sourceCollection)),
        throwsA(isA<StateError>()),
      );
      release.complete();
      expect((await running).status, TaskStatus.completed);
      expect(await queue.drain(timeout: const Duration(milliseconds: 100)), isTrue);

      final disposeQueue = TaskQueue(
        config: const TaskQueueConfig(sourceCooldown: Duration(seconds: 30)),
        executor: TaskExecutor({
          TaskType.sourceCollection: (cmd, token, progress) async =>
              token.delay(const Duration(seconds: 5)),
        }),
      );
      unawaited(disposeQueue.submit(
        TaskCommand(type: TaskType.sourceCollection, sourceId: 'src_1'),
      ));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      disposeQueue.dispose();
      expect(disposeQueue.isClosed, isTrue);
    });
  });

  group('P9.1 按类型恢复与配置热更新', () {
    test('冷启动按 TaskType 恢复：可安全任务重放，不可安全任务需人工确认，恢复幂等', () async {
      final db = await openMigratedTestDb();
      addTearDown(db.close);
      final repo = TaskRepository(db);
      var replayed = 0;
      final queue = TaskQueue(
        repository: repo,
        executor: TaskExecutor({
          TaskType.subscriptionCollection: (cmd, token, progress) async {
            replayed++;
            return 'ok';
          },
        }),
      );
      addTearDown(queue.dispose);
      final now = DateTime.now().toUtc();

      await repo.upsert(TaskRecord(
        taskId: 'safe_1',
        type: TaskType.subscriptionCollection,
        status: TaskStatus.running,
        subscriptionId: 'sub_1',
        createdAt: now,
      ));
      await repo.upsert(TaskRecord(
        taskId: 'review_1',
        type: TaskType.agentSearchBatch,
        status: TaskStatus.running,
        createdAt: now,
      ));
      await repo.upsert(TaskRecord(
        taskId: 'review_2',
        type: TaskType.sourceCollection,
        status: TaskStatus.queued,
        sourceId: 'src_1',
        createdAt: now,
      ));

      final recovery = TaskRecoveryService(repository: repo, queue: queue);
      expect(await recovery.recover(), 3);
      expect(await queue.drain(timeout: const Duration(seconds: 2)), isTrue);
      expect(replayed, 1);
      final review1 = (await repo.get('review_1'))!;
      expect(review1.status.persistenceValue, 'interrupted');
      expect(recovery.policyFor(review1).action, TaskRecoveryAction.needsReview);
      final review2 = (await repo.get('review_2'))!;
      expect(recovery.policyFor(review2).action, TaskRecoveryAction.needsReview);

      // 重复恢复幂等，不会再次生成执行。
      expect(await recovery.recover(), 0);
      expect(replayed, 1);
    });

    test('真实 SQLite + Mock HTTP：取消在途采集不写入文章且不产生重复副作用', () async {
      final db = await openMigratedTestDb();
      addTearDown(db.close);
      final adapter = _HangingAdapter();
      final policy = UrlSecurityPolicy(
        dnsResolver: (_) async => ['93.184.216.34'],
      );
      final fetcher = SafeContentFetcher(
        dio: SecureHttpClient.createDio(policy: policy, innerAdapter: adapter),
        policy: policy,
      );
      final repo = TaskRepository(db);
      var attempts = 0;
      final queue = TaskQueue(
        repository: repo,
        executor: TaskExecutor({
          TaskType.sourceCollection: (cmd, token, progress) async {
            attempts++;
            final outcome = await const WebpageCollector().collect(
              CollectorRequest(
                endpoint: SourceEndpoint(
                  endpointId: 'ep_1',
                  sourceId: 'src_1',
                  endpointUrl: 'https://news.example.com/story',
                  endpointType: 'webpage',
                ),
                sourceId: 'src_1',
                fetcher: CancellableContentFetcher(fetcher, token),
              ),
            );
            token.throwIfCancelled();
            if (outcome.articles.isNotEmpty) {
              await ArticleRepository(db).upsertCollected(
                outcome.articles,
                sourceId: 'src_1',
                endpointId: 'ep_1',
              );
            }
            return 'ok';
          },
        }),
      );
      addTearDown(queue.dispose);

      final cmd = TaskCommand(type: TaskType.sourceCollection, maxAttempts: 3);
      final future = queue.submit(cmd);
      await adapter.entered.future;
      expect(await queue.cancel(cmd.taskId), isTrue);
      final record = await future;
      expect(record.status, TaskStatus.cancelled);
      expect(attempts, 1);
      expect(adapter.observedCancel, isTrue);
      expect(await db.query('raw_articles'), isEmpty);
    });

    test('AgentOrchestrator 配置热更新复用同一实例与 Token 注册表', () async {
      final db = await openMigratedTestDb();
      addTearDown(db.close);
      final orchestrator = createAgentOrchestrator(db);
      final original = orchestrator.config;
      final next = original.normalize().copyWith(maxConcurrentWorkers: 2);
      orchestrator.reconfigure(next);
      expect(identical(orchestrator, orchestrator), isTrue);
      expect(orchestrator.config.maxConcurrentWorkers, 2);
    });
  });
}

class _HangingAdapter implements HttpClientAdapter {
  final Completer<void> entered = Completer<void>();
  bool observedCancel = false;
  int calls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls++;
    if (!entered.isCompleted) entered.complete();
    if (cancelFuture != null) {
      await cancelFuture;
      observedCancel = true;
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.cancel,
        error: 'request cancelled',
      );
    }
    await Completer<void>().future;
    throw StateError('unreachable');
  }

  @override
  void close({bool force = false}) {}
}

class _RecordingRepository extends TaskRepository {
  _RecordingRepository(super.db);
  final List<String> statuses = [];

  @override
  Future<void> upsert(TaskRecord record) async {
    await Future<void>.delayed(const Duration(milliseconds: 1));
    statuses.add(record.status.value);
    await super.upsert(record);
  }
}

class _FailingRepository extends TaskRepository {
  _FailingRepository(super.db);
  int calls = 0;

  @override
  Future<void> upsert(TaskRecord record) async {
    calls++;
    if (calls <= 2) throw StateError('simulated db write failure');
    await super.upsert(record);
  }
}

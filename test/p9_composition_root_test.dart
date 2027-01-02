import 'dart:io';

import 'package:daily_news/app/app_dependencies.dart';
import 'package:daily_news/core/task/task_cancellation.dart';
import 'package:daily_news/models/agent/agent_config.dart';
import 'package:daily_news/models/agent/agent_models.dart';
import 'package:daily_news/models/scheduled_task_run.dart';
import 'package:daily_news/models/source_endpoint.dart';
import 'package:daily_news/models/task/task_record.dart';
import 'package:daily_news/providers/agent_task_state.dart';
import 'package:daily_news/providers/collection_state.dart';
import 'package:daily_news/services/collectors/collection_service.dart';
import 'package:daily_news/services/repositories/task_repository.dart';
import 'package:daily_news/services/scheduling/subscription_scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

import 'helpers/migration_test_db.dart';

void main() {
  setUpAll(initTestFfi);

  late Database db;
  late AppDependencies deps;

  setUp(() async {
    db = await openMigratedTestDb();
    deps = await AppDependencies.initialize(
      database: db,
      agentConfig: AgentConfig.defaults,
      recoverOnStart: false,
    );
  });

  tearDown(() async {
    deps.dispose();
    await db.close();
  });

  test('Composition Root 只创建一套队列与总控，且三条入口共用同一实例', () {
    expect(deps.bridge.orchestrator, same(deps.orchestrator));
    expect(deps.bridge.scheduler.orchestrator, same(deps.orchestrator));
    expect(deps.orchestrator.queue.repository, isA<TaskRepository>());
    expect(deps.orchestrator.executor, deps.bridge.orchestrator.executor);

    // 生产实际使用的三类任务均已注册处理器
    for (final type in [
      TaskType.sourceCollection,
      TaskType.subscriptionCollection,
      TaskType.agentSearchBatch,
    ]) {
      expect(deps.orchestrator.executor.supports(type), isTrue,
          reason: '${type.value} 应有已注册处理器');
    }
    // 未投递生产的类型明确失败，不静默忽略
    expect(deps.orchestrator.executor.supports(TaskType.editorialCompile), isFalse);
  });

  test('CollectionState 采集命令经统一队列并落库，无 queue-null 旁路', () async {
    final state = CollectionState(
      orchestrator: deps.orchestrator,
      subscriptionId: 'sub_test',
    );
    final endpoint = SourceEndpoint(
      endpointId: 'ep_test',
      sourceId: 'src_test',
      endpointUrl: 'https://news.example.com/rss',
      endpointType: 'rss',
    );

    TaskCommand? captured;
    deps.orchestrator.register(
      TaskType.sourceCollection,
      (cmd, token, progress) async {
        captured = cmd;
        return const ScheduleExecutionResult(
          status: TaskRunStatus.completed,
          inserted: 2,
          requests: 1,
        );
      },
    );

    final result = await state.collectEndpoint(
      endpoint,
      subscriptionId: 'sub_test',
    );

    expect(captured, isNotNull);
    expect(captured!.type, TaskType.sourceCollection);
    expect(captured!.payload['endpointId'], 'ep_test');
    expect(result.inserted, 2);
    expect(result.status, CollectionJobStatus.completed);

    final repo = deps.orchestrator.queue.repository!;
    final record = await repo.get(captured!.taskId);
    expect(record, isNotNull);
    expect(record!.status, TaskStatus.completed);
    expect(record.type, TaskType.sourceCollection);

    // 静态断言：生产实现不再保留 queue==null 直接执行分支
    final source = File('lib/providers/collection_state.dart').readAsStringSync();
    expect(source, isNot(contains('queue == null')));
    expect(source, isNot(contains('useQueue')));
  });

  test('AgentTaskState 搜索与取消经同一队列实例，并落库 task_records', () async {
    final state = AgentTaskState(
      orchestrator: deps.orchestrator,
      database: Future.value(db),
      config: AgentConfig.defaults,
    );
    final expected = AgentBatchResult(
      batchId: 'batch_1',
      status: AgentBatchStatus.completed,
      successfulWorkers: 2,
    );

    TaskCommand? captured;
    deps.orchestrator.register(
      TaskType.agentSearchBatch,
      (cmd, token, progress) async {
        captured = cmd;
        return expected;
      },
    );

    final result = await state.startSearch(query: '国产操作系统');
    expect(result.batchId, 'batch_1');
    expect(captured, isNotNull);
    expect(captured!.type, TaskType.agentSearchBatch);
    expect(captured!.payload['query'], '国产操作系统');

    final repo = deps.orchestrator.queue.repository!;
    final record = await repo.get(captured!.taskId);
    expect(record, isNotNull);
    expect(record!.type, TaskType.agentSearchBatch);
    expect(record.status, TaskStatus.completed);
  });

  test('未注册任务类型明确失败，不静默忽略', () async {
    final outcome = await deps.orchestrator.executor.execute(
      TaskCommand(type: TaskType.editorialCompile),
      TaskCancellationToken(),
    );
    expect(outcome.status, TaskStatus.failed);
    expect(outcome.error, contains('未注册的任务类型'));
  });
}

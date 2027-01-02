import 'package:daily_news/models/agent/agent_models.dart';
import 'package:daily_news/providers/agent_task_state.dart';
import 'package:daily_news/screens/agents/agent_task_screen.dart';
import 'package:daily_news/services/repositories/agent_repository.dart';
import 'package:daily_news/services/task/task_orchestrator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite/sqflite.dart';

import 'helpers/migration_test_db.dart';

class _FakeAgentTaskState extends AgentTaskState {
  _FakeAgentTaskState({required super.repository})
      : super(orchestrator: createTaskOrchestrator(handlers: const {}));

  @override
  Future<AgentBatchResult> startSearch({
    required String query,
    SearchScope scope = const SearchScope(),
    String? taskId,
    String? providerId,
  }) async {
    final result = AgentBatchResult(
      batchId: 'batch_ui_test',
      status: AgentBatchStatus.partialSuccess,
      validCandidates: 2,
      collectedArticleIds: const ['art_1'],
      successfulWorkers: 1,
      failedWorkers: 1,
      error: 'w2: HTTP 503 Service Unavailable',
    );
    _last = result;
    notifyListeners();
    return result;
  }

  AgentBatchResult? _last;

  @override
  AgentBatchResult? get lastResult => _last ?? super.lastResult;
}

void main() {
  setUpAll(initTestFfi);

  late Database db;
  late AgentRepository repo;

  setUp(() async {
    db = await openMigratedTestDb();
    repo = AgentRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  testWidgets('搜索任务中心区分批次状态并展示 Worker 结果',
      (tester) async {
    final state = _FakeAgentTaskState(repository: repo);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AgentTaskState>.value(value: state),
        ],
        child: const MaterialApp(home: AgentTaskScreen()),
      ),
    );
    await tester.pump();
    expect(find.text('搜索任务中心'), findsOneWidget);
    expect(find.text('暂无搜索批次'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '人工智能');
    await tester.tap(find.text('发起搜索'));
    await tester.pumpAndSettle();

    expect(find.textContaining('部分成功'), findsWidgets);
    expect(find.textContaining('入库文章 1'), findsOneWidget);
    expect(find.textContaining('失败 Worker 1'), findsWidgets);
    expect(batchStatusLabel(AgentBatchStatus.partialSuccess), '部分成功');
    expect(batchStatusLabel(AgentBatchStatus.cancelled), '已取消');
    expect(batchStatusLabel(AgentBatchStatus.interrupted), '已中断');
    expect(runStatusLabel(AgentRunStatus.failed), '失败');
    expect(runStatusLabel(AgentRunStatus.queued), '排队中');
  });
}

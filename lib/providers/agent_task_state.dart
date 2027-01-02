import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../core/log.dart';
import '../models/agent/agent_config.dart';
import '../models/agent/agent_models.dart';
import '../models/task/task_record.dart';
import '../services/agents/agent_config_service.dart';
import '../services/database_service.dart';
import '../services/repositories/agent_repository.dart';
import '../services/task/task_orchestrator.dart';

/// 多 Agent 搜索任务状态（§1.3 / §7.2 A）。
///
/// P9.0：页面只通过本 State 发出命令；搜索批次统一经应用级 [TaskOrchestrator]
/// 入队，State 不再自行创建 AgentOrchestrator，启动/取消复用同一队列 Token。
class AgentTaskState extends ChangeNotifier {
  AgentTaskState({
    required this.orchestrator,
    AgentRepository? repository,
    Future<Database>? database,
    AgentConfig? config,
    AgentConfigService? configService,
    this.recoveryCallback,
    this.onConfigUpdated,
  })  : _injectedRepository = repository,
        _databaseFuture = database,
        _injectedConfig = config,
        // ignore: prefer_initializing_formals
        _configService = configService,
        _config = config ?? AgentConfig.defaults;

  final TaskOrchestrator orchestrator;
  final AgentRepository? _injectedRepository;
  Future<Database>? _databaseFuture;
  final AgentConfig? _injectedConfig;
  final AgentConfigService? _configService;
  final Future<int> Function()? recoveryCallback;
  final void Function(AgentConfig)? onConfigUpdated;

  AgentConfig _config = AgentConfig.defaults;
  AgentConfig get config => _config;

  Future<void> loadConfig() async {
    _config = _injectedConfig ??
        await (_configService ?? AgentConfigService()).load();
    notifyListeners();
  }

  Future<AgentConfig> updateConfig(AgentConfig next) async {
    _config = await (_configService ?? AgentConfigService()).save(next);
    onConfigUpdated?.call(_config);
    notifyListeners();
    return _config;
  }

  Future<Database> get _database =>
      _databaseFuture ??= DatabaseService.instance.database;

  Future<AgentRepository> get _repository async =>
      _injectedRepository ?? AgentRepository(await _database);

  bool _running = false;
  Object? _error;
  AgentBatchResult? _lastResult;
  List<Map<String, Object?>> _batches = [];
  String? _activeTaskId;

  bool get running => _running;
  Object? get error => _error;
  AgentBatchResult? get lastResult => _lastResult;
  List<Map<String, Object?>> get batches => List.unmodifiable(_batches);
  String? get activeBatchId => _activeTaskId;

  Future<void> loadHistory({int limit = 30, int offset = 0}) async {
    try {
      _batches = await (await _repository).listBatches(
        limit: limit,
        offset: offset,
      );
      notifyListeners();
    } catch (e, st) {
      AppLog.fail(Layers.state, 'AgentTaskState.loadHistory', e, st);
      _error = e;
      notifyListeners();
    }
  }

  /// 发起一次多 Agent 搜索任务，返回批次最终结果；任务经统一队列执行。
  Future<AgentBatchResult> startSearch({
    required String query,
    SearchScope scope = const SearchScope(),
    String? taskId,
    String? providerId,
  }) async {
    if (_running) throw StateError('已有搜索任务正在执行，请稍后或先取消');
    _running = true;
    _error = null;
    notifyListeners();
    try {
      if (_injectedConfig == null) await loadConfig();
      final command = TaskCommand(
        type: TaskType.agentSearchBatch,
        taskId: taskId,
        payload: {
          'query': query,
          'scope': scope.toJson(),
          'providerId': ?providerId,
        },
      );
      _activeTaskId = command.taskId;
      final record = await orchestrator.submitAndWait(command);
      if (record.error != null) _error = record.error;
      final result = record.result;
      if (result is AgentBatchResult) {
        _lastResult = result;
        await loadHistory();
        return result;
      }
      throw StateError('Agent 搜索任务未返回批次结果（${record.taskId}）');
    } catch (e, st) {
      AppLog.fail(Layers.state, 'AgentTaskState.startSearch', e, st);
      _error = e;
      rethrow;
    } finally {
      _running = false;
      _activeTaskId = null;
      notifyListeners();
    }
  }

  /// 取消当前在途 Agent 搜索任务（经统一队列的同一取消 Token）。
  Future<bool> cancelCurrent() async {
    final id = _activeTaskId;
    if (id == null) return false;
    return orchestrator.cancel(id);
  }

  /// 取消历史中遗留的活动批次（标记为 interrupted）。
  Future<int> recoverInterrupted() async {
    final count = await recoveryCallback?.call() ?? 0;
    await loadHistory();
    return count;
  }
}

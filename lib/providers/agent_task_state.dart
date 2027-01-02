import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../core/log.dart';
import '../models/agent/agent_config.dart';
import '../models/agent/agent_models.dart';
import '../services/agents/agent_config_service.dart';
import '../services/agents/agent_factory.dart';
import '../services/agents/agent_orchestrator.dart';
import '../services/database_service.dart';
import '../services/repositories/agent_repository.dart';

/// 多 Agent 搜索任务状态（§1.3 / §7.2 A）。
///
/// 页面只通过本 State 发起/取消/查询批次，不直接调用 SearchProvider 或 Dio。
class AgentTaskState extends ChangeNotifier {
  AgentTaskState({
    AgentOrchestrator? orchestrator,
    AgentRepository? repository,
    Future<Database>? database,
    AgentConfig? config,
    AgentConfigService? configService,
  })  : _injectedOrchestrator = orchestrator,
        _injectedRepository = repository,
        _databaseFuture = database,
        _injectedConfig = config,
        // ignore: prefer_initializing_formals
        _configService = configService,
        _config = config ?? AgentConfig.defaults;

  final AgentOrchestrator? _injectedOrchestrator;
  final AgentRepository? _injectedRepository;
  Future<Database>? _databaseFuture;
  final AgentConfig? _injectedConfig;
  final AgentConfigService? _configService;

  AgentConfig _config = AgentConfig.defaults;
  AgentConfig get config => _config;

  Future<void> loadConfig() async {
    _config = _injectedConfig ??
        await (_configService ?? AgentConfigService()).load();
    notifyListeners();
  }

  Future<AgentConfig> updateConfig(AgentConfig next) async {
    _config = await (_configService ?? AgentConfigService()).save(next);
    notifyListeners();
    return _config;
  }

  Future<Database> get _database =>
      _databaseFuture ??= DatabaseService.instance.database;

  Future<AgentOrchestrator> get _orchestrator async =>
      _injectedOrchestrator ??
      createAgentOrchestrator(await _database, config: _config);

  Future<AgentRepository> get _repository async =>
      _injectedRepository ?? AgentRepository(await _database);

  bool _running = false;
  Object? _error;
  AgentBatchResult? _lastResult;
  List<Map<String, Object?>> _batches = [];
  String? _activeBatchId;

  bool get running => _running;
  Object? get error => _error;
  AgentBatchResult? get lastResult => _lastResult;
  List<Map<String, Object?>> get batches => List.unmodifiable(_batches);
  String? get activeBatchId => _activeBatchId;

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

  /// 发起一次多 Agent 搜索任务；返回批次最终结果。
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
      final orchestrator = await _orchestrator;
      final result = await orchestrator.run(
        query: query,
        scope: scope,
        taskId: taskId,
        providerId: providerId,
        onBatchCreated: (id) {
          _activeBatchId = id;
          notifyListeners();
        },
      );
      _lastResult = result;
      if (result.error != null) _error = result.error;
      await loadHistory();
      return result;
    } catch (e, st) {
      AppLog.fail(Layers.state, 'AgentTaskState.startSearch', e, st);
      _error = e;
      rethrow;
    } finally {
      _running = false;
      _activeBatchId = null;
      notifyListeners();
    }
  }

  Future<bool> cancelCurrent() async {
    final id = _activeBatchId;
    if (id == null) return false;
    return (await _orchestrator).cancel(id);
  }

  /// 取消历史中遗留的活动批次（标记为 interrupted）。
  Future<int> recoverInterrupted() async {
    final count = await (await _orchestrator).recoverInterrupted();
    await loadHistory();
    return count;
  }
}

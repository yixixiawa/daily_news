import 'package:sqflite/sqflite.dart';

import '../core/log.dart';
import '../models/agent/agent_config.dart';
import '../services/agents/agent_config_service.dart';
import '../services/agents/agent_factory.dart';
import '../services/agents/agent_orchestrator.dart';
import '../services/collectors/collector_interface.dart';
import '../services/database_service.dart';
import '../services/repositories/agent_repository.dart';
import '../services/repositories/task_repository.dart';
import '../services/scheduling/queue_scheduling_bridge.dart';
import '../services/task/task_orchestrator.dart';
import '../services/task/task_queue.dart';

/// 应用级依赖组装（Composition Root，P9.0）
///
/// 唯一负责创建并持有 Database、TaskQueue、TaskExecutor、TaskOrchestrator、
/// QueueSchedulingBridge 与 AgentOrchestrator。页面与 Provider 只通过注入的
/// 实例发出命令，不允许自建第二套队列或绕过队列直接执行业务操作。
class AppDependencies {
  AppDependencies._({
    required this.db,
    required this.orchestrator,
    required this.bridge,
    required this.agentOrchestrator,
    required this.agentRepository,
    required this.queueConfig,
  });

  final Database db;
  final TaskOrchestrator orchestrator;
  final QueueSchedulingBridge bridge;
  final AgentOrchestrator agentOrchestrator;
  final AgentRepository agentRepository;
  final TaskQueueConfig queueConfig;

  /// 应用启动时初始化唯一任务系统；恢复遗留任务失败不阻断启动。
  static Future<AppDependencies> initialize({
    Database? database,
    AgentConfig? agentConfig,
    ContentFetcher? fetcher,
    TaskQueueConfig? queueConfig,
    DateTime Function()? clock,
    bool recoverOnStart = true,
  }) async {
    final resolvedConfig = queueConfig ?? const TaskQueueConfig();
    final db = database ?? await DatabaseService.instance.database;
    final config = agentConfig ?? await _loadAgentConfig();

    final orchestrator = createTaskOrchestrator(
      handlers: const {},
      repository: TaskRepository(db),
      config: resolvedConfig,
      now: clock,
    );
    final agentOrchestrator = createAgentOrchestrator(
      db,
      config: config,
      fetcher: fetcher,
      now: clock,
    );
    final bridge = QueueSchedulingBridge(
      db: db,
      orchestrator: orchestrator,
      fetcher: fetcher,
      clock: clock,
      agentOrchestrator: agentOrchestrator,
    );

    final deps = AppDependencies._(
      db: db,
      orchestrator: orchestrator,
      bridge: bridge,
      agentOrchestrator: agentOrchestrator,
      agentRepository: AgentRepository(db),
      queueConfig: resolvedConfig,
    );

    if (recoverOnStart) {
      await deps.recoverInterrupted();
    }
    AppLog.info(Layers.state, 'AppDependencies·初始化完成');
    return deps;
  }

  static Future<AgentConfig> _loadAgentConfig() async {
    try {
      return await AgentConfigService().load();
    } catch (e, st) {
      AppLog.fail(Layers.state, 'AppDependencies·读取 Agent 配置', e, st);
      return AgentConfig.defaults;
    }
  }

  /// 冷启动恢复遗留任务与中断批次（按任务类型注册的策略执行）。
  Future<void> recoverInterrupted() async {
    try {
      await bridge.recovery.recover();
    } catch (e, st) {
      AppLog.fail(Layers.state, 'AppDependencies·恢复遗留任务', e, st);
    }
    try {
      await agentOrchestrator.recoverInterrupted();
    } catch (e, st) {
      AppLog.fail(Layers.state, 'AppDependencies·恢复中断批次', e, st);
    }
  }

  /// 释放应用级队列内存态与取消信号；在应用退出时调用，不由任何页面 dispose 触发。
  void dispose() {
    orchestrator.queue.clearInMemory();
    orchestrator.queue.dispose();
  }
}

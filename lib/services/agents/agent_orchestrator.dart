import 'package:sqflite/sqflite.dart';

import '../../core/errors/error_classification.dart';
import '../../core/log.dart';
import '../../core/task/task_cancellation.dart';
import '../../models/agent/agent_config.dart';
import '../../models/agent/agent_models.dart';
import '../../models/resource_budget.dart';
import '../../models/search/search_candidate.dart';
import '../collectors/collector_interface.dart';
import '../policies/budget_reservation_service.dart';
import '../repositories/agent_repository.dart';
import '../repositories/budget_repository.dart';
import '../search/candidate_validator.dart';
import '../search/search_provider_registry.dart';
import 'agent_plan_builder.dart';
import 'agent_worker.dart';
import 'result_ingestion_service.dart';

/// 多 Agent 搜索总控（§5.1–§5.8）。
///
/// 模式 A（Search Worker）：拆分子任务 → 有界异步并发调用 SearchProvider →
/// Candidate Validator → SafeContentFetcher 采集真实正文 → raw_articles。
/// 批次共享同一预算快照，Worker 失败不影响其他 Worker（部分成功合法）。
class AgentOrchestrator {
  AgentOrchestrator({
    required this.db,
    required this.repository,
    required this.registry,
    required this.budgetService,
    this.validator = const CandidateValidator(),
    AgentPlanBuilder? planBuilder,
    int? maxConcurrentWorkers,
    Duration? maxBatchDuration,
    ContentFetcher? fetcher,
    DateTime Function()? now,
    AgentConfig? config,
  })  : _config = _normalizeConfig(config),
        planBuilder = planBuilder ??
            AgentPlanBuilder(
              enabledAngles: [
                for (final i in _normalizeConfig(config).enabledAngleIndices)
                  AgentPlanBuilder.defaultAngles[i],
              ],
            ),
        maxConcurrentWorkers =
            maxConcurrentWorkers ?? _normalizeConfig(config).maxConcurrentWorkers,
        maxBatchDuration = maxBatchDuration ??
            Duration(seconds: _normalizeConfig(config).batchTimeoutSeconds),
        ingestion = ResultIngestionService(db: db, fetcher: fetcher),
        _now = now ?? DateTime.now;

  static AgentConfig _normalizeConfig(AgentConfig? config) =>
      (config ?? AgentConfig.defaults).normalize();

  final Database db;
  final AgentRepository repository;
  final SearchProviderRegistry registry;
  final BudgetReservationService budgetService;
  final CandidateValidator validator;
  AgentPlanBuilder planBuilder;
  int maxConcurrentWorkers;
  Duration maxBatchDuration;
  final ResultIngestionService ingestion;
  AgentConfig _config;
  final DateTime Function() _now;

  /// 热更新配置（P9.1）：同一 Orchestrator 实例内生效，不重建实例、不丢失 Token 注册表。
  void reconfigure(AgentConfig next) {
    final normalized = _normalizeConfig(next);
    _config = normalized;
    maxConcurrentWorkers = normalized.maxConcurrentWorkers;
    maxBatchDuration = Duration(seconds: normalized.batchTimeoutSeconds);
    planBuilder = AgentPlanBuilder(
      enabledAngles: [
        for (final i in normalized.enabledAngleIndices)
          AgentPlanBuilder.defaultAngles[i],
      ],
    );
  }

  AgentConfig get config => _config;

  final Map<String, TaskCancellationToken> _tokens = {};

  bool cancel(
    String batchId, {
    TaskCancelReason reason = TaskCancelReason.user,
  }) {
    final token = _tokens[batchId];
    if (token == null) return false;
    token.cancel(reason);
    return true;
  }

  /// 应用重启后把遗留活动批次与 Worker 标记为 interrupted。
  Future<int> recoverInterrupted() async {
    await repository.markInterruptedRuns();
    return repository.markInterruptedBatches();
  }

  Future<AgentBatchResult> run({
    required String query,
    SearchScope scope = const SearchScope(),
    String? taskId,
    String? providerId,
    TaskCancellationToken? externalToken,
    void Function(String batchId)? onBatchCreated,
  }) async {
    final token = externalToken ?? TaskCancellationToken();
    final now = _now().toUtc();
    final budgetSnapshot = await _snapshot(now);
    final maxWorkers = scope.maxWorkers.clamp(1, planBuilder.hardMaxWorkers);
    final maxResults = scope.maxResults.clamp(1, planBuilder.hardMaxResults);
    final effectiveScope = SearchScope(
      categories: scope.categories,
      since: scope.since,
      until: scope.until,
      language: scope.language,
      region: scope.region,
      maxResults: maxResults,
      maxWorkers: maxWorkers,
      qualityThreshold: scope.qualityThreshold,
    );
    final batchId = await repository.createBatch(
      query: query,
      scope: effectiveScope,
      taskId: taskId,
      maxWorkers: maxWorkers,
      budgetSnapshot: budgetSnapshot.toJson(),
    );
    _tokens[batchId] = token;
    onBatchCreated?.call(batchId);

    Future<void> setStatus(AgentBatchStatus status, {String? finishedAt}) =>
        repository.updateBatchStatus(
          batchId,
          status,
          startedAt: now.toIso8601String(),
          finishedAt: finishedAt,
        );

    try {
      await setStatus(AgentBatchStatus.planning);
      final rawPlans = planBuilder.build(query, scope: effectiveScope);
      if (rawPlans.isEmpty) {
        return await _finish(
          batchId,
          AgentBatchStatus.failed,
          error: '搜索主题不能为空',
          finishedAt: now,
        );
      }
      // 多个已启用供应商时按 Worker 轮询分配，兼顾来源多样性与故障隔离；
      // 用户指定 providerId 时所有 Worker 固定使用该供应商（未启用则失败）。
      final available = registry.available;
      final plans = [
        for (var i = 0; i < rawPlans.length; i++)
          rawPlans[i].copyWith(
            providerId: providerId ??
                (available.isEmpty
                    ? null
                    : available[i % available.length].providerId),
          ),
      ];
      token.throwIfCancelled();
      await setStatus(AgentBatchStatus.searching);

      final hardBatchCalls = (maxWorkers * _config.maxRequestsPerWorker <
                  _config.maxCostUnits
              ? maxWorkers * _config.maxRequestsPerWorker
              : _config.maxCostUnits)
          .clamp(1, 25)
          .toDouble();
      final budget = SharedBudgetHandle(
        service: budgetService,
        budgetId: budgetSnapshot.budgetId,
        batchId: batchId,
        snapshot: budgetSnapshot,
        now: now,
        batchHardLimit: hardBatchCalls,
      );
      final worker = AgentWorker(
        registry: registry,
        maxRequestsPerWorker: _config.maxRequestsPerWorker,
      );
      final allCandidates = <SearchCandidate>[];
      final taggedCandidates = <({SearchCandidate candidate, String runId})>[];
      final runs = <AgentTaskRun>[];
      final retryLimit = _config.retryMaxAttempts;
      var cursor = 0;
      final poolSize = maxConcurrentWorkers < plans.length
          ? maxConcurrentWorkers
          : plans.length;

      Future<void> runPlan(AgentTaskPlan plan) async {
        AgentTaskRun? latest;
        for (var attempt = 1; attempt <= retryLimit; attempt++) {
          token.throwIfCancelled();
          final result = await worker.execute(
            batchId: batchId,
            plan: plan,
            attempt: attempt,
            budget: budget,
            token: token,
            now: now,
          );
          latest = result.run;
          await repository.upsertRun(latest);
          if (result.candidates.isNotEmpty) {
            allCandidates.addAll(result.candidates);
            for (final c in result.candidates) {
              taggedCandidates.add((candidate: c, runId: result.run.runId));
            }
          }
          if (result.ok || !result.retryable || attempt == retryLimit) break;
          // 429 / 5xx / 超时使用指数退避；安全拒绝与校验错误不重试。
          await token.delay(Duration(milliseconds: 250 * attempt));
        }
        if (latest != null) runs.add(latest);
      }

      final workers = List.generate(poolSize, (_) async {
        while (true) {
          token.throwIfCancelled();
          final idx = cursor++;
          if (idx >= plans.length) return;
          await runPlan(plans[idx]);
        }
      });
      try {
        await Future.wait(workers);
      } on TaskCancelledSignal {
        // Future.wait 返回意味着所有 Worker Future 均已退出。
        token.confirmStopped();
        await budget.releaseAll();
        return await _finish(
          batchId,
          AgentBatchStatus.cancelled,
          runs: runs,
          error: '任务已取消',
          finishedAt: _now().toUtc(),
        );
      }
      token.throwIfCancelled();
      await budget.releaseAll();

      // 候选校验与安全边界：未验证候选不得触发正文下载。
      final validation = await validator.validate(
        allCandidates,
        now: now,
        maxValid: maxResults,
      );
      final runIdsByCanonical = {
        for (final tagged in taggedCandidates)
          CandidateValidator.canonicalize(tagged.candidate.url): tagged.runId,
      };
      for (final item in validation.valid) {
        await repository.insertCandidate(
          batchId: batchId,
          runId: runIdsByCanonical[item.canonicalUrl] ??
              (runs.isEmpty ? batchId : runs.first.runId),
          validated: item,
          status: CandidateValidationStatus.valid,
        );
      }

      await setStatus(AgentBatchStatus.collecting);
      final collectedIds = await ingestion.ingest(
        batchId: batchId,
        agentRepo: repository,
        candidates: validation.valid,
        token: token,
        maxArticles: maxResults,
      );

      final successful = runs.where((r) => r.status == AgentRunStatus.completed).length;
      final failed = runs
          .where((r) =>
              r.status == AgentRunStatus.failed ||
              r.status == AgentRunStatus.cancelled)
          .length;
      final status = collectedIds.isEmpty && successful == 0
          ? AgentBatchStatus.failed
          : failed > 0 || collectedIds.length < validation.valid.length
          ? AgentBatchStatus.partialSuccess
          : AgentBatchStatus.completed;
      return await _finish(
        batchId,
        status,
        candidates: allCandidates,
        validCandidates: validation.valid.length,
        collectedArticleIds: collectedIds,
        successfulWorkers: successful,
        failedWorkers: failed,
        runs: runs,
        error: failed > 0
            ? runs
                .where((r) => r.errorMessage != null)
                .map((r) => '${r.workerKey}: ${r.errorMessage}')
                .join('；')
            : null,
        finishedAt: _now().toUtc(),
      );
    } on TaskCancelledSignal {
      token.confirmStopped();
      return await _finish(
        batchId,
        AgentBatchStatus.cancelled,
        error: '任务已取消',
        finishedAt: _now().toUtc(),
      );
    } catch (e, st) {
      AppLog.fail(Layers.ai, 'AgentOrchestrator.run', e, st);
      return await _finish(
        batchId,
        AgentBatchStatus.failed,
        error: sanitizeTaskError(e),
        finishedAt: _now().toUtc(),
      );
    } finally {
      _tokens.remove(batchId);
    }
  }

  Future<BudgetSnapshot> _snapshot(DateTime now) async {
    final budgets = BudgetRepository(db);
    final all = await budgets.getAll();
    if (all.isNotEmpty) return all.first.snapshot();
    // 首次使用时落盘默认预算，保证预算预留台账的外键有效。
    final fallback = ResourceBudget(name: '默认 Agent 批次预算');
    await budgets.save(fallback);
    return fallback.snapshot();
  }

  Future<AgentBatchResult> _finish(
    String batchId,
    AgentBatchStatus status, {
    List<SearchCandidate> candidates = const [],
    int validCandidates = 0,
    List<String> collectedArticleIds = const [],
    int successfulWorkers = 0,
    int failedWorkers = 0,
    List<AgentTaskRun> runs = const [],
    String? error,
    required DateTime finishedAt,
  }) async {
    await repository.updateBatchStatus(
      batchId,
      status,
      totalCandidates: candidates.length,
      successfulWorkers: successfulWorkers,
      failedWorkers: failedWorkers,
      finishedAt: finishedAt.toIso8601String(),
    );
    return AgentBatchResult(
      batchId: batchId,
      status: status,
      candidates: candidates,
      validCandidates: validCandidates,
      collectedArticleIds: collectedArticleIds,
      successfulWorkers: successfulWorkers,
      failedWorkers: failedWorkers,
      runs: runs,
      error: error,
    );
  }
}

import '../../core/errors/error_classification.dart';
import '../../core/task/task_cancellation.dart';
import '../../models/agent/agent_models.dart';
import '../../models/search/search_candidate.dart';
import '../policies/budget_reservation_service.dart';
import '../search/search_provider.dart';
import '../search/search_provider_registry.dart';

/// 单个 Worker 的执行结果（纯内存，Worker 不持有数据库连接）。
class WorkerResult {
  const WorkerResult({
    required this.run,
    this.candidates = const [],
    this.errorKind,
    this.errorCode,
  });

  final AgentTaskRun run;
  final List<SearchCandidate> candidates;
  final TaskErrorKind? errorKind;
  final String? errorCode;

  bool get ok => errorKind == null && run.status != AgentRunStatus.failed;
  bool get retryable => errorKind?.retryable ?? false;
}

/// 搜索 Worker（模式 A，§5.2–§5.6）：
/// - 一个明确搜索子任务，调用一个 SearchProvider；
/// - 每次调用通过 [SharedBudgetHandle] 申请共享预算；
/// - 不写 raw_articles、不自行决定批次完成、不自行扩展任务范围。
class AgentWorker {
  AgentWorker({
    required this.registry,
    this.maxRequestsPerWorker = 5,
    this.maxResultsPerWorker = 10,
  });

  final SearchProviderRegistry registry;
  final int maxRequestsPerWorker;
  final int maxResultsPerWorker;

  Future<WorkerResult> execute({
    required String batchId,
    required AgentTaskPlan plan,
    required int attempt,
    required SharedBudgetHandle budget,
    TaskCancellationToken? token,
    DateTime? now,
  }) async {
    token?.throwIfCancelled();
    final started = now ?? DateTime.now().toUtc();
    var run = AgentTaskRun(
      batchId: batchId,
      workerKey: plan.workerKey,
      providerId: plan.providerId,
      query: plan.query,
      status: AgentRunStatus.running,
      attempt: attempt,
      startedAt: started,
    );
    final provider = plan.providerId == null
        ? (registry.available.isEmpty ? null : registry.available.first)
        : registry.get(plan.providerId!);
    if (provider == null) {
      return WorkerResult(
        run: run.copyWithStatus(
          AgentRunStatus.failed,
          errorCode: 'provider_unavailable',
          errorMessage: '未配置可用的搜索服务，请先在设置中启用至少一个搜索服务',
          finishedAt: started,
        ),
        errorKind: TaskErrorKind.providerUnavailable,
        errorCode: 'provider_unavailable',
      );
    }
    run = AgentTaskRun(
      runId: run.runId,
      batchId: batchId,
      workerKey: plan.workerKey,
      providerId: provider.providerId,
      query: plan.query,
      status: AgentRunStatus.running,
      attempt: attempt,
      startedAt: started,
    );

    try {
      // 每次外部调用前申请共享预算；软配额或批次硬上限耗尽即停止。
      final reservation = await budget.reserveWorkerRequest(
        plan.workerKey,
        amount: 1,
        workerSoftQuota: maxRequestsPerWorker.toDouble(),
      );
      if (reservation == null) {
        return WorkerResult(
          run: run.copyWithStatus(
            AgentRunStatus.failed,
            errorCode: TaskErrorKind.budgetExceeded.value,
            errorMessage: '批次预算或单 Worker 调用上限已用尽',
            finishedAt: started,
          ),
          errorKind: TaskErrorKind.budgetExceeded,
          errorCode: TaskErrorKind.budgetExceeded.value,
        );
      }
      await registry.throttle(provider.providerId);
      token?.throwIfCancelled();
      final response = await provider.search(
        SearchQuery(
          query: plan.query,
          limit: plan.resultLimit < maxResultsPerWorker
              ? plan.resultLimit
              : maxResultsPerWorker,
        ),
        token: token,
      );
      // 即使供应商返回失败，已发出的请求也按计费规则转为实际消费。
      await budget.commit(reservation);
      token?.throwIfCancelled();
      if (!response.success) {
        final kind = response.status;
        return WorkerResult(
          run: run.copyWithStatus(
            AgentRunStatus.failed,
            resultCount: 0,
            errorCode: response.errorCode ?? kind.value,
            errorMessage: response.error,
            finishedAt: started,
          ),
          errorKind: kind,
          errorCode: response.errorCode ?? kind.value,
        );
      }
      final candidates = response.candidates
          .take(plan.resultLimit < maxResultsPerWorker
              ? plan.resultLimit
              : maxResultsPerWorker)
          .toList();
      return WorkerResult(
        run: run.copyWithStatus(
          candidates.isEmpty ? AgentRunStatus.partialSuccess : AgentRunStatus.completed,
          resultCount: candidates.length,
          finishedAt: started,
        ),
        candidates: candidates,
      );
    } on TaskCancelledSignal {
      return WorkerResult(
        run: run.copyWithStatus(
          AgentRunStatus.cancelled,
          errorCode: TaskErrorKind.cancelled.value,
          errorMessage: '任务已取消',
          finishedAt: started,
        ),
        errorKind: TaskErrorKind.cancelled,
        errorCode: TaskErrorKind.cancelled.value,
      );
    } catch (e) {
      final kind = classifyTaskError(e);
      return WorkerResult(
        run: run.copyWithStatus(
          AgentRunStatus.failed,
          errorCode: kind.value,
          errorMessage: sanitizeTaskError(e),
          finishedAt: started,
        ),
        errorKind: kind,
        errorCode: kind.value,
      );
    }
  }
}

extension on AgentTaskRun {
  AgentTaskRun copyWithStatus(
    AgentRunStatus status, {
    int? resultCount,
    String? errorCode,
    String? errorMessage,
    DateTime? finishedAt,
  }) =>
      AgentTaskRun(
        runId: runId,
        batchId: batchId,
        workerKey: workerKey,
        providerId: providerId,
        query: query,
        status: status,
        attempt: attempt,
        maxAttempts: maxAttempts,
        resultCount: resultCount ?? this.resultCount,
        errorCode: errorCode,
        errorMessage: errorMessage,
        startedAt: startedAt,
        finishedAt: finishedAt,
        createdAt: createdAt,
      );
}

import '../search/search_candidate.dart';

enum AgentBatchStatus {
  pending('pending'),
  planning('planning'),
  searching('searching'),
  collecting('collecting'),
  editorial('editorial'),
  completed('completed'),
  partialSuccess('partial_success'),
  failed('failed'),
  cancelling('cancelling'),
  cancelled('cancelled'),
  interrupted('interrupted');

  const AgentBatchStatus(this.value);
  final String value;

  bool get isTerminal =>
      this == AgentBatchStatus.completed ||
      this == AgentBatchStatus.partialSuccess ||
      this == AgentBatchStatus.failed ||
      this == AgentBatchStatus.cancelled ||
      this == AgentBatchStatus.interrupted;

  static AgentBatchStatus from(String value) => AgentBatchStatus.values
      .firstWhere((s) => s.value == value, orElse: () => AgentBatchStatus.failed);
}

enum AgentRunStatus {
  pending('pending'),
  queued('queued'),
  running('running'),
  completed('completed'),
  partialSuccess('partial_success'),
  failed('failed'),
  cancelled('cancelled'),
  interrupted('interrupted');

  const AgentRunStatus(this.value);
  final String value;

  static AgentRunStatus from(String value) => AgentRunStatus.values
      .firstWhere((s) => s.value == value, orElse: () => AgentRunStatus.failed);
}

enum CandidateValidationStatus {
  pending('pending'),
  valid('valid'),
  rejected('rejected'),
  collected('collected'),
  failed('failed');

  const CandidateValidationStatus(this.value);
  final String value;

  static CandidateValidationStatus from(String value) =>
      CandidateValidationStatus.values.firstWhere(
        (s) => s.value == value,
        orElse: () => CandidateValidationStatus.pending,
      );
}

/// 用户搜索范围（§5.3 / §7.2 A）。
class SearchScope {
  const SearchScope({
    this.categories = const [],
    this.since,
    this.until,
    this.language,
    this.region,
    this.maxResults = 30,
    this.maxWorkers = 4,
    this.qualityThreshold = 0,
  });

  final List<String> categories;
  final DateTime? since;
  final DateTime? until;
  final String? language;
  final String? region;
  final int maxResults;
  final int maxWorkers;
  final double qualityThreshold;

  Map<String, Object?> toJson() => {
    'categories': categories,
    'since': since?.toUtc().toIso8601String(),
    'until': until?.toUtc().toIso8601String(),
    'language': language,
    'region': region,
    'maxResults': maxResults,
    'maxWorkers': maxWorkers,
    'qualityThreshold': qualityThreshold,
  };
}

/// 一个 Worker 的搜索子任务计划（§5.4）。
class AgentTaskPlan {
  const AgentTaskPlan({
    required this.workerKey,
    required this.query,
    required this.resultLimit,
    this.providerId,
    this.label = '',
  });

  final String workerKey;
  final String query;
  final int resultLimit;
  final String? providerId;
  final String label;

  AgentTaskPlan copyWith({String? providerId}) => AgentTaskPlan(
        workerKey: workerKey,
        query: query,
        resultLimit: resultLimit,
        providerId: providerId ?? this.providerId,
        label: label,
      );
}

/// 批次执行结果，包含 Worker 明细与候选统计。
class AgentBatchResult {
  const AgentBatchResult({
    required this.batchId,
    required this.status,
    this.candidates = const [],
    this.validCandidates = 0,
    this.collectedArticleIds = const [],
    this.successfulWorkers = 0,
    this.failedWorkers = 0,
    this.error,
    this.runs = const [],
  });

  final String batchId;
  final AgentBatchStatus status;
  final List<SearchCandidate> candidates;
  final int validCandidates;
  final List<String> collectedArticleIds;
  final int successfulWorkers;
  final int failedWorkers;
  final String? error;
  final List<AgentTaskRun> runs;
}

/// Worker 一次执行尝试的持久化记录。
class AgentTaskRun {
  AgentTaskRun({
    String? runId,
    required this.batchId,
    required this.workerKey,
    this.providerId,
    required this.query,
    this.status = AgentRunStatus.pending,
    this.attempt = 0,
    this.maxAttempts = 2,
    this.resultCount = 0,
    this.inputTokens = 0,
    this.outputTokens = 0,
    this.estimatedCost = 0,
    this.errorCode,
    this.errorMessage,
    this.startedAt,
    this.finishedAt,
    DateTime? createdAt,
  })  : runId = runId ?? 'arun_${batchId}_${workerKey}_$attempt',
        createdAt = createdAt ?? DateTime.now().toUtc();

  final String runId;
  final String batchId;
  final String workerKey;
  final String? providerId;
  final String query;
  final AgentRunStatus status;
  final int attempt;
  final int maxAttempts;
  final int resultCount;
  final int inputTokens;
  final int outputTokens;
  final double estimatedCost;
  final String? errorCode;
  final String? errorMessage;
  final DateTime? startedAt;
  final DateTime? finishedAt;
  final DateTime createdAt;

  Map<String, Object?> toMap() => {
    'run_id': runId,
    'batch_id': batchId,
    'worker_key': workerKey,
    'provider_id': providerId,
    'query': query,
    'status': status.value,
    'attempt': attempt,
    'max_attempts': maxAttempts,
    'result_count': resultCount,
    'input_tokens': inputTokens,
    'output_tokens': outputTokens,
    'estimated_cost': estimatedCost,
    'error_code': errorCode,
    'error_message': errorMessage,
    'started_at': startedAt?.toUtc().toIso8601String(),
    'finished_at': finishedAt?.toUtc().toIso8601String(),
    'created_at': createdAt.toUtc().toIso8601String(),
  };

  factory AgentTaskRun.fromMap(Map<String, Object?> m) => AgentTaskRun(
    runId: m['run_id'] as String,
    batchId: m['batch_id'] as String,
    workerKey: m['worker_key'] as String,
    providerId: m['provider_id'] as String?,
    query: m['query'] as String,
    status: AgentRunStatus.from(m['status'] as String? ?? ''),
    attempt: (m['attempt'] as num?)?.toInt() ?? 0,
    maxAttempts: (m['max_attempts'] as num?)?.toInt() ?? 2,
    resultCount: (m['result_count'] as num?)?.toInt() ?? 0,
    inputTokens: (m['input_tokens'] as num?)?.toInt() ?? 0,
    outputTokens: (m['output_tokens'] as num?)?.toInt() ?? 0,
    estimatedCost: (m['estimated_cost'] as num?)?.toDouble() ?? 0,
    errorCode: m['error_code'] as String?,
    errorMessage: m['error_message'] as String?,
    startedAt: m['started_at'] == null
        ? null
        : DateTime.parse(m['started_at'] as String).toUtc(),
    finishedAt: m['finished_at'] == null
        ? null
        : DateTime.parse(m['finished_at'] as String).toUtc(),
    createdAt: DateTime.parse(m['created_at'] as String).toUtc(),
  );
}

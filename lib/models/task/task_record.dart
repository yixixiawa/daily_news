import 'dart:convert';

import '../../core/ids.dart';

/// 顶层任务类型（路线图 §2.2）。
enum TaskType {
  sourceCollection('source_collection'),
  subscriptionCollection('subscription_collection'),
  editorialCompile('editorial_compile'),
  agentSearchBatch('agent_search_batch');

  const TaskType(this.value);
  final String value;

  static TaskType from(String value) => TaskType.values.firstWhere(
    (t) => t.value == value,
    orElse: () => TaskType.sourceCollection,
  );
}

/// 受控任务状态（§5.8 状态机 / P9.1 §3.5）。
///
/// `cancel_requested`、`timeout_requested`、`timed_out`、`needs_review` 为 P9.1
/// 内存态细分状态；数据库 CHECK 约束只接受 8 个既有值，落库由
/// [persistenceValue] 映射，不修改历史迁移、旧数据可读。
enum TaskStatus {
  pending('pending'),
  queued('queued'),
  running('running'),
  cancelRequested('cancel_requested'),
  timeoutRequested('timeout_requested'),
  completed('completed'),
  partialSuccess('partial_success'),
  failed('failed'),
  cancelled('cancelled'),
  timedOut('timed_out'),
  interrupted('interrupted'),
  needsReview('needs_review');

  const TaskStatus(this.value);
  final String value;

  /// 落库值：严格兼容 v11 `task_records.status` 的 CHECK 约束。
  String get persistenceValue => switch (this) {
    TaskStatus.cancelRequested => 'running',
    TaskStatus.timeoutRequested => 'running',
    TaskStatus.timedOut => 'failed',
    TaskStatus.needsReview => 'interrupted',
    _ => value,
  };

  bool get isTerminal =>
      this == TaskStatus.completed ||
      this == TaskStatus.partialSuccess ||
      this == TaskStatus.failed ||
      this == TaskStatus.cancelled ||
      this == TaskStatus.timedOut ||
      this == TaskStatus.interrupted ||
      this == TaskStatus.needsReview;

  bool get isActive =>
      this == TaskStatus.queued ||
      this == TaskStatus.running ||
      this == TaskStatus.cancelRequested ||
      this == TaskStatus.timeoutRequested;

  static TaskStatus from(String value) => TaskStatus.values.firstWhere(
    (s) => s.value == value,
    orElse: () => TaskStatus.failed,
  );
}

/// 一次任务提交命令，携带幂等去重键与优先级。
class TaskCommand {
  TaskCommand({
    required this.type,
    String? taskId,
    this.dedupeKey,
    this.priority = 5,
    this.subscriptionId,
    this.sourceId,
    this.payload = const {},
    this.timeout = const Duration(seconds: 120),
    this.maxAttempts = 2,
    DateTime? createdAt,
  })  : taskId = taskId ?? newLocalId('task'),
        createdAt = createdAt ?? DateTime.now().toUtc();

  final String taskId;
  final TaskType type;

  /// 相同去重键的未完成任务不会重复入队（如同一订阅时间槽）。
  final String? dedupeKey;

  /// 数值越小优先级越高。
  final int priority;
  final String? subscriptionId;
  final String? sourceId;
  final Map<String, Object?> payload;
  final Duration timeout;
  final int maxAttempts;
  final DateTime createdAt;

  TaskCommand copyWith({
    String? taskId,
    String? dedupeKey,
    int? priority,
    String? subscriptionId,
    String? sourceId,
    Map<String, Object?>? payload,
    Duration? timeout,
    int? maxAttempts,
  }) => TaskCommand(
    type: type,
    taskId: taskId ?? this.taskId,
    dedupeKey: dedupeKey ?? this.dedupeKey,
    priority: priority ?? this.priority,
    subscriptionId: subscriptionId ?? this.subscriptionId,
    sourceId: sourceId ?? this.sourceId,
    payload: payload ?? this.payload,
    timeout: timeout ?? this.timeout,
    maxAttempts: maxAttempts ?? this.maxAttempts,
    createdAt: createdAt,
  );
}

/// 持久化任务记录。
class TaskRecord {
  TaskRecord({
    required this.taskId,
    required this.type,
    required this.status,
    this.dedupeKey,
    this.priority = 5,
    this.subscriptionId,
    this.sourceId,
    this.attempts = 0,
    this.maxAttempts = 1,
    this.progressLabel = '',
    this.error,
    this.resultSummary = const {},
    this.result,
    this.attemptId,
    this.payload = const {},
    required this.createdAt,
    this.startedAt,
    this.finishedAt,
  });

  final String taskId;
  final TaskType type;
  final TaskStatus status;
  final String? dedupeKey;
  final int priority;
  final String? subscriptionId;
  final String? sourceId;
  final int attempts;
  final int maxAttempts;
  final String progressLabel;
  final String? error;
  final Map<String, Object?> resultSummary;

  /// 本次执行的内存态业务结果（不落库），供提交方直接取回强类型结果。
  final Object? result;

  /// 当前执行尝试 ID（P9.1 §3.6，每次尝试独立，不落库）。
  final String? attemptId;

  /// 原始命令载荷（内存态，用于按类型安全恢复，不落库）。
  final Map<String, Object?> payload;
  final DateTime createdAt;
  final DateTime? startedAt;
  final DateTime? finishedAt;

  factory TaskRecord.fromCommand(TaskCommand command) => TaskRecord(
    taskId: command.taskId,
    type: command.type,
    status: TaskStatus.pending,
    dedupeKey: command.dedupeKey,
    priority: command.priority,
    subscriptionId: command.subscriptionId,
    sourceId: command.sourceId,
    maxAttempts: command.maxAttempts,
    payload: command.payload,
    createdAt: command.createdAt,
  );

  Map<String, Object?> toMap() => {
    'task_id': taskId,
    'task_type': type.value,
    'status': status.persistenceValue,
    'dedupe_key': dedupeKey,
    'priority': priority,
    'subscription_id': subscriptionId,
    'source_id': sourceId,
    'attempts': attempts,
    'max_attempts': maxAttempts,
    'progress_label': progressLabel,
    'error': error,
    'result_summary': _encode(resultSummary),
    'created_at': createdAt.toUtc().toIso8601String(),
    'started_at': startedAt?.toUtc().toIso8601String(),
    'finished_at': finishedAt?.toUtc().toIso8601String(),
  };

  factory TaskRecord.fromMap(Map<String, Object?> map) => TaskRecord(
    taskId: map['task_id'] as String,
    type: TaskType.from(map['task_type'] as String? ?? ''),
    status: TaskStatus.from(map['status'] as String? ?? ''),
    dedupeKey: map['dedupe_key'] as String?,
    priority: (map['priority'] as num?)?.toInt() ?? 5,
    subscriptionId: map['subscription_id'] as String?,
    sourceId: map['source_id'] as String?,
    attempts: (map['attempts'] as num?)?.toInt() ?? 0,
    maxAttempts: (map['max_attempts'] as num?)?.toInt() ?? 1,
    progressLabel: map['progress_label'] as String? ?? '',
    error: map['error'] as String?,
    resultSummary: _decode(map['result_summary']),
    createdAt: DateTime.parse(map['created_at'] as String).toUtc(),
    startedAt: map['started_at'] == null
        ? null
        : DateTime.parse(map['started_at'] as String).toUtc(),
    finishedAt: map['finished_at'] == null
        ? null
        : DateTime.parse(map['finished_at'] as String).toUtc(),
  );

  TaskRecord copyWith({
    TaskStatus? status,
    int? attempts,
    int? maxAttempts,
    String? progressLabel,
    String? error,
    Map<String, Object?>? resultSummary,
    Object? result,
    String? attemptId,
    Map<String, Object?>? payload,
    DateTime? startedAt,
    DateTime? finishedAt,
    bool clearError = false,
  }) => TaskRecord(
    taskId: taskId,
    type: type,
    status: status ?? this.status,
    dedupeKey: dedupeKey,
    priority: priority,
    subscriptionId: subscriptionId,
    sourceId: sourceId,
    attempts: attempts ?? this.attempts,
    maxAttempts: maxAttempts ?? this.maxAttempts,
    progressLabel: progressLabel ?? this.progressLabel,
    error: clearError ? null : (error ?? this.error),
    resultSummary: resultSummary ?? this.resultSummary,
    result: result ?? this.result,
    attemptId: attemptId ?? this.attemptId,
    payload: payload ?? this.payload,
    createdAt: createdAt,
    startedAt: startedAt ?? this.startedAt,
    finishedAt: finishedAt ?? this.finishedAt,
  );
}

/// 给 UI 展示的任务视图状态（不暴露内部队列对象）。
class TaskViewState {
  const TaskViewState({
    required this.taskId,
    required this.type,
    required this.status,
    this.subscriptionId,
    this.sourceId,
    this.progressLabel = '',
    this.error,
    this.attempts = 0,
  });

  final String taskId;
  final TaskType type;
  final TaskStatus status;
  final String? subscriptionId;
  final String? sourceId;
  final String progressLabel;
  final String? error;
  final int attempts;
}

String _encode(Map<String, Object?> value) =>
    value.isEmpty ? '{}' : jsonEncode(value);

Map<String, Object?> _decode(Object? raw) {
  if (raw is Map) return raw.cast<String, Object?>();
  if (raw is! String || raw.isEmpty) return const {};
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) return decoded;
  } catch (_) {
    // 历史脏数据按空摘要处理，不阻断任务读取。
  }
  return const {};
}

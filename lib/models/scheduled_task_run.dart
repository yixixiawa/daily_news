/// 任务触发来源：自动调度、失败重试、手动执行、手动覆盖占位。
enum TaskRunTrigger {
  scheduled('scheduled', '定时'),
  retry('retry', '重试'),
  manual('manual', '手动'),
  manualOverride('manual_override', '手动覆盖');

  const TaskRunTrigger(this.value, this.label);
  final String value;
  final String label;

  static TaskRunTrigger from(String? value) => switch (value) {
    'retry' => TaskRunTrigger.retry,
    'manual' => TaskRunTrigger.manual,
    'manual_override' => TaskRunTrigger.manualOverride,
    _ => TaskRunTrigger.scheduled,
  };
}

/// 调度任务执行状态。
enum TaskRunStatus {
  running('running', '运行中'),
  completed('completed', '已完成'),
  partialSuccess('partial_success', '部分成功'),
  failed('failed', '失败'),
  cancelled('cancelled', '已取消'),
  budgetExceeded('budget_exceeded', '预算用尽'),
  retryPending('retry_pending', '等待重试'),
  skipped('skipped', '已跳过');

  const TaskRunStatus(this.value, this.label);
  final String value;
  final String label;

  static TaskRunStatus from(String? value) => switch (value) {
    'completed' => TaskRunStatus.completed,
    'partial_success' => TaskRunStatus.partialSuccess,
    'failed' => TaskRunStatus.failed,
    'cancelled' => TaskRunStatus.cancelled,
    'budget_exceeded' => TaskRunStatus.budgetExceeded,
    'retry_pending' => TaskRunStatus.retryPending,
    'skipped' => TaskRunStatus.skipped,
    _ => TaskRunStatus.running,
  };

  /// 是否属于最终状态（不会继续自动重试）。
  bool get isFinal =>
      this != TaskRunStatus.running && this != TaskRunStatus.retryPending;
}

/// 一次调度/手动任务执行记录。
class ScheduledTaskRun {
  const ScheduledTaskRun({
    required this.runId,
    required this.subscriptionId,
    required this.trigger,
    required this.scheduledSlot,
    required this.status,
    required this.startedAt,
    this.scheduleId,
    this.sourceId,
    this.attempts = 1,
    this.maxAttempts = 2,
    this.finishedAt,
    this.nextRetryAt,
    this.error,
    this.articlesInserted = 0,
    this.articlesUpdated = 0,
    this.articlesFiltered = 0,
    this.requestsMade = 0,
  });

  final String runId;
  final String? scheduleId;
  final String subscriptionId;
  final String? sourceId;
  final TaskRunTrigger trigger;
  final String scheduledSlot;
  final TaskRunStatus status;
  final int attempts;
  final int maxAttempts;
  final DateTime startedAt;
  final DateTime? finishedAt;
  final DateTime? nextRetryAt;
  final String? error;
  final int articlesInserted;
  final int articlesUpdated;
  final int articlesFiltered;
  final int requestsMade;

  bool get isManual =>
      trigger == TaskRunTrigger.manual ||
      trigger == TaskRunTrigger.manualOverride;

  Map<String, Object?> toMap() => {
    'run_id': runId,
    'schedule_id': scheduleId,
    'subscription_id': subscriptionId,
    'source_id': sourceId,
    'trigger': trigger.value,
    'scheduled_slot': scheduledSlot,
    'status': status.value,
    'attempts': attempts,
    'max_attempts': maxAttempts,
    'started_at': startedAt.toUtc().toIso8601String(),
    'finished_at': finishedAt?.toUtc().toIso8601String(),
    'next_retry_at': nextRetryAt?.toUtc().toIso8601String(),
    'error': error,
    'articles_inserted': articlesInserted,
    'articles_updated': articlesUpdated,
    'articles_filtered': articlesFiltered,
    'requests_made': requestsMade,
  };

  factory ScheduledTaskRun.fromMap(Map<String, Object?> map) =>
      ScheduledTaskRun(
        runId: map['run_id'] as String,
        scheduleId: map['schedule_id'] as String?,
        subscriptionId: map['subscription_id'] as String,
        sourceId: map['source_id'] as String?,
        trigger: TaskRunTrigger.from(map['trigger'] as String?),
        scheduledSlot: map['scheduled_slot'] as String? ?? '',
        status: TaskRunStatus.from(map['status'] as String?),
        attempts: map['attempts'] as int? ?? 1,
        maxAttempts: map['max_attempts'] as int? ?? 2,
        startedAt: DateTime.parse(map['started_at'] as String),
        finishedAt: map['finished_at'] == null
            ? null
            : DateTime.parse(map['finished_at'] as String),
        nextRetryAt: map['next_retry_at'] == null
            ? null
            : DateTime.parse(map['next_retry_at'] as String),
        error: map['error'] as String?,
        articlesInserted: map['articles_inserted'] as int? ?? 0,
        articlesUpdated: map['articles_updated'] as int? ?? 0,
        articlesFiltered: map['articles_filtered'] as int? ?? 0,
        requestsMade: map['requests_made'] as int? ?? 0,
      );
}

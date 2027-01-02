import 'dart:convert';

import '../core/ids.dart';

/// 编译运行状态（与采集任务状态统一枚举保持一致，另加 rejected 表示输出被校验拒绝）
enum EditorialRunStatus {
  pending,
  running,
  completed,
  failed,
  rejected,
  budgetExceeded,
  cancelled;

  String get value => switch (this) {
    EditorialRunStatus.budgetExceeded => 'budget_exceeded',
    _ => name,
  };

  String get label => switch (this) {
    EditorialRunStatus.pending => '等待中',
    EditorialRunStatus.running => '编译中',
    EditorialRunStatus.completed => '已完成',
    EditorialRunStatus.failed => '失败',
    EditorialRunStatus.rejected => '输出被拒绝',
    EditorialRunStatus.budgetExceeded => '预算超限',
    EditorialRunStatus.cancelled => '已取消',
  };

  static EditorialRunStatus from(String? value) => switch (value) {
    'pending' => EditorialRunStatus.pending,
    'running' => EditorialRunStatus.running,
    'completed' => EditorialRunStatus.completed,
    'rejected' => EditorialRunStatus.rejected,
    'budget_exceeded' => EditorialRunStatus.budgetExceeded,
    'cancelled' => EditorialRunStatus.cancelled,
    _ => EditorialRunStatus.failed,
  };
}

/// 一次 AI 编译的运行记录：保存输入指纹、模型、模板版本、Token 消耗、
/// 逐条来源追溯与拒绝原因，保证日报结果可回溯，而不是只有一份成品文本。
class EditorialRun {
  EditorialRun({
    String? runId,
    this.subscriptionId,
    this.taskId,
    this.inputArticleIds = const [],
    this.estimatedCost = 0,
    this.errorCode,
    required this.templateId,
    this.model = '',
    this.cacheKey = '',
    this.status = EditorialRunStatus.pending,
    this.articleFingerprint = '',
    this.promptVersion = '',
    this.inputTokens = 0,
    this.outputTokens = 0,
    this.articleCount = 0,
    this.outputCount = 0,
    this.rejectedCount = 0,
    this.error,
    this.warnings = const [],
    this.itemTrace = const [],
    this.reportId,
    this.reportDate,
    DateTime? createdAt,
    this.finishedAt,
  }) : runId = runId ?? newLocalId('run'),
       createdAt = createdAt ?? DateTime.now().toUtc();

  final String runId;
  final String? subscriptionId;

  /// P3.1 统一任务队列的 task_id（v11 追加，历史记录为 null）
  final String? taskId;

  /// 本次编译的输入文章 ID 快照（v11 追加）
  final List<String> inputArticleIds;
  final double estimatedCost;
  final String? errorCode;
  final String templateId;
  final String model;
  final String cacheKey;
  final EditorialRunStatus status;
  final String articleFingerprint;
  final String promptVersion;
  final int inputTokens;
  final int outputTokens;
  final int articleCount;
  final int outputCount;
  final int rejectedCount;
  final String? error;
  final List<String> warnings;

  /// 每条通过校验内容的来源追溯（article_ids / source_urls / claim_type 等）
  final List<Map<String, Object?>> itemTrace;
  final int? reportId;
  final String? reportDate;
  final DateTime createdAt;
  final DateTime? finishedAt;

  EditorialRun copyWith({
    EditorialRunStatus? status,
    String? taskId,
    List<String>? inputArticleIds,
    double? estimatedCost,
    String? errorCode,
    bool clearErrorCode = false,
    String? model,
    String? cacheKey,
    String? articleFingerprint,
    String? promptVersion,
    int? inputTokens,
    int? outputTokens,
    int? articleCount,
    int? outputCount,
    int? rejectedCount,
    String? error,
    bool clearError = false,
    List<String>? warnings,
    List<Map<String, Object?>>? itemTrace,
    int? reportId,
    String? reportDate,
    DateTime? finishedAt,
  }) => EditorialRun(
    runId: runId,
    subscriptionId: subscriptionId,
    taskId: taskId ?? this.taskId,
    inputArticleIds: inputArticleIds ?? this.inputArticleIds,
    estimatedCost: estimatedCost ?? this.estimatedCost,
    errorCode: clearErrorCode ? null : (errorCode ?? this.errorCode),
    templateId: templateId,
    model: model ?? this.model,
    cacheKey: cacheKey ?? this.cacheKey,
    status: status ?? this.status,
    articleFingerprint: articleFingerprint ?? this.articleFingerprint,
    promptVersion: promptVersion ?? this.promptVersion,
    inputTokens: inputTokens ?? this.inputTokens,
    outputTokens: outputTokens ?? this.outputTokens,
    articleCount: articleCount ?? this.articleCount,
    outputCount: outputCount ?? this.outputCount,
    rejectedCount: rejectedCount ?? this.rejectedCount,
    error: clearError ? null : (error ?? this.error),
    warnings: warnings ?? this.warnings,
    itemTrace: itemTrace ?? this.itemTrace,
    reportId: reportId ?? this.reportId,
    reportDate: reportDate ?? this.reportDate,
    createdAt: createdAt,
    finishedAt: finishedAt ?? this.finishedAt,
  );

  Map<String, Object?> toMap() => {
    'run_id': runId,
    'subscription_id': subscriptionId,
    'task_id': taskId,
    'input_article_ids_json': jsonEncode(inputArticleIds),
    'estimated_cost': estimatedCost,
    'error_code': errorCode,
    'template_id': templateId,
    'model': model,
    'cache_key': cacheKey,
    'status': status.value,
    'article_fingerprint': articleFingerprint,
    'prompt_version': promptVersion,
    'input_tokens': inputTokens,
    'output_tokens': outputTokens,
    'article_count': articleCount,
    'output_count': outputCount,
    'rejected_count': rejectedCount,
    'error': error,
    'warnings': jsonEncode(warnings),
    'item_trace': jsonEncode(itemTrace),
    'report_id': reportId,
    'report_date': reportDate,
    'created_at': createdAt.toIso8601String(),
    'finished_at': finishedAt?.toIso8601String(),
  };

  factory EditorialRun.fromMap(Map<String, Object?> map) => EditorialRun(
    runId: map['run_id'] as String,
    subscriptionId: map['subscription_id'] as String?,
    taskId: map['task_id'] as String?,
    inputArticleIds: _decodeStringList(map['input_article_ids_json']),
    estimatedCost: (map['estimated_cost'] as num?)?.toDouble() ?? 0,
    errorCode: map['error_code'] as String?,
    templateId: map['template_id'] as String? ?? '',
    model: map['model'] as String? ?? '',
    cacheKey: map['cache_key'] as String? ?? '',
    status: EditorialRunStatus.from(map['status'] as String?),
    articleFingerprint: map['article_fingerprint'] as String? ?? '',
    promptVersion: map['prompt_version'] as String? ?? '',
    inputTokens: map['input_tokens'] as int? ?? 0,
    outputTokens: map['output_tokens'] as int? ?? 0,
    articleCount: map['article_count'] as int? ?? 0,
    outputCount: map['output_count'] as int? ?? 0,
    rejectedCount: map['rejected_count'] as int? ?? 0,
    error: map['error'] as String?,
    warnings: _decodeStringList(map['warnings']),
    itemTrace: _decodeTrace(map['item_trace']),
    reportId: map['report_id'] as int?,
    reportDate: map['report_date'] as String?,
    createdAt:
        DateTime.tryParse(map['created_at'] as String? ?? '')?.toUtc() ??
        DateTime.fromMillisecondsSinceEpoch(0),
    finishedAt: DateTime.tryParse(map['finished_at'] as String? ?? '')?.toUtc(),
  );

  static List<String> _decodeStringList(Object? raw) {
    if (raw is! String || raw.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return [for (final item in decoded) item.toString()];
      }
    } on FormatException {
      // 忽略损坏的历史记录字段
    }
    return const [];
  }

  static List<Map<String, Object?>> _decodeTrace(Object? raw) {
    if (raw is! String || raw.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return [
          for (final item in decoded)
            if (item is Map) Map<String, Object?>.from(item),
        ];
      }
    } on FormatException {
      // 忽略损坏的历史追溯字段
    }
    return const [];
  }
}

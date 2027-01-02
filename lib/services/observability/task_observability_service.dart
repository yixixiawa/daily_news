import 'package:sqflite/sqflite.dart';

import '../../core/ids.dart';
import '../../core/task/task_cancellation.dart';

/// 运行可观测性快照（§7.2 E）：批次/Worker 状态、API/LLM 调用、Token、
/// 下载量、采集量、去重数、分类失败数、费用估算、阶段耗时与可重试错误。
class ObservabilitySnapshot {
  const ObservabilitySnapshot({
    this.batchStatusCounts = const {},
    this.workerStatusCounts = const {},
    this.searchRequests = 0,
    this.aiCalls = 0,
    this.aiInputTokens = 0,
    this.aiOutputTokens = 0,
    this.cost = 0,
    this.collectedArticles = 0,
    this.rejectedCandidates = 0,
    this.dedupeCount = 0,
    this.classificationFailures = 0,
    this.downloadBytes = 0,
    this.avgBatchDurationMs = 0,
    this.recentRetryableErrors = const [],
    this.stageMetrics = const [],
  });

  final Map<String, int> batchStatusCounts;
  final Map<String, int> workerStatusCounts;
  final int searchRequests;
  final int aiCalls;
  final int aiInputTokens;
  final int aiOutputTokens;
  final double cost;
  final int collectedArticles;
  final int rejectedCandidates;
  final int dedupeCount;
  final int classificationFailures;
  final int downloadBytes;
  final double avgBatchDurationMs;
  final List<String> recentRetryableErrors;
  final List<Map<String, Object?>> stageMetrics;
}

/// 可观测性服务：只读取现有事实表与 [task_metrics]，不改写业务数据。
class TaskObservabilityService {
  TaskObservabilityService(this._db);

  final Database _db;

  Future<ObservabilitySnapshot> collect() async {
    final batchRows = await _db.rawQuery(
        'SELECT status, finished_at, started_at FROM agent_task_batches');
    final batchCounts = <String, int>{};
    var durationSum = 0.0;
    var durationCount = 0;
    for (final row in batchRows) {
      final status = row['status'] as String? ?? 'unknown';
      batchCounts[status] = (batchCounts[status] ?? 0) + 1;
      if (row['started_at'] != null && row['finished_at'] != null) {
        final start = DateTime.parse(row['started_at'] as String);
        final end = DateTime.parse(row['finished_at'] as String);
        durationSum += end.difference(start).inMilliseconds;
        durationCount++;
      }
    }

    final runRows = await _db.rawQuery(
        'SELECT status, result_count, error_code, error_message FROM agent_task_runs');
    final workerCounts = <String, int>{};
    var searchRequests = 0;
    final retryableErrors = <String>[];
    for (final row in runRows) {
      final status = row['status'] as String? ?? 'unknown';
      workerCounts[status] = (workerCounts[status] ?? 0) + 1;
      searchRequests++;
      final code = row['error_code'] as String?;
      if (code != null && _isRetryable(code)) {
        final message = row['error_message'] ?? code;
        retryableErrors.add('$code: $message');
      }
    }

    final usage = await _db.rawQuery('''
      SELECT SUM(articles_collected) AS articles,
             SUM(requests_made) AS requests,
             SUM(ai_calls) AS ai_calls,
             SUM(ai_input_tokens) AS input_tokens,
             SUM(ai_output_tokens) AS output_tokens,
             SUM(cost) AS cost
      FROM budget_daily_usage''');
    final usageRow = usage.first;
    final metrics = await _db.rawQuery('''
      SELECT SUM(download_bytes) AS download_bytes,
             SUM(dedupe_count) AS dedupe_count,
             SUM(classification_failures) AS classification_failures,
             SUM(search_requests) AS metric_requests
      FROM task_metrics''');
    final metricRow = metrics.first;
    final rejected = await _db.rawQuery(
        "SELECT COUNT(*) AS c FROM agent_search_results WHERE validation_status = 'rejected'");
    final articleCount = await _db.rawQuery('SELECT COUNT(*) AS c FROM raw_articles');
    final stageRows = await _db.query('task_metrics',
        orderBy: 'created_at DESC', limit: 20);

    return ObservabilitySnapshot(
      batchStatusCounts: batchCounts,
      workerStatusCounts: workerCounts,
      searchRequests: searchRequests +
          ((metricRow['metric_requests'] as num?)?.toInt() ?? 0),
      aiCalls: (usageRow['ai_calls'] as num?)?.toInt() ?? 0,
      aiInputTokens: (usageRow['input_tokens'] as num?)?.toInt() ?? 0,
      aiOutputTokens: (usageRow['output_tokens'] as num?)?.toInt() ?? 0,
      cost: (usageRow['cost'] as num?)?.toDouble() ?? 0,
      collectedArticles: (articleCount.first['c'] as num?)?.toInt() ?? 0,
      rejectedCandidates: (rejected.first['c'] as num?)?.toInt() ?? 0,
      dedupeCount: (metricRow['dedupe_count'] as num?)?.toInt() ?? 0,
      classificationFailures:
          (metricRow['classification_failures'] as num?)?.toInt() ?? 0,
      downloadBytes: (metricRow['download_bytes'] as num?)?.toInt() ?? 0,
      avgBatchDurationMs:
          durationCount == 0 ? 0 : double.parse((durationSum / durationCount).toStringAsFixed(1)),
      recentRetryableErrors: retryableErrors.take(10).toList(),
      stageMetrics: stageRows,
    );
  }

  /// 记录阶段指标（供采集、去重、分类与编辑流水线写入）。
  Future<void> recordStage({
    required String stage,
    String? batchId,
    int durationMs = 0,
    int downloadBytes = 0,
    int searchRequests = 0,
    int dedupeCount = 0,
    int classificationFailures = 0,
    DateTime? now,
    TaskCancellationToken? token,
  }) async {
    token?.throwIfCancelled();
    await _db.insert('task_metrics', {
      'metric_id': newLocalId('metric'),
      'batch_id': batchId,
      'stage': stage,
      'duration_ms': durationMs,
      'download_bytes': downloadBytes,
      'search_requests': searchRequests,
      'dedupe_count': dedupeCount,
      'classification_failures': classificationFailures,
      'created_at': (now ?? DateTime.now().toUtc()).toIso8601String(),
    });
  }

  Future<int> purgeOldMetrics(DateTime cutoff) => _db.delete(
        'task_metrics',
        where: 'created_at < ?',
        whereArgs: [cutoff.toUtc().toIso8601String()],
      );

  static bool _isRetryable(String code) => switch (code) {
        'rate_limited' ||
        'provider_unavailable' ||
        'timeout' ||
        'network_error' =>
          true,
        _ => false,
      };
}

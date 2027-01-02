import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../../core/ids.dart';
import '../../models/agent/agent_models.dart';
import '../search/candidate_validator.dart';

/// Agent 搜索批次、Worker 尝试与候选结果 Repository（§5.7）。
///
/// 幂等策略：结果写入使用 `(batch_id, provider_id, canonical_url)` 唯一索引 +
/// `INSERT OR IGNORE`，重复执行不产生重复候选；未验证候选不得标记 collected。
class AgentRepository {
  AgentRepository(this._db);

  final Database _db;

  Future<String> createBatch({
    required String query,
    required SearchScope scope,
    String? taskId,
    int maxWorkers = 5,
    Map<String, Object?> budgetSnapshot = const {},
  }) async {
    final batchId = newLocalId('batch');
    await _db.insert('agent_task_batches', {
      'batch_id': batchId,
      'task_id': taskId,
      'query': query,
      'search_scope_json': jsonEncode(scope.toJson()),
      'status': AgentBatchStatus.pending.value,
      'max_results': scope.maxResults,
      'max_workers': maxWorkers,
      'budget_snapshot_json': jsonEncode(budgetSnapshot),
      'created_at': DateTime.now().toUtc().toIso8601String(),
    });
    return batchId;
  }

  Future<void> updateBatchStatus(
    String batchId,
    AgentBatchStatus status, {
    int? totalCandidates,
    int? successfulWorkers,
    int? failedWorkers,
    String? startedAt,
    String? finishedAt,
  }) async {
    final map = <String, Object?>{'status': status.value};
    if (totalCandidates != null) map['total_candidates'] = totalCandidates;
    if (successfulWorkers != null) map['successful_workers'] = successfulWorkers;
    if (failedWorkers != null) map['failed_workers'] = failedWorkers;
    if (startedAt != null) map['started_at'] = startedAt;
    if (finishedAt != null) map['finished_at'] = finishedAt;
    await _db.update(
      'agent_task_batches',
      map,
      where: 'batch_id = ?',
      whereArgs: [batchId],
    );
  }

  Future<Map<String, Object?>?> getBatch(String batchId) async {
    final rows = await _db.query(
      'agent_task_batches',
      where: 'batch_id = ?',
      whereArgs: [batchId],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first;
  }

  /// 分页查询批次历史（任务中心，§7.4）。
  Future<List<Map<String, Object?>>> listBatches({
    int limit = 30,
    int offset = 0,
    AgentBatchStatus? status,
  }) async =>
      _db.query(
        'agent_task_batches',
        where: status == null ? null : 'status = ?',
        whereArgs: status == null ? null : [status.value],
        orderBy: 'created_at DESC',
        limit: limit,
        offset: offset,
      );

  Future<void> upsertRun(AgentTaskRun run) async {
    await _db.insert(
      'agent_task_runs',
      run.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<AgentTaskRun>> listRuns(String batchId) async {
    final rows = await _db.query(
      'agent_task_runs',
      where: 'batch_id = ?',
      whereArgs: [batchId],
      orderBy: 'created_at ASC, attempt ASC',
    );
    return rows.map(AgentTaskRun.fromMap).toList();
  }

  /// 幂等写入一条搜索候选；返回 true 表示新写入，false 表示已存在。
  Future<bool> insertCandidate({
    required String batchId,
    required String runId,
    required ValidatedCandidate validated,
    CandidateValidationStatus status = CandidateValidationStatus.pending,
  }) async {
    final c = validated.candidate;
    final inserted = await _db.insert(
      'agent_search_results',
      {
        'result_id': candidateResultId(),
        'batch_id': batchId,
        'run_id': runId,
        'provider_id': c.providerId,
        'query': c.query,
        'title': c.title,
        'url': c.url,
        'canonical_url': validated.canonicalUrl,
        'snippet': c.snippet,
        'published_at': c.publishedAt?.toUtc().toIso8601String(),
        'rank': c.rank,
        'validation_status': status.value,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
    return inserted > 0;
  }

  Future<void> markCandidateStatus(
    String resultId,
    CandidateValidationStatus status, {
    String? articleId,
  }) async {
    await _db.update(
      'agent_search_results',
      {
        'validation_status': status.value,
        'article_id': ?articleId,
      },
      where: 'result_id = ?',
      whereArgs: [resultId],
    );
  }

  Future<List<Map<String, Object?>>> listCandidates(
    String batchId, {
    CandidateValidationStatus? status,
  }) async =>
      _db.query(
        'agent_search_results',
        where: status == null ? 'batch_id = ?' : 'batch_id = ? AND validation_status = ?',
        whereArgs: status == null ? [batchId] : [batchId, status.value],
        orderBy: 'rank ASC, created_at ASC',
      );

  /// 应用重启后遗留的活动批次标记 interrupted（可安全重试）。
  Future<int> markInterruptedBatches() async => _db.rawUpdate(
    '''
    UPDATE agent_task_batches
    SET status = 'interrupted', finished_at = ?
    WHERE status IN ('pending','planning','searching','collecting','editorial','cancelling')''',
    [DateTime.now().toUtc().toIso8601String()],
  );

  Future<int> markInterruptedRuns() async => _db.rawUpdate(
    "UPDATE agent_task_runs SET status = 'interrupted', finished_at = ? "
    "WHERE status IN ('pending','queued','running')",
    [DateTime.now().toUtc().toIso8601String()],
  );

  /// 清理过期候选，不影响已采集文章（§7.2 F）。
  Future<int> purgeOldCandidates(DateTime cutoff) => _db.delete(
    'agent_search_results',
    where: 'created_at < ? AND article_id IS NOT NULL',
    whereArgs: [cutoff.toUtc().toIso8601String()],
  );
}

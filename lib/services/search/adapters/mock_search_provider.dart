import '../../../core/errors/error_classification.dart';
import '../../../core/ids.dart';
import '../../../core/task/task_cancellation.dart';
import '../../../models/search/search_candidate.dart';
import '../search_provider.dart';

/// 仅用于单元测试与离线 Contract 测试的确定性适配器。
///
/// 生产注册表中默认不启用；绝不把 Mock 结果冒充真实搜索或真实采集（§11.7）。
class MockSearchProvider extends SearchProvider {
  MockSearchProvider({
    this.providerId = 'mock_provider',
    this.displayName = '测试搜索适配器',
    this.results = const [],
    this.failWith,
    this.latency = Duration.zero,
  });

  @override
  final String providerId;
  @override
  final String displayName;
  final List<SearchCandidate> results;
  final Object? failWith;
  final Duration latency;

  @override
  bool get requiresApiKey => false;

  @override
  Future<SearchProviderResponse> search(
    SearchQuery query, {
    TaskCancellationToken? token,
  }) async {
    token?.throwIfCancelled();
    final started = DateTime.now().toUtc();
    final requestId = newLocalId('mock_req');
    if (latency > Duration.zero) {
      await token?.delay(latency);
    }
    if (failWith != null) {
      return SearchProviderResponse(
        providerId: providerId,
        requestId: requestId,
        searchedAt: started,
        duration: DateTime.now().toUtc().difference(started),
        success: false,
        status: classifyMockError(failWith!),
        errorCode: classifyMockError(failWith!).value,
        error: '$failWith',
      );
    }
    final matched = [
      for (final c in results)
        if (c.query == query.query || c.query.isEmpty) c,
    ];
    final candidates = matched.isEmpty ? results : matched;
    return SearchProviderResponse(
      providerId: providerId,
      requestId: requestId,
      searchedAt: started,
      duration: DateTime.now().toUtc().difference(started),
      success: true,
      candidates: [
        for (var i = 0; i < candidates.length && i < query.limit; i++)
          candidates[i].copyWith(rank: i + 1),
      ],
    );
  }

  static TaskErrorKind classifyMockError(Object e) {
    final text = e.toString();
    if (text.contains('429')) return TaskErrorKind.rateLimited;
    if (text.contains('503') || text.contains('502')) {
      return TaskErrorKind.providerUnavailable;
    }
    if (text.contains('timeout')) return TaskErrorKind.timeout;
    if (text.contains('security')) return TaskErrorKind.securityBlocked;
    return TaskErrorKind.networkError;
  }
}

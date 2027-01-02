import '../../core/errors/error_classification.dart';
import '../../core/task/task_cancellation.dart';
import '../../models/search/search_candidate.dart';

/// 一次搜索请求参数。
class SearchQuery {
  const SearchQuery({
    required this.query,
    this.since,
    this.until,
    this.limit = 10,
    this.language,
    this.region,
    this.safeSearch = true,
  });

  final String query;
  final DateTime? since;
  final DateTime? until;
  final int limit;
  final String? language;
  final String? region;
  final bool safeSearch;
}

/// 搜索服务标准化响应（含可观测元数据）。
class SearchProviderResponse {
  const SearchProviderResponse({
    required this.providerId,
    required this.requestId,
    required this.searchedAt,
    required this.duration,
    required this.success,
    this.status = TaskErrorKind.unknownError,
    this.candidates = const [],
    this.errorCode,
    this.error,
  });

  final String providerId;
  final String requestId;
  final DateTime searchedAt;
  final Duration duration;
  final bool success;
  final TaskErrorKind status;
  final List<SearchCandidate> candidates;
  final String? errorCode;
  final String? error;
}

/// 搜索服务适配器统一接口（§5.3）。
///
/// 只负责搜索发现与结果标准化：不抓正文、不写文章表、不绕过统一安全策略。
abstract class SearchProvider {
  String get providerId;
  String get displayName;

  /// 是否需要用户 API Key；公开 RSS 类适配器返回 false。
  bool get requiresApiKey => false;

  /// 服务能力与限额声明。
  int get maxResultsPerRequest => 20;
  bool get supportsTimeRange => false;

  Future<SearchProviderResponse> search(
    SearchQuery query, {
    TaskCancellationToken? token,
  });
}

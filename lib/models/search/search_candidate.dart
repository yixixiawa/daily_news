/// 标准化搜索候选（§5.5）：Agent 只允许输出这些结构化字段。
///
/// 不得信任候选中关于「URL 已安全」「正文已核实」或「发布时间准确」的声明；
/// 所有 URL 必须经 Candidate Validator，正文必须由 SafeContentFetcher 获取。
class SearchCandidate {
  const SearchCandidate({
    required this.title,
    required this.url,
    this.snippet = '',
    this.publishedAt,
    required this.providerId,
    required this.query,
    this.rank,
    this.language,
    this.requestId,
    this.searchedAt,
  });

  final String title;
  final String url;
  final String snippet;
  final DateTime? publishedAt;
  final String providerId;
  final String query;
  final int? rank;
  final String? language;
  final String? requestId;
  final DateTime? searchedAt;

  SearchCandidate copyWith({
    String? title,
    String? url,
    String? snippet,
    DateTime? publishedAt,
    int? rank,
  }) => SearchCandidate(
    title: title ?? this.title,
    url: url ?? this.url,
    snippet: snippet ?? this.snippet,
    publishedAt: publishedAt ?? this.publishedAt,
    providerId: providerId,
    query: query,
    rank: rank ?? this.rank,
    language: language,
    requestId: requestId,
    searchedAt: searchedAt,
  );
}

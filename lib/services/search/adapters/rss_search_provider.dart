import 'dart:async';

import 'package:dio/dio.dart';
import 'package:xml/xml.dart' as xml;

import '../../../core/errors/error_classification.dart';
import '../../../core/ids.dart';
import '../../../core/log.dart';
import '../../../core/task/dio_cancellation.dart';
import '../../../core/task/task_cancellation.dart';
import '../../../models/search/search_candidate.dart';
import '../../security/secure_http_client.dart';
import '../../security/url_security_policy.dart';
import '../search_provider.dart';

/// 基于公开新闻 RSS 的真实搜索适配器（无需 API Key，使用统一安全客户端）。
///
/// 只返回标准化候选；候选 URL 仍须经过 Candidate Validator 与安全正文采集。
class RssSearchProvider extends SearchProvider {
  RssSearchProvider({
    required this.providerId,
    required this.displayName,
    required this.endpoint,
    this.queryParam = 'q',
    this.extraParams = const {},
    this.policy = const UrlSecurityPolicy(),
    Dio? dio,
  }) : _dio = dio ?? SecureHttpClient.createDio(policy: policy);

  @override
  final String providerId;
  @override
  final String displayName;

  /// 搜索服务端点（必须为 HTTPS 公网地址，受统一安全策略约束）。
  final Uri endpoint;
  final String queryParam;
  final Map<String, String> extraParams;
  final UrlSecurityPolicy policy;
  final Dio _dio;

  @override
  bool get requiresApiKey => false;

  @override
  int get maxResultsPerRequest => 20;

  /// 构造带查询参数的请求 URL；所有查询值都做 URI 编码。
  Uri buildUri(SearchQuery q) {
    final params = <String, String>{
      ...extraParams,
      queryParam: q.query.trim(),
    };
    return endpoint.replace(
      queryParameters: {...endpoint.queryParameters, ...params},
    );
  }

  @override
  Future<SearchProviderResponse> search(
    SearchQuery query, {
    TaskCancellationToken? token,
  }) async {
    token?.throwIfCancelled();
    final requestId = newLocalId('req');
    final started = DateTime.now().toUtc();
    final uri = buildUri(query);
    final cancellation = token == null ? null : DioCancellationHandle(token);
    try {
      // 请求端也走统一安全策略：先结构 + DNS/IP 校验，禁用自动重定向逐跳校验。
      await policy.validate(uri.toString());
      token?.throwIfCancelled();
      final response = await _dio
          .get<String>(
            uri.toString(),
            cancelToken: cancellation?.cancelToken,
            options: Options(
              responseType: ResponseType.plain,
              followRedirects: false,
              receiveTimeout: const Duration(seconds: 12),
              sendTimeout: const Duration(seconds: 8),
              connectTimeout: const Duration(seconds: 8),
            ),
          )
          .timeout(const Duration(seconds: 15));
      token?.throwIfCancelled();
      final status = response.statusCode ?? 0;
      if (status >= 400) {
        final kind = status == 429
            ? TaskErrorKind.rateLimited
            : status >= 500
            ? TaskErrorKind.providerUnavailable
            : TaskErrorKind.validationError;
        return SearchProviderResponse(
          providerId: providerId,
          requestId: requestId,
          searchedAt: started,
          duration: DateTime.now().toUtc().difference(started),
          success: false,
          status: kind,
          errorCode: 'http_$status',
          error: '搜索服务返回 HTTP $status',
        );
      }
      final candidates = parseRss(
        response.data ?? '',
        query: query.query,
        requestId: requestId,
        searchedAt: started,
      ).take(query.limit.clamp(1, maxResultsPerRequest)).toList();
      return SearchProviderResponse(
        providerId: providerId,
        requestId: requestId,
        searchedAt: started,
        duration: DateTime.now().toUtc().difference(started),
        success: true,
        candidates: candidates,
      );
    } on TaskCancelledSignal {
      rethrow;
    } catch (e) {
      if (e is DioException && e.type == DioExceptionType.cancel) {
        token?.confirmStopped();
        throw const TaskCancelledSignal();
      }
      AppLog.fail(Layers.net, 'RssSearchProvider.$providerId', e);
      return SearchProviderResponse(
        providerId: providerId,
        requestId: requestId,
        searchedAt: started,
        duration: DateTime.now().toUtc().difference(started),
        success: false,
        status: classifyTaskError(e),
        errorCode: classifyTaskError(e).value,
        error: sanitizeTaskError(e),
      );
    } finally {
      cancellation?.dispose();
    }
  }

  /// 解析 RSS 2.0 / Atom 条目，只抽取 [SearchCandidate] 允许的字段。
  List<SearchCandidate> parseRss(
    String xmlText, {
    required String query,
    required String requestId,
    required DateTime searchedAt,
  }) {
    final document = xml.XmlDocument.parse(xmlText);
    final items = [
      ...document.findAllElements('item'),
      ...document.findAllElements('entry'),
    ];
    final out = <SearchCandidate>[];
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      final title = _text(item, 'title');
      final link = _link(item);
      if (title.isEmpty || link.isEmpty) continue;
      final published = _text(item, 'pubDate');
      final publishedAt = published.isEmpty
          ? null
          : DateTime.tryParse(published)?.toUtc();
      out.add(
        SearchCandidate(
          title: title,
          url: link,
          snippet: _text(item, 'description'),
          publishedAt: publishedAt,
          providerId: providerId,
          query: query,
          rank: i + 1,
          requestId: requestId,
          searchedAt: searchedAt,
        ),
      );
    }
    return out;
  }

  static String _text(xml.XmlElement element, String name) {
    final found = element.findElements(name).firstOrNull;
    return found?.innerText.trim() ?? '';
  }

  static String _link(xml.XmlElement element) {
    for (final link in element.findElements('link')) {
      final href = link.getAttribute('href');
      if (href != null && href.isNotEmpty) return href.trim();
      if (link.innerText.trim().isNotEmpty) return link.innerText.trim();
    }
    return '';
  }
}

/// Google News 中文 RSS 搜索（真实供应商，公开端点）。
class GoogleNewsRssSearchProvider extends RssSearchProvider {
  GoogleNewsRssSearchProvider({super.policy, super.dio})
      : super(
          providerId: 'google_news_rss',
          displayName: 'Google News RSS',
          endpoint: Uri.parse('https://news.google.com/rss/search'),
          extraParams: const {
            'hl': 'zh-CN',
            'gl': 'CN',
            'ceid': 'CN:zh-Hans',
          },
        );
}

/// Bing News RSS 搜索（真实供应商，公开端点）。
class BingNewsRssSearchProvider extends RssSearchProvider {
  BingNewsRssSearchProvider({super.policy, super.dio})
      : super(
          providerId: 'bing_news_rss',
          displayName: 'Bing News RSS',
          endpoint: Uri.parse('https://www.bing.com/news/search'),
          extraParams: const {'format': 'RSS'},
        );
}

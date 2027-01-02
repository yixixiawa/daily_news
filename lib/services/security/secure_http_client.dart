import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'url_security_policy.dart';

/// 安全 HTTP 客户端适配层：每次请求实时执行 URL 结构 + DNS + 公网 IP 校验，
/// 并控制重定向逐跳重新校验。用于新闻网页采集，不携带任何 API 凭据。
class SecureHttpClientAdapter implements HttpClientAdapter {
  SecureHttpClientAdapter({
    required this.policy,
    required this.inner,
  });

  final UrlSecurityPolicy policy;
  final HttpClientAdapter inner;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    var current = options;
    var bodyStream = requestStream;
    var redirects = 0;

    while (true) {
      // 每次请求/每一跳都重新解析并校验，拒绝后不发起下层请求（fail-closed）。
      await policy.validate(current.uri.toString());
      if (current.headers.containsKey('Authorization')) {
        throw SecurityBlockedException(
          '新闻网页请求不得携带 Authorization 凭据',
          host: current.uri.host,
        );
      }

      final response = await inner.fetch(current, bodyStream, cancelFuture);
      final status = response.statusCode;
      if (!_isRedirect(status) || !current.followRedirects) {
        return response;
      }
      final location = _locationOf(response.headers);
      if (location == null) return response;
      if (redirects >= policy.maxRedirects) {
        throw SecurityBlockedException(
          '重定向超过最大跳数 ${policy.maxRedirects}',
          host: current.uri.host,
        );
      }

      final next = policy.validateRedirect(current.uri, location);
      redirects++;
      current = RequestOptions(
        path: next.toString(),
        baseUrl: '',
        method: status == 303 ? 'GET' : current.method,
        headers: {...current.headers, 'Host': next.host},
        responseType: current.responseType,
        connectTimeout: current.connectTimeout,
        receiveTimeout: current.receiveTimeout,
        sendTimeout: current.sendTimeout,
        followRedirects: current.followRedirects,
        validateStatus: current.validateStatus,
        cancelToken: current.cancelToken,
        extra: current.extra,
      );
      // 重定向不重放原始请求体。
      bodyStream = null;
    }
  }

  @override
  void close({bool force = false}) => inner.close(force: force);

  static bool _isRedirect(int status) =>
      status == 301 || status == 302 || status == 303 || status == 307 ||
      status == 308;

  static String? _locationOf(Map<String, List<String>> headers) {
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() != 'location') continue;
      if (entry.value.isNotEmpty) return entry.value.first;
    }
    return null;
  }
}

/// 新闻采集专用 Dio 工厂。
///
/// 默认关闭自动重定向，改由 [SecureHttpClientAdapter] 逐跳校验；
/// 不挂载 `DomainWhitelistInterceptor`（该拦截器只服务 LLM / Search API 凭据边界）。
class SecureHttpClient {
  SecureHttpClient._();

  static Dio createDio({
    UrlSecurityPolicy? policy,
    HttpClientAdapter? innerAdapter,
    Duration timeout = const Duration(seconds: 15),
  }) {
    final resolvedPolicy = policy ?? const UrlSecurityPolicy();
    final dio = Dio(
      BaseOptions(
        connectTimeout: timeout,
        receiveTimeout: timeout,
        sendTimeout: timeout,
        followRedirects: false,
        responseType: ResponseType.stream,
      ),
    );
    final inner = innerAdapter ?? dio.httpClientAdapter;
    return dio..httpClientAdapter = SecureHttpClientAdapter(
      policy: resolvedPolicy,
      inner: inner,
    );
  }
}

import 'dart:async';
import 'dart:typed_data';

import 'package:daily_news/services/security/secure_http_client.dart';
import 'package:daily_news/services/security/url_security_policy.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

/// Dio 会把 HttpClientAdapter 抛出的异常包装为 DioException.error。
Matcher throwsSecurityBlocked() => throwsA(
      isA<DioException>().having(
        (e) => e.error,
        'error',
        isA<SecurityBlockedException>(),
      ),
    );

void main() {
  group('SecureHttpClientAdapter', () {
    test('公网解析通过时正常返回响应', () async {
      final stub = _StubAdapter([
        ResponseBody.fromString('ok', 200, headers: {
          'content-type': ['text/plain'],
        }),
      ]);
      final policy = UrlSecurityPolicy(
        dnsResolver: (_) async => ['93.184.216.34'],
      );
      final dio = SecureHttpClient.createDio(
        policy: policy,
        innerAdapter: stub,
      );
      final resp = await dio.get<ResponseBody>(
        'https://news.example.com/feed',
        options: Options(responseType: ResponseType.stream),
      );
      expect(resp.statusCode, 200);
      expect(stub.calls, 1);
    });

    test('DNS 指向私网时 fail-closed，且不发起下层请求', () async {
      final stub = _StubAdapter([ResponseBody.fromString('leak', 200)]);
      final policy = UrlSecurityPolicy(
        dnsResolver: (_) async => ['10.0.0.8'],
      );
      final dio = SecureHttpClient.createDio(
        policy: policy,
        innerAdapter: stub,
      );
      await expectLater(
        dio.get<ResponseBody>(
          'https://news.example.com/feed',
          options: Options(responseType: ResponseType.stream),
        ),
        throwsSecurityBlocked(),
      );
      expect(stub.calls, 0);
    });

    test('DNS 抛异常时拒绝请求', () async {
      final stub = _StubAdapter([ResponseBody.fromString('leak', 200)]);
      final policy = UrlSecurityPolicy(
        dnsResolver: (_) async => throw StateError('dns failure'),
      );
      final dio = SecureHttpClient.createDio(
        policy: policy,
        innerAdapter: stub,
      );
      await expectLater(
        dio.get<ResponseBody>(
          'https://news.example.com/feed',
          options: Options(responseType: ResponseType.stream),
        ),
        throwsSecurityBlocked(),
      );
      expect(stub.calls, 0);
    });

    test('逐跳重定向：拒绝指向内网、降级与超跳数', () async {
      final policy = UrlSecurityPolicy(
        dnsResolver: (host) async => host == 'bad.internal' ? ['10.0.0.1'] : ['93.184.216.34'],
      );

      // 302 指向私网 IP（结构层即拒绝）。
      final stub1 = _StubAdapter([
        ResponseBody.fromString('', 302, headers: {
          'location': ['https://127.0.0.1/secret'],
        }),
      ]);
      final dio1 = SecureHttpClient.createDio(
        policy: policy,
        innerAdapter: stub1,
      );
      await expectLater(
        dio1.get<ResponseBody>(
          'https://news.example.com/a',
          options: Options(responseType: ResponseType.stream, followRedirects: true),
        ),
        throwsSecurityBlocked(),
      );
      expect(stub1.calls, 1);

      // HTTPS → HTTP 降级拒绝。
      final stub2 = _StubAdapter([
        ResponseBody.fromString('', 302, headers: {
          'location': ['http://news.example.com/b'],
        }),
      ]);
      final dio2 = SecureHttpClient.createDio(
        policy: policy,
        innerAdapter: stub2,
      );
      await expectLater(
        dio2.get<ResponseBody>(
          'https://news.example.com/a',
          options: Options(responseType: ResponseType.stream, followRedirects: true),
        ),
        throwsSecurityBlocked(),
      );
      expect(stub2.calls, 1);

      // 超过最大跳数（maxRedirects = 1）。
      final stub3 = _StubAdapter([
        ResponseBody.fromString('', 302, headers: {
          'location': ['https://news.example.com/b'],
        }),
        ResponseBody.fromString('', 302, headers: {
          'location': ['https://news.example.com/c'],
        }),
      ]);
      final dio3 = SecureHttpClient.createDio(
        policy: UrlSecurityPolicy(
          dnsResolver: (_) async => ['93.184.216.34'],
          maxRedirects: 1,
        ),
        innerAdapter: stub3,
      );
      await expectLater(
        dio3.get<ResponseBody>(
          'https://news.example.com/a',
          options: Options(responseType: ResponseType.stream, followRedirects: true),
        ),
        throwsSecurityBlocked(),
      );
      expect(stub3.calls, 2);
    });

    test('默认关闭自动重定向，3xx 原样返回', () async {
      final stub = _StubAdapter([
        ResponseBody.fromString('', 302, headers: {
          'location': ['https://other.example/'],
        }),
      ]);
      final dio = SecureHttpClient.createDio(
        policy: UrlSecurityPolicy(dnsResolver: (_) async => ['93.184.216.34']),
        innerAdapter: stub,
      );
      final resp = await dio.get<ResponseBody>(
        'https://news.example.com/a',
        options: Options(responseType: ResponseType.stream, validateStatus: (_) => true),
      );
      expect(resp.statusCode, 302);
      expect(stub.calls, 1);
    });

    test('新闻网页请求携带 Authorization 被拒绝', () async {
      final stub = _StubAdapter([ResponseBody.fromString('ok', 200)]);
      final dio = SecureHttpClient.createDio(
        policy: UrlSecurityPolicy(dnsResolver: (_) async => ['93.184.216.34']),
        innerAdapter: stub,
      );
      await expectLater(
        dio.get<ResponseBody>(
          'https://news.example.com/feed',
          options: Options(
            responseType: ResponseType.stream,
            headers: {'Authorization': 'Bearer test-token'},
          ),
        ),
        throwsSecurityBlocked(),
      );
      expect(stub.calls, 0);
    });
  });
}

class _StubAdapter implements HttpClientAdapter {
  _StubAdapter(this.responses);

  final List<ResponseBody> responses;
  int calls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls++;
    if (responses.isEmpty) throw StateError('unexpected request');
    return responses.removeAt(0);
  }

  @override
  void close({bool force = false}) {}
}

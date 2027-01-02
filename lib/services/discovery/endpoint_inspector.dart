import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../core/log.dart';
import '../domain_security_service.dart';
import '../security/secure_http_client.dart';
import '../security/url_security_policy.dart';
import 'source_detector.dart';

class EndpointInspector {
  EndpointInspector({Dio? dio, UrlSecurityPolicy? policy})
      : _policy = policy ?? const UrlSecurityPolicy(),
        _dio = dio ?? SecureHttpClient.createDio(policy: policy, timeout: timeout);

  final UrlSecurityPolicy _policy;
  final Dio _dio;

  static const maxSampleBytes = 64 * 1024;
  static const timeout = Duration(seconds: 12);

  /// 仅做连通性与入口类型识别，不写文章数据库、不启动采集。
  /// 统一安全策略负责 URL 结构 / DNS / IP / 重定向校验，
  /// 域名白名单作为独立的来源准入策略叠加。
  Future<EndpointInspection> inspect(String url) async {
    final uri = _policy.validateStructure(url);
    if (!await DomainSecurityService.instance.isUrlAllowed(uri.toString())) {
      throw DomainBlockedException(uri.host);
    }
    return AppLog.trace(Layers.net, 'EndpointInspector.inspect', () async {
      final response = await _dio.get<ResponseBody>(
        uri.toString(),
        options: Options(
          responseType: ResponseType.stream,
          receiveTimeout: timeout,
          sendTimeout: timeout,
          followRedirects: false,
          validateStatus: (status) =>
              status != null && status >= 200 && status < 300,
        ),
      );
      final body = response.data!;
      final bytes = BytesBuilder(copy: false);
      late final StreamSubscription<Uint8List> subscription;
      final done = Completer<void>();
      subscription = body.stream.listen(
        (chunk) async {
          final remaining = maxSampleBytes - bytes.length;
          if (remaining <= 0) {
            await subscription.cancel();
            if (!done.isCompleted) done.complete();
            return;
          }
          bytes.add(
            chunk.length > remaining
                ? Uint8List.sublistView(chunk, 0, remaining)
                : chunk,
          );
          if (bytes.length >= maxSampleBytes) {
            await subscription.cancel();
            if (!done.isCompleted) done.complete();
          }
        },
        onError: (Object error, StackTrace stack) {
          if (!done.isCompleted) done.completeError(error, stack);
        },
        onDone: () {
          if (!done.isCompleted) done.complete();
        },
        cancelOnError: true,
      );
      await done.future.timeout(timeout);
      final sampleBytes = bytes.takeBytes();
      final contentType = response.headers.value('content-type');
      final sample =
          SourceDetector.decodeSample(sampleBytes, contentType) ?? '';
      final detected = SourceDetector.detectFromContent(sample, contentType);
      if (detected == null) {
        throw const FormatException('未能识别入口类型，请手动指定 RSS、Atom、网页或 Sitemap');
      }
      return EndpointInspection(
        url: uri.toString(),
        detectedType: detected,
        parserType: SourceDetector.inferParserType(detected)!,
        statusCode: response.statusCode,
        contentType: contentType,
        sampledBytes: sampleBytes.length,
      );
    }, detail: uri.host);
  }
}

class EndpointInspection {
  const EndpointInspection({
    required this.url,
    required this.detectedType,
    required this.parserType,
    required this.statusCode,
    required this.contentType,
    required this.sampledBytes,
  });

  final String url;
  final String detectedType;
  final String parserType;
  final int? statusCode;
  final String? contentType;
  final int sampledBytes;
}

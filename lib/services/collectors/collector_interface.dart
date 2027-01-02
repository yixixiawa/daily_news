import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../core/errors/error_classification.dart';
import '../../core/log.dart';
import '../../core/task/dio_cancellation.dart';
import '../../core/task/task_cancellation.dart';
import '../../models/raw_article.dart';
import '../../models/source_endpoint.dart';
import '../extraction/content_normalizer.dart';
import '../security/secure_http_client.dart';
import '../security/url_security_policy.dart';

/// 采集过程中的可恢复错误（不安全地址、超限、重定向、超时、HTTP 异常）。
class CollectionFetchException implements Exception {
  const CollectionFetchException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// 资源预算触发的停止信号。Collector 必须向上抛出，不得将其降级为单篇失败。
class BudgetStopException implements Exception {
  const BudgetStopException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// 一次受控 HTTP 下载的载荷（已限制大小）
class HttpPayload {
  const HttpPayload({
    required this.uri,
    required this.bytes,
    required this.contentType,
    required this.statusCode,
  });

  final Uri uri;
  final List<int> bytes;
  final String? contentType;
  final int statusCode;

  String decodeText() {
    final lower = contentType?.toLowerCase() ?? '';
    final malformedSafeUtf8 = Utf8Decoder(allowMalformed: true);
    final encoding =
        lower.contains('charset=iso-8859-1') ||
            lower.contains('charset=latin1') ||
            lower.contains('charset=ascii')
        ? latin1.decoder
        : malformedSafeUtf8;
    return encoding.convert(bytes);
  }
}

/// 可注入的 HTTP 取数器：生产用 [SafeContentFetcher]，单测用 Mock。
///
/// [token] 为 P9.1 新增的可选取消信号；实现者应把它映射到真实 HTTP 取消能力
/// （如 Dio CancelToken），并在底层中止后调用 [TaskCancellationToken.confirmStopped]。
abstract class ContentFetcher {
  Future<HttpPayload> fetch(
    Uri uri, {
    int maxBytes = SafeContentFetcher.defaultMaxBytes,
    Duration timeout = SafeContentFetcher.defaultTimeout,
    TaskCancellationToken? token,
  });
}

/// 受限 HTTP 取数器（P3.1-A 统一安全策略接入）：
/// - 仅 HTTP/HTTPS 且通过 [UrlSecurityPolicy.validateStructure] 结构校验；
/// - 默认 Dio 由 [SecureHttpClient.createDio] 构造，每次请求实时执行
///   DNS 解析与全量公网 IP 判定，并禁止自动重定向（逐跳重校验）；
/// - 流式读取并在超过 [maxBytes] 时立即中断，避免无节制下载；
/// - 不携带任何 API Key、Cookie 或本地文件。
///
/// 注入自定义 [dio] 仅用于单测桩；生产路径始终使用安全 Dio。
class SafeContentFetcher implements ContentFetcher {
  SafeContentFetcher({Dio? dio, UrlSecurityPolicy? policy})
      : _policy = policy ?? const UrlSecurityPolicy(),
        _dio = dio ?? SecureHttpClient.createDio(policy: policy);

  final UrlSecurityPolicy _policy;
  final Dio _dio;

  static const int defaultMaxBytes = 2 * 1024 * 1024;
  static const int hardMaxBytes = 4 * 1024 * 1024;
  static const Duration defaultTimeout = Duration(seconds: 15);

  @override
  Future<HttpPayload> fetch(
    Uri uri, {
    int maxBytes = defaultMaxBytes,
    Duration timeout = defaultTimeout,
    TaskCancellationToken? token,
  }) async {
    token?.throwIfCancelled();
    Uri safe;
    try {
      safe = _policy.validateStructure(uri.toString());
    } catch (e) {
      throw CollectionFetchException('拒绝访问不安全地址：$e');
    }
    final limit = maxBytes.clamp(1, hardMaxBytes);
    return AppLog.trace(Layers.net, 'SafeContentFetcher.fetch', () async {
      final cancellation = token == null ? null : DioCancellationHandle(token);
      try {
        final Response<ResponseBody> response;
        try {
          response = await _dio.get<ResponseBody>(
            safe.toString(),
            cancelToken: cancellation?.cancelToken,
            options: Options(
              responseType: ResponseType.stream,
              followRedirects: false,
              receiveTimeout: timeout,
              sendTimeout: timeout,
              connectTimeout: timeout,
              validateStatus: (status) =>
                  status != null && status >= 200 && status < 300,
            ),
          );
        } on DioException catch (e) {
          if (e.type == DioExceptionType.cancel) {
            token?.confirmStopped();
            throw const TaskCancelledSignal();
          }
          throw CollectionFetchException('下载失败：${e.message ?? e.type.name}');
        }
        if (response.statusCode != null &&
            response.statusCode! >= 300 &&
            response.statusCode! < 400) {
          throw const CollectionFetchException('目标返回重定向，采集器不跟随重定向');
        }
        final stream = response.data?.stream;
        if (stream == null) {
          throw const CollectionFetchException('响应体为空');
        }
        final bytes = BytesBuilder(copy: false);
        final done = Completer<void>();
        late final StreamSubscription<Uint8List> subscription;
        subscription = stream.listen(
          (chunk) async {
            if (token?.isCancelled ?? false) {
              await subscription.cancel();
              token?.confirmStopped();
              if (!done.isCompleted) {
                done.completeError(const TaskCancelledSignal());
              }
              return;
            }
            final remaining = limit - bytes.length;
            if (remaining <= 0) {
              await subscription.cancel();
              if (!done.isCompleted) {
                done.completeError(const CollectionFetchException('响应体超过大小上限'));
              }
              return;
            }
            bytes.add(
              chunk.length > remaining
                  ? Uint8List.sublistView(chunk, 0, remaining)
                  : chunk,
            );
            if (bytes.length >= limit) {
              await subscription.cancel();
              if (!done.isCompleted) {
                done.completeError(const CollectionFetchException('响应体超过大小上限'));
              }
            }
          },
          onError: (Object error, StackTrace stack) {
            if (error is DioException && error.type == DioExceptionType.cancel) {
              token?.confirmStopped();
              if (!done.isCompleted) {
                done.completeError(const TaskCancelledSignal(), stack);
              }
              return;
            }
            if (!done.isCompleted) done.completeError(error, stack);
          },
          onDone: () {
            if (!done.isCompleted) done.complete();
          },
          cancelOnError: true,
        );
        try {
          await done.future.timeout(timeout);
        } on TaskCancelledSignal {
          rethrow;
        } catch (e) {
          if (token?.isCancelled ?? false) {
            token!.confirmStopped();
            throw const TaskCancelledSignal();
          }
          rethrow;
        }
        token?.throwIfCancelled();
        return HttpPayload(
          uri: safe,
          bytes: bytes.takeBytes(),
          contentType: response.headers.value('content-type'),
          statusCode: response.statusCode ?? 200,
        );
      } finally {
        cancellation?.dispose();
      }
    }, detail: safe.host);
  }
}

/// 统一采集任务输入。P2 的 CollectionPolicy / ResourceBudget 将在此扩展，
/// 当前阶段仅携带入口与安全上限，不预置空配置。
class CollectorRequest {
  const CollectorRequest({
    required this.endpoint,
    required this.sourceId,
    required this.fetcher,
    this.subscriptionId,
    this.maxItems = 20,
    this.maxBodyBytes = SafeContentFetcher.defaultMaxBytes,
    this.timeout = SafeContentFetcher.defaultTimeout,
  });

  final SourceEndpoint endpoint;
  final String sourceId;
  final String? subscriptionId;
  final ContentFetcher fetcher;

  /// 单次采集最多处理的文章/页面数（业务服务层强制执行）
  final int maxItems;
  final int maxBodyBytes;
  final Duration timeout;
}

/// 采集结果状态（与任务状态 pending/running/completed/... 区分）
enum CollectorStatus {
  success,
  partialSuccess,
  failed;

  String get value => name;
}

/// 单篇采集结果：既含元数据也含真实正文，附明确状态与原因。
class CollectedArticle {
  CollectedArticle({
    required this.originalUrl,
    required this.canonicalUrl,
    required this.title,
    required this.content,
    required this.summary,
    required this.fetchedAt,
    this.author,
    this.publishedAt,
    this.language,
    this.contentType = 'article',
    this.priority = 0,
    this.extractionStatus = ExtractionStatus.success,
    this.extractionError,
  });

  final String originalUrl;
  final String canonicalUrl;
  final String title;
  final String content;
  final String summary;
  final String? author;
  final DateTime? publishedAt;
  final DateTime fetchedAt;
  final String? language;
  final String contentType;

  /// 仅用于本次任务的预算截断排序（例如规则相关度），不落库。
  final double priority;
  final ExtractionStatus extractionStatus;
  final String? extractionError;

  String get contentHash => ContentNormalizer.fingerprint(
    canonicalUrl: canonicalUrl,
    title: title,
    content: content,
  );

  CollectedArticle copyWith({String? contentType, double? priority}) =>
      CollectedArticle(
        originalUrl: originalUrl,
        canonicalUrl: canonicalUrl,
        title: title,
        content: content,
        summary: summary,
        author: author,
        publishedAt: publishedAt,
        fetchedAt: fetchedAt,
        language: language,
        contentType: contentType ?? this.contentType,
        priority: priority ?? this.priority,
        extractionStatus: extractionStatus,
        extractionError: extractionError,
      );

  RawArticle toRawArticle() => RawArticle(
    canonicalUrl: canonicalUrl,
    title: title,
    content: content,
    summary: summary,
    author: author,
    publishedAt: publishedAt,
    fetchedAt: fetchedAt,
    contentHash: contentHash,
    language: language,
    contentType: contentType,
    extractionStatus: extractionStatus,
    extractionError: extractionError,
  );
}

/// 发现的候选页面（Sitemap 等仅发现、不直接抓正文）
class DiscoveredPage {
  const DiscoveredPage({required this.url, this.lastModified});

  final String url;
  final DateTime? lastModified;
}

/// 一次 Collector 执行的完整输出
class CollectionOutcome {
  const CollectionOutcome({
    required this.status,
    this.articles = const [],
    this.discoveredPages = const [],
    this.requestsMade = 0,
    this.bytesDownloaded = 0,
    this.error,
  });

  final CollectorStatus status;
  final List<CollectedArticle> articles;
  final List<DiscoveredPage> discoveredPages;
  final int requestsMade;
  final int bytesDownloaded;
  final String? error;
}

/// 统一采集接口：RSS/Atom、网页、Sitemap 均实现此接口。
/// 发现页面与提取正文拆分为不同 Collector，避免不可控的连锁抓取。
abstract class Collector {
  List<String> get supportedTypes;

  Future<CollectionOutcome> collect(CollectorRequest request);
}

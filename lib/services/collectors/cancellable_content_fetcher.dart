import '../../core/task/task_cancellation.dart';
import 'collector_interface.dart';

/// 把统一取消 Token 透传到真实 HTTP 取数器的装饰器（P9.1 §3.3）。
///
/// 取代原先分散在 `QueueSchedulingBridge` 与 `ResultIngestionService` 的两份
/// 「只在请求前后检查」实现：取消信号现在直达 [SafeContentFetcher] 并映射为
/// Dio CancelToken，在途请求可被真正中止。
class CancellableContentFetcher implements ContentFetcher {
  CancellableContentFetcher(this._inner, this.token);

  final ContentFetcher _inner;
  final TaskCancellationToken token;

  @override
  Future<HttpPayload> fetch(
    Uri uri, {
    int maxBytes = SafeContentFetcher.defaultMaxBytes,
    Duration timeout = SafeContentFetcher.defaultTimeout,
    TaskCancellationToken? token,
  }) async {
    this.token.throwIfCancelled();
    token?.throwIfCancelled();
    final payload = await _inner.fetch(
      uri,
      maxBytes: maxBytes,
      timeout: timeout,
      token: token ?? this.token,
    );
    this.token.throwIfCancelled();
    token?.throwIfCancelled();
    return payload;
  }
}

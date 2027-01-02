import 'package:dio/dio.dart';

import 'task_cancellation.dart';

/// 把统一取消 [TaskCancellationToken] 映射到 Dio [CancelToken]（P9.1 §3.6）。
///
/// 取消触发时立即调用 `CancelToken.cancel()`，使在途 HTTP 请求真正中止；
/// 调用方在请求结束（成功、失败或取消）后必须调用 [dispose] 解除监听。
class DioCancellationHandle {
  DioCancellationHandle(this.token) : cancelToken = CancelToken() {
    token.addListener(_onCancel);
  }

  final TaskCancellationToken token;
  final CancelToken cancelToken;

  void _onCancel() {
    if (!cancelToken.isCancelled) {
      cancelToken.cancel(token.reason?.label ?? '任务已取消');
    }
  }

  void dispose() => token.removeListener(_onCancel);
}

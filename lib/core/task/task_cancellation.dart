import 'dart:async';

import 'package:flutter/foundation.dart';

import '../errors/error_classification.dart';

/// 取消原因（P9.1 §3.3）：区分用户主动取消、超时、关闭与任务被取代。
enum TaskCancelReason {
  user('用户取消'),
  timeout('超时中止'),
  shutdown('应用关闭'),
  superseded('任务被取代'),
  unknown('未知原因');

  const TaskCancelReason(this.label);
  final String label;
}

/// 取消信号：向正在执行的任务及其子步骤传播取消状态（§2.2 / P9.1 §3.3）。
///
/// P9.1 起区分三个层次：
/// 1. `isCancelled`：取消已请求；
/// 2. `reason`：取消原因；
/// 3. `stopConfirmed`：底层执行（含 HTTP 请求）已确认停止。
/// 对不支持强制取消的外部调用，不得伪报 `stopConfirmed = true`。
class TaskCancellationToken {
  TaskCancellationToken();

  bool _cancelled = false;
  bool _stopConfirmed = false;
  TaskCancelReason? _reason;
  final List<VoidCallback> _listeners = [];

  bool get isCancelled => _cancelled;
  bool get stopConfirmed => _stopConfirmed;
  TaskCancelReason? get reason => _reason;

  void cancel([TaskCancelReason reason = TaskCancelReason.user]) {
    if (_cancelled) return;
    _cancelled = true;
    _reason = reason;
    for (final listener in List<VoidCallback>.from(_listeners)) {
      listener();
    }
    _listeners.clear();
  }

  /// 由底层执行器在 HTTP 请求中止或 Future 实际结束后调用。
  void confirmStopped() {
    if (_cancelled) _stopConfirmed = true;
  }

  /// 注册取消回调；若已取消则立即触发一次。
  void addListener(VoidCallback listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void removeListener(VoidCallback listener) {
    _listeners.remove(listener);
  }

  void throwIfCancelled() {
    if (_cancelled) throw const TaskCancelledSignal();
  }

  /// 可被取消的等待：取消时立刻抛出 [TaskCancelledSignal]，不等待完整时长。
  Future<void> delay(Duration duration) {
    throwIfCancelled();
    final completer = Completer<void>();
    late final Timer timer;
    void onCancel() {
      if (!completer.isCompleted) {
        timer.cancel();
        completer.completeError(const TaskCancelledSignal());
      }
    }

    timer = Timer(duration, () {
      removeListener(onCancel);
      if (!completer.isCompleted) completer.complete();
    });
    addListener(onCancel);
    return completer.future;
  }
}

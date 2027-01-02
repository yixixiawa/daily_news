import 'dart:async';

import 'package:flutter/foundation.dart';

import '../errors/error_classification.dart';

/// 取消信号：向正在执行的任务及其子步骤传播取消状态（§2.2）。
///
/// 纯内存信号，任务持久化状态由 [TaskRepository] 负责；取消后不会再启动
/// 新的入口或请求，正在进行的网络请求由执行器通过 [TaskCancellationToken]
/// 尽早中止并丢弃结果。
class TaskCancellationToken {
  TaskCancellationToken();

  bool _cancelled = false;
  final List<VoidCallback> _listeners = [];

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final listener in List<VoidCallback>.from(_listeners)) {
      listener();
    }
    _listeners.clear();
  }

  /// 注册取消回调；若已取消则立即触发一次。
  void addListener(VoidCallback listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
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
      _listeners.remove(onCancel);
      if (!completer.isCompleted) completer.complete();
    });
    addListener(onCancel);
    return completer.future;
  }
}

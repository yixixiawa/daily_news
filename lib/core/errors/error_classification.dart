/// 统一错误分类（路线图 §9.1）。
///
/// 重试策略只依据分类决定，禁止对安全拒绝、输入校验失败和大部分 4xx 盲目重试。
enum TaskErrorKind {
  validationError('validation_error'),
  securityBlocked('security_blocked'),
  rateLimited('rate_limited'),
  providerUnavailable('provider_unavailable'),
  timeout('timeout'),
  networkError('network_error'),
  budgetExceeded('budget_exceeded'),
  parseError('parse_error'),
  modelOutputInvalid('model_output_invalid'),
  cancelled('cancelled'),
  interrupted('interrupted'),
  persistenceError('persistence_error'),
  unknownError('unknown_error');

  const TaskErrorKind(this.value);
  final String value;

  bool get retryable => switch (this) {
    TaskErrorKind.rateLimited ||
    TaskErrorKind.providerUnavailable ||
    TaskErrorKind.timeout ||
    TaskErrorKind.networkError =>
      true,
    _ => false,
  };
}

/// 把运行时异常归类到受控枚举，不允许 UI 或队列自行解释错误字符串。
TaskErrorKind classifyTaskError(Object error) {
  final name = error.runtimeType.toString().toLowerCase();
  final text = error.toString().toLowerCase();
  if (error is TaskCancelledSignal) return TaskErrorKind.cancelled;
  if (error is TaskTimeoutException) return TaskErrorKind.timeout;
  if (error is BudgetExceededSignal) return TaskErrorKind.budgetExceeded;
  if (error is SecurityBlockedSignal) return TaskErrorKind.securityBlocked;
  if (name.contains('securityblocked') ||
      name.contains('domainblocked') ||
      text.contains('security_blocked')) {
    return TaskErrorKind.securityBlocked;
  }
  if (text.contains('429') ||
      text.contains('rate limit') ||
      text.contains('too many requests') ||
      text.contains('rate_limited')) {
    return TaskErrorKind.rateLimited;
  }
  if (text.contains('502') ||
      text.contains('503') ||
      text.contains('504') ||
      text.contains('provider_unavailable')) {
    return TaskErrorKind.providerUnavailable;
  }
  if (name.contains('timeout') || text.contains('timeout')) {
    return TaskErrorKind.timeout;
  }
  if (text.contains('budget') && text.contains('上限')) {
    return TaskErrorKind.budgetExceeded;
  }
  if (name.contains('socketexception') ||
      name.contains('dioexception') ||
      text.contains('network_error')) {
    return TaskErrorKind.networkError;
  }
  if (name.contains('formatexception') || name.contains('parse')) {
    return TaskErrorKind.parseError;
  }
  if (name.contains('sqflite') || name.contains('database')) {
    return TaskErrorKind.persistenceError;
  }
  if (name.contains('argumenterror') ||
      name.contains('stateerror') ||
      name.contains('unsupportederror') ||
      name.contains('validation')) {
    return TaskErrorKind.validationError;
  }
  return TaskErrorKind.unknownError;
}

/// 取消信号异常：被取消的任务不得被当作失败重试。
class TaskCancelledSignal implements Exception {
  const TaskCancelledSignal([this.message = '任务已取消']);
  final String message;
  @override
  String toString() => message;
}

/// 单任务超时异常。
class TaskTimeoutException implements Exception {
  const TaskTimeoutException(this.timeout);
  final Duration timeout;
  @override
  String toString() => '任务超时（${timeout.inSeconds} 秒）';
}

/// 预算上限信号：由共享预算句柄抛出。
class BudgetExceededSignal implements Exception {
  const BudgetExceededSignal(this.reason);
  final String reason;
  @override
  String toString() => '预算上限：$reason';
}

/// 安全拒绝信号：绝不重试、绝不放行。
class SecurityBlockedSignal implements Exception {
  const SecurityBlockedSignal(this.reason);
  final String reason;
  @override
  String toString() => '安全拒绝：$reason';
}

/// 脱敏错误文本，避免 API Key 或带签名的查询参数进入日志/任务表（§9.2）。
String sanitizeTaskError(Object error) {
  var text = error.toString();
  if (text.length > 400) text = text.substring(0, 400);
  return text
      .replaceAllMapped(
        RegExp(r'Bearer\s+[A-Za-z0-9._~+/=-]+', caseSensitive: false),
        (_) => 'Bearer ***',
      )
      .replaceAllMapped(
        RegExp(r'(authorization|api[_-]?key|token|secret)\s*[:=]\s*\S+',
            caseSensitive: false),
        (m) => '${m.group(1)}=***',
      );
}

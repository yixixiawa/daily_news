import 'dart:convert';

import 'package:dio/dio.dart';

import '../core/log.dart';
import '../models/llm_provider.dart';
import 'database_service.dart';
import 'domain_security_service.dart';

/// 连接测试结果
class ConnectionTestResult {
  const ConnectionTestResult({
    required this.success,
    required this.message,
    required this.latencyMs,
    this.model,
    this.reply,
    this.balance,
    this.statusCode,
    this.usage,
  });

  final bool success;
  final String message;
  final int latencyMs;
  final String? model;
  final String? reply;
  final String? balance;
  final int? statusCode;
  final Map<String, dynamic>? usage;

  factory ConnectionTestResult.failure(String message, {int? statusCode}) =>
      ConnectionTestResult(
        success: false,
        message: message,
        latencyMs: 0,
        statusCode: statusCode,
      );
}

/// 单次补全结果（含 OpenAI 兼容协议返回的 Token 用量）
class LlmCompletion {
  const LlmCompletion({
    required this.text,
    this.inputTokens = 0,
    this.outputTokens = 0,
  });

  final String text;
  final int inputTokens;
  final int outputTokens;
}

/// 第三方大模型客户端（OpenAI 兼容协议）
///
/// 所有请求同样经过域名白名单校验，密钥仅存在于内存与系统密钥链中。
class LlmClient {
  LlmClient._();
  static final LlmClient instance = LlmClient._();

  Dio? _dio;

  Dio get dio {
    if (_dio != null) return _dio!;
    _dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 60),
        sendTimeout: const Duration(seconds: 20),
        responseType: ResponseType.json,
        headers: {'Content-Type': 'application/json'},
      ),
    )..interceptors.add(DomainWhitelistInterceptor()); // 强制白名单校验
    return _dio!;
  }

  /// 测试连通性：发送一次极小开销的对话请求 + 可选的余额查询
  ///
  /// 会先将该域名登记到白名单（用户主动配置的服务商），再发起请求。
  Future<ConnectionTestResult> testConnection({
    required String baseUrl,
    required String apiKey,
    required String model,
    bool queryBalance = true,
  }) async {
    final normalized = _normalizeBaseUrl(baseUrl);
    final validation = _validate(normalized, apiKey, model);
    if (validation != null) return validation;

    // 将服务商域名登记进白名单，否则会被安全策略拦截
    final host = LlmProvider.hostOf(normalized);
    if (host.isNotEmpty) {
      await DatabaseService.instance.addWhitelistEntry(host);
      await DomainSecurityService.instance.refreshCache();
    }

    final stopwatch = Stopwatch()..start();
    try {
      AppLog.enter(Layers.llm, 'testConnection', '$host / $model');
      AppLog.enter(Layers.net, 'POST $host/chat/completions');
      final resp = await dio.post(
        '$normalized/chat/completions',
        options: Options(headers: {'Authorization': 'Bearer ${apiKey.trim()}'}),
        data: {
          'model': model.trim(),
          'messages': [
            {'role': 'user', 'content': '请只回复两个字：可用'},
          ],
          'max_tokens': 16,
          'temperature': 0,
          'stream': false,
        },
      );
      AppLog.exit(
        Layers.net,
        'POST $host/chat/completions',
        'HTTP ${resp.statusCode}',
      );
      stopwatch.stop();
      final data = _asMap(resp.data);
      final choices = data['choices'] as List? ?? const [];
      final content = choices.isEmpty
          ? ''
          : _asMap(choices.first)['message'] is Map
          ? (_asMap(_asMap(choices.first)['message'])['content'] ?? '')
                .toString()
          : '';

      String? balance;
      if (queryBalance) {
        balance = await _fetchBalance(normalized, apiKey);
      }

      return ConnectionTestResult(
        success: true,
        message: '连接成功',
        latencyMs: stopwatch.elapsedMilliseconds,
        model: (data['model'] ?? model).toString(),
        reply: content.trim().isEmpty ? '（模型未返回文本）' : content.trim(),
        balance: balance,
        statusCode: resp.statusCode,
        usage: data['usage'] is Map ? _asMap(data['usage']) : null,
      );
    } on DioException catch (e) {
      stopwatch.stop();
      AppLog.fail(Layers.llm, 'testConnection', e);
      if (e.error is DomainBlockedException) {
        return ConnectionTestResult.failure('请求被域名白名单拦截：$host 未通过安全校验');
      }
      return ConnectionTestResult.failure(
        _friendlyError(e),
        statusCode: e.response?.statusCode,
      );
    } catch (e, st) {
      stopwatch.stop();
      AppLog.fail(Layers.llm, 'testConnection', e, st);
      return ConnectionTestResult.failure('未知错误：$e');
    }
  }

  /// 单次对话补全（供日报生成等后续能力复用）
  Future<String> complete({
    required String baseUrl,
    required String apiKey,
    required String model,
    required String prompt,
    String? systemPrompt,
    int maxTokens = 1024,
    double temperature = 0.7,
  }) async {
    final result = await completeDetailed(
      baseUrl: baseUrl,
      apiKey: apiKey,
      model: model,
      prompt: prompt,
      systemPrompt: systemPrompt,
      maxTokens: maxTokens,
      temperature: temperature,
    );
    return result.text;
  }

  /// 带 Token 用量的对话补全（编辑引擎按真实用量记录消耗与运行记录）
  Future<LlmCompletion> completeDetailed({
    required String baseUrl,
    required String apiKey,
    required String model,
    required String prompt,
    String? systemPrompt,
    int maxTokens = 1024,
    double temperature = 0.7,
  }) async {
    final normalized = _normalizeBaseUrl(baseUrl);
    final host = LlmProvider.hostOf(normalized);
    AppLog.enter(Layers.llm, 'complete', '$host / $model');
    AppLog.enter(Layers.net, 'POST $host/chat/completions');
    try {
      final resp = await dio.post(
        '$normalized/chat/completions',
        options: Options(headers: {'Authorization': 'Bearer ${apiKey.trim()}'}),
        data: {
          'model': model.trim(),
          'messages': [
            if (systemPrompt != null && systemPrompt.trim().isNotEmpty)
              {'role': 'system', 'content': systemPrompt},
            {'role': 'user', 'content': prompt},
          ],
          'max_tokens': maxTokens,
          'temperature': temperature,
          'stream': false,
        },
      );
      AppLog.exit(
        Layers.net,
        'POST $host/chat/completions',
        'HTTP ${resp.statusCode}',
      );
      final data = _asMap(resp.data);
      final choices = data['choices'] as List? ?? const [];
      if (choices.isEmpty) {
        AppLog.warn(Layers.llm, 'complete 返回空 choices');
        return const LlmCompletion(text: '');
      }
      final message = _asMap(choices.first)['message'];
      final content = (_asMap(message)['content'] ?? '').toString();
      final usage = data['usage'] is Map ? _asMap(data['usage']) : null;
      final inputTokens =
          (usage?['prompt_tokens'] as num?)?.toInt() ??
          (usage?['input_tokens'] as num?)?.toInt() ??
          0;
      final outputTokens =
          (usage?['completion_tokens'] as num?)?.toInt() ??
          (usage?['output_tokens'] as num?)?.toInt() ??
          0;
      AppLog.exit(
        Layers.llm,
        'complete',
        '返回 ${content.length} 字符 · tokens $inputTokens/$outputTokens',
      );
      return LlmCompletion(
        text: content,
        inputTokens: inputTokens,
        outputTokens: outputTokens,
      );
    } on DioException catch (e) {
      AppLog.fail(Layers.llm, 'complete', e);
      rethrow;
    } catch (e, st) {
      AppLog.fail(Layers.llm, 'complete', e, st);
      rethrow;
    }
  }

  /// 余额查询（DeepSeek / Moonshot 支持）
  Future<String?> _fetchBalance(String baseUrl, String apiKey) async {
    final host = LlmProvider.hostOf(baseUrl);
    if (host.isEmpty) return null;
    final balanceUrl = 'https://$host/user/balance';
    if (!await DomainSecurityService.instance.isUrlAllowed(balanceUrl)) {
      await DatabaseService.instance.addWhitelistEntry(host);
      await DomainSecurityService.instance.refreshCache();
    }
    AppLog.enter(Layers.net, 'GET $host/user/balance');
    try {
      final resp = await dio.get(
        balanceUrl,
        options: Options(headers: {'Authorization': 'Bearer ${apiKey.trim()}'}),
      );
      final data = _asMap(resp.data);
      final infos = data['balance_infos'] as List?;
      if (infos != null && infos.isNotEmpty) {
        final balance = infos
            .map((e) {
              final m = _asMap(e);
              final currency = m['currency'] ?? '';
              final total = m['total_balance'] ?? '0';
              return '$currency $total';
            })
            .join(' / ');
        AppLog.exit(Layers.net, 'GET $host/user/balance', balance);
        return balance;
      }
      AppLog.exit(Layers.net, 'GET $host/user/balance', '无余额信息');
      return null;
    } on DioException catch (e) {
      AppLog.warn(Layers.llm, '_fetchBalance 不支持或失败，降级跳过：$e');
      return null; // 余额接口不支持时静默降级
    } catch (e, st) {
      AppLog.fail(Layers.llm, '_fetchBalance', e, st);
      return null;
    }
  }

  // ---------------- 工具方法 ----------------

  String _normalizeBaseUrl(String url) {
    var s = url.trim();
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  ConnectionTestResult? _validate(String baseUrl, String apiKey, String model) {
    if (baseUrl.isEmpty) {
      return ConnectionTestResult.failure('请先填写接口地址（Base URL）');
    }
    final uri = Uri.tryParse(baseUrl);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return ConnectionTestResult.failure(
        '接口地址格式不正确，示例：https://api.deepseek.com/v1',
      );
    }
    if (uri.scheme != 'https') {
      return ConnectionTestResult.failure('出于安全考虑，仅允许 HTTPS 接口地址');
    }
    if (uri.userInfo.isNotEmpty) {
      return ConnectionTestResult.failure('接口地址不允许包含用户信息（user@host）');
    }
    if (apiKey.trim().isEmpty) {
      return ConnectionTestResult.failure('请先填写 API Key');
    }
    if (model.trim().isEmpty) {
      return ConnectionTestResult.failure('请先填写模型名称，例如 deepseek-chat');
    }
    return null;
  }

  Map<String, dynamic> _asMap(dynamic v) {
    if (v is Map<String, dynamic>) return v;
    if (v is Map) return Map<String, dynamic>.from(v);
    if (v is String && v.isNotEmpty) {
      try {
        return jsonDecode(v) as Map<String, dynamic>;
      } catch (_) {
        return const {};
      }
    }
    return const {};
  }

  /// 把 Dio 异常翻译成人能看懂的提示
  String _friendlyError(DioException e) {
    final status = e.response?.statusCode;
    String? serverMsg;
    final data = e.response?.data;
    if (data != null) {
      final map = _asMap(data);
      final err = map['error'];
      if (err is Map && err['message'] != null) {
        serverMsg = err['message'].toString();
      } else if (map['message'] != null) {
        serverMsg = map['message'].toString();
      }
    }

    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
        return '连接超时：请检查网络或代理设置（当前超时 15 秒）';
      case DioExceptionType.receiveTimeout:
        return '响应超时：服务已连上但 60 秒内未返回结果，可稍后重试';
      case DioExceptionType.connectionError:
        return '网络连接失败：请检查设备网络、代理或域名可达性';
      case DioExceptionType.badCertificate:
        return 'SSL 证书校验失败：疑似中间人攻击或网络劫持';
      case DioExceptionType.badResponse:
        final hint = switch (status) {
          401 => 'API Key 无效、已过期或被撤销',
          402 => '账户余额不足，请充值后重试',
          403 => '该 Key 无权限访问此模型',
          404 => '接口地址或模型名不存在（404），请检查 Base URL 与模型名',
          422 => '请求参数不合法：模型名可能不正确',
          429 => '触发速率限制或被限流，请稍后重试',
          _ => '服务端返回错误',
        };
        return '$hint${status == null ? '' : '（HTTP $status）'}'
            '${serverMsg == null ? '' : '\n服务返回：$serverMsg'}';
      case DioExceptionType.cancel:
        return '请求已取消';
      case DioExceptionType.unknown:
      default:
        return '请求失败：${e.message ?? e.toString()}';
    }
  }
}

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../core/log.dart';
import '../models/llm_provider.dart';
import 'database_service.dart';
import 'domain_security_service.dart';

/// 第三方 API Key 安全存储服务
///
/// 安全策略：
/// - 密钥写入系统密钥链（Android Keystore / iOS Keychain / Windows 凭据管理器），
///   不落地明文、不进 SQLite、不进日志、不随备份导出（Android 已关闭自动备份除外）
/// - 保存配置时自动将服务商域名加入访问白名单，
///   否则请求会被 [DomainWhitelistInterceptor] 拦截
class ApiKeyService {
  ApiKeyService._();
  static final ApiKeyService instance = ApiKeyService._();

  static const _keyApiKey = 'llm_api_key';
  static const _keyProviderId = 'llm_provider_id';
  static const _keyBaseUrl = 'llm_base_url';
  static const _keyModel = 'llm_model';
  static const _keyUpdatedAt = 'llm_updated_at';

  // Android 默认使用 EncryptedSharedPreferences（Keystore 加密）；
  // iOS 使用 Keychain，Windows 使用凭据管理器
  static const FlutterSecureStorage _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(resetOnError: true),
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock),
    wOptions: WindowsOptions(useBackwardCompatibility: false),
  );

  /// 读取已保存配置（无配置时返回 null）
  Future<ApiKeyConfig?> load() async {
    AppLog.enter(Layers.apiKey, 'load');
    try {
      final values = await _storage.readAll();
      final key = values[_keyApiKey];
      if (key == null || key.isEmpty) {
        AppLog.exit(Layers.apiKey, 'load', '无已保存密钥');
        return null;
      }

      final providerId = values[_keyProviderId] ?? LlmProvider.deepseek.id;
      final provider = LlmProvider.byId(providerId);
      final storedBase = values[_keyBaseUrl] ?? '';
      final storedModel = values[_keyModel] ?? '';

      final ts = int.tryParse(values[_keyUpdatedAt] ?? '');

      final cfg = ApiKeyConfig(
        providerId: providerId,
        baseUrl: storedBase.isEmpty ? provider.baseUrl : storedBase,
        model: storedModel.isEmpty ? provider.defaultModel : storedModel,
        apiKey: key,
        updatedAt: ts == null ? null : DateTime.fromMillisecondsSinceEpoch(ts),
      );
      AppLog.exit(Layers.apiKey, 'load', '已加载：${provider.name}');
      return cfg;
    } catch (e, st) {
      // 密钥读取失败（密钥链异常等）不应导致崩溃，记日志后返回 null
      AppLog.fail(Layers.apiKey, 'load', e, st);
      return null;
    }
  }

  /// 保存配置，并同步白名单
  Future<void> save({
    required String providerId,
    required String baseUrl,
    required String model,
    required String apiKey,
  }) async {
    AppLog.enter(Layers.apiKey, 'save', providerId);
    try {
      final now = DateTime.now().millisecondsSinceEpoch;
      await _storage.write(key: _keyApiKey, value: apiKey.trim());
      await _storage.write(key: _keyProviderId, value: providerId);
      await _storage.write(key: _keyBaseUrl, value: baseUrl.trim());
      await _storage.write(key: _keyModel, value: model.trim());
      await _storage.write(key: _keyUpdatedAt, value: now.toString());

      // 域名加入白名单，避免被安全策略拦截
      final host = LlmProvider.hostOf(baseUrl);
      if (host.isNotEmpty) {
        await DatabaseService.instance.addWhitelistEntry(host);
        await DomainSecurityService.instance.refreshCache();
      }
      AppLog.exit(Layers.apiKey, 'save', '已加密保存至系统密钥链');
    } catch (e, st) {
      AppLog.fail(Layers.apiKey, 'save', e, st);
      rethrow;
    }
  }

  /// 密钥指纹（SHA-256 摘要的前 16 位十六进制）
  ///
  /// 用途：在不暴露任何明文的前提下，让用户确认「当前用的还是同一个密钥」
  ///（例如换了 Key 后指纹会变）。
  ///
  /// 安全说明：这是**单向摘要、不可反推**，仅用于展示与校验；
  /// 真正参与 API 鉴权的仍是密钥链中加密保存的明文密钥本身——
  /// 若改成"只存哈希"，将无法再用于调用第三方 API（服务端要求原始 Key）。
  Future<String?> fingerprint() async {
    try {
      final key = await _storage.read(key: _keyApiKey);
      if (key == null || key.isEmpty) return null;
      return sha256.convert(utf8.encode(key)).toString().substring(0, 16);
    } catch (e, st) {
      AppLog.fail(Layers.apiKey, 'fingerprint', e, st);
      return null;
    }
  }

  /// 删除密钥（保留服务商与地址，方便重新填写）
  Future<void> deleteKey() async {
    AppLog.enter(Layers.apiKey, 'deleteKey');
    try {
      await _storage.delete(key: _keyApiKey);
      AppLog.exit(Layers.apiKey, 'deleteKey');
    } catch (e, st) {
      AppLog.fail(Layers.apiKey, 'deleteKey', e, st);
      rethrow;
    }
  }

  /// 清空全部配置
  Future<void> clear() async {
    AppLog.enter(Layers.apiKey, 'clear');
    try {
      await _storage.deleteAll();
      AppLog.exit(Layers.apiKey, 'clear');
    } catch (e, st) {
      AppLog.fail(Layers.apiKey, 'clear', e, st);
      rethrow;
    }
  }
}

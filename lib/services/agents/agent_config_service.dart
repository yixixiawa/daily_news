import 'package:shared_preferences/shared_preferences.dart';

import '../../models/agent/agent_config.dart';

/// Agent 配置持久化（§7.2 B）。
/// 所有读取都经过 [AgentConfig.normalize] 硬上限夹取，防止篡改偏好绕过预算边界。
class AgentConfigService {
  // ignore: prefer_initializing_formals
  AgentConfigService({SharedPreferences? prefs}) : _prefs = prefs;

  static const key = 'agent_config_v1';

  final SharedPreferences? _prefs;

  Future<SharedPreferences> get _store async {
    final existing = _prefs;
    if (existing != null) return existing;
    return SharedPreferences.getInstance();
  }

  Future<AgentConfig> load() async {
    final raw = (await _store).getString(key);
    return raw == null ? AgentConfig.defaults : AgentConfig.fromJson(raw);
  }

  Future<AgentConfig> save(AgentConfig config) async {
    final normalized = config.normalize();
    await (await _store).setString(key, normalized.toJson());
    return normalized;
  }

  Future<AgentConfig> reset() async {
    await (await _store).remove(key);
    return AgentConfig.defaults;
  }
}

/// 第三方大模型服务商定义（均为 OpenAI 兼容协议）
///
/// 新增服务商只需在此追加常量，UI 与客户端会自动支持。
class LlmProvider {
  const LlmProvider({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.defaultModel,
    this.docsUrl,
    this.supportsBalanceQuery = false,
  });

  final String id;
  final String name;

  /// OpenAI 兼容接口根地址（不含 /v1 之后的路径）
  final String baseUrl;
  final String defaultModel;
  final String? docsUrl;

  /// 是否支持余额查询接口（GET /user/balance）
  final bool supportsBalanceQuery;

  static const deepseek = LlmProvider(
    id: 'deepseek',
    name: 'DeepSeek 深度求索',
    baseUrl: 'https://api.deepseek.com/v1',
    defaultModel: 'deepseek-chat',
    docsUrl: 'https://platform.deepseek.com/api-docs',
    supportsBalanceQuery: true,
  );

  static const moonshot = LlmProvider(
    id: 'moonshot',
    name: 'Moonshot 月之暗面（Kimi）',
    baseUrl: 'https://api.moonshot.cn/v1',
    defaultModel: 'moonshot-v1-8k',
    docsUrl: 'https://platform.moonshot.cn/docs',
    supportsBalanceQuery: true,
  );

  static const zhipu = LlmProvider(
    id: 'zhipu',
    name: '智谱 GLM',
    baseUrl: 'https://open.bigmodel.cn/api/paas/v4',
    defaultModel: 'glm-4-flash',
    docsUrl: 'https://open.bigmodel.cn/dev/howuse/model',
  );

  static const openai = LlmProvider(
    id: 'openai',
    name: 'OpenAI',
    baseUrl: 'https://api.openai.com/v1',
    defaultModel: 'gpt-4o-mini',
    docsUrl: 'https://platform.openai.com/docs',
  );

  static const doubao = LlmProvider(
    id: 'doubao',
    name: '豆包（火山方舟）',
    baseUrl: 'https://ark.cn-beijing.volces.com/api/v3',
    defaultModel: 'doubao-lite-32k',
    docsUrl: 'https://www.volcengine.com/docs/82379',
  );

  static const custom = LlmProvider(
    id: 'custom',
    name: '自定义（OpenAI 兼容）',
    baseUrl: '',
    defaultModel: '',
    docsUrl: null,
  );

  static const List<LlmProvider> presets = [
    deepseek,
    moonshot,
    zhipu,
    doubao,
    openai,
    custom,
  ];

  static LlmProvider byId(String id) => presets.firstWhere(
        (p) => p.id == id,
        orElse: () => deepseek,
      );

  /// 从 baseUrl 提取 host，用于域名白名单校验
  static String hostOf(String baseUrl) {
    final uri = Uri.tryParse(baseUrl);
    return uri?.host ?? '';
  }
}

/// 已保存的 API 配置
class ApiKeyConfig {
  const ApiKeyConfig({
    required this.providerId,
    required this.baseUrl,
    required this.model,
    required this.apiKey,
    required this.updatedAt,
  });

  final String providerId;
  final String baseUrl;
  final String model;
  final String apiKey;
  final DateTime? updatedAt;

  bool get hasKey => apiKey.isNotEmpty;

  LlmProvider get provider => LlmProvider.byId(providerId);

  /// 用于界面展示的脱敏密钥：sk-xxxx••••••••1234
  String get maskedKey {
    if (apiKey.length <= 10) return '••••••••';
    final head = apiKey.substring(0, 6);
    final tail = apiKey.substring(apiKey.length - 4);
    return '$head••••••••$tail';
  }
}

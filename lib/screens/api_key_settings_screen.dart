import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../core/log.dart';
import '../models/llm_provider.dart';
import '../services/api_key_service.dart';
import '../services/llm_client.dart';

/// 第三方 API Key 配置页：填写 → 测试连通性 → 加密保存
class ApiKeySettingsScreen extends StatefulWidget {
  const ApiKeySettingsScreen({super.key});

  @override
  State<ApiKeySettingsScreen> createState() => _ApiKeySettingsScreenState();
}

class _ApiKeySettingsScreenState extends State<ApiKeySettingsScreen> {
  final _baseUrlController = TextEditingController();
  final _modelController = TextEditingController();
  final _keyController = TextEditingController();
  final _formKey = GlobalKey<FormState>();
  final ScrollController _scrollController = ScrollController();

  late LlmProvider _provider;
  bool _obscureKey = true;
  bool _loading = true;
  bool _testing = false;
  bool _saving = false;
  bool _hasSavedKey = false;
  DateTime? _savedAt;

  ConnectionTestResult? _result;

  @override
  void initState() {
    super.initState();
    _provider = LlmProvider.deepseek;
    _load();
  }

  Future<void> _load() async {
    final config = await ApiKeyService.instance.load();
    if (!mounted) return;
    setState(() {
      if (config != null) {
        _provider = LlmProvider.byId(config.providerId);
        _baseUrlController.text = config.baseUrl;
        _modelController.text = config.model;
        _keyController.text = config.apiKey;
        _hasSavedKey = config.hasKey;
        _savedAt = config.updatedAt;
      } else {
        _baseUrlController.text = _provider.baseUrl;
        _modelController.text = _provider.defaultModel;
      }
      _loading = false;
    });
  }

  @override
  void dispose() {
    _baseUrlController.dispose();
    _modelController.dispose();
    _keyController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onProviderChanged(LlmProvider? p) {
    if (p == null) return;
    setState(() {
      _provider = p;
      // 切换服务商时自动填充默认地址与模型（自定义除外）
      if (p.id != LlmProvider.custom.id) {
        _baseUrlController.text = p.baseUrl;
        _modelController.text = p.defaultModel;
      }
      _result = null;
    });
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim();
    if (text == null || text.isEmpty || !mounted) return;
    setState(() => _keyController.text = text);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已从剪贴板粘贴 API Key')),
    );
  }

  Future<void> _test() async {
    FocusScope.of(context).unfocus();
    if (!_formKey.currentState!.validate()) return;
    AppLog.enter(Layers.ui, 'ApiKeySettings·测试连接');

    setState(() {
      _testing = true;
      _result = null;
    });

    final result = await LlmClient.instance.testConnection(
      baseUrl: _baseUrlController.text,
      apiKey: _keyController.text,
      model: _modelController.text,
    );

    if (!mounted) return;
    setState(() {
      _testing = false;
      _result = result;
    });
  }

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    if (!_formKey.currentState!.validate()) return;
    AppLog.enter(Layers.ui, 'ApiKeySettings·保存密钥');

    setState(() => _saving = true);
    await ApiKeyService.instance.save(
      providerId: _provider.id,
      baseUrl: _baseUrlController.text,
      model: _modelController.text,
      apiKey: _keyController.text,
    );
    if (!mounted) return;

    setState(() {
      _saving = false;
      _hasSavedKey = _keyController.text.trim().isNotEmpty;
      _savedAt = DateTime.now();
    });

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已加密保存到系统密钥链，并已将域名加入访问白名单')),
    );
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('删除已保存的 API Key？'),
            content: const Text('密钥将从系统密钥链中移除，之后生成日报需要重新填写。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('删除'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed) return;

    await ApiKeyService.instance.clear();
    if (!mounted) return;
    setState(() {
      _keyController.clear();
      _hasSavedKey = false;
      _savedAt = null;
      _result = null;
    });
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('API Key 已删除')));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('第三方 API Key')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Form(
              key: _formKey,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  // ---------- 当前状态 ----------
                  _StatusCard(
                    hasKey: _hasSavedKey,
                    savedAt: _savedAt,
                    providerName: _provider.name,
                  ),
                  const SizedBox(height: 20),

                  // ---------- 服务商 ----------
                  DropdownButtonFormField<LlmProvider>(
                    initialValue: _provider,
                    decoration: const InputDecoration(
                      labelText: '服务商',
                      prefixIcon: Icon(Icons.cloud_outlined),
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      for (final p in LlmProvider.presets)
                        DropdownMenuItem(value: p, child: Text(p.name)),
                    ],
                    onChanged: _onProviderChanged,
                  ),
                  const SizedBox(height: 16),

                  // ---------- Base URL ----------
                  TextFormField(
                    controller: _baseUrlController,
                    decoration: const InputDecoration(
                      labelText: '接口地址 Base URL',
                      hintText: 'https://api.deepseek.com/v1',
                      prefixIcon: Icon(Icons.link),
                      border: OutlineInputBorder(),
                    ),
                    keyboardType: TextInputType.url,
                    validator: (v) {
                      final s = v?.trim() ?? '';
                      if (s.isEmpty) return '请填写接口地址';
                      final uri = Uri.tryParse(s);
                      if (uri == null || uri.host.isEmpty) {
                        return '地址格式不正确';
                      }
                      if (uri.scheme != 'https') return '仅允许 HTTPS 地址';
                      return null;
                    },
                  ),
                  const SizedBox(height: 16),

                  // ---------- 模型 ----------
                  TextFormField(
                    controller: _modelController,
                    decoration: const InputDecoration(
                      labelText: '模型名称',
                      hintText: 'deepseek-chat',
                      prefixIcon: Icon(Icons.memory_outlined),
                      border: OutlineInputBorder(),
                    ),
                    validator: (v) =>
                        (v?.trim().isEmpty ?? true) ? '请填写模型名称' : null,
                  ),
                  const SizedBox(height: 16),

                  // ---------- API Key ----------
                  TextFormField(
                    controller: _keyController,
                    obscureText: _obscureKey,
                    enableSuggestions: false,
                    autocorrect: false,
                    decoration: InputDecoration(
                      labelText: 'API Key',
                      hintText: 'sk-xxxxxxxxxxxxxxxx',
                      prefixIcon: const Icon(Icons.vpn_key_outlined),
                      border: const OutlineInputBorder(),
                      suffixIcon: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: '从剪贴板粘贴',
                            icon: const Icon(Icons.content_paste_go),
                            onPressed: _pasteFromClipboard,
                          ),
                          IconButton(
                            tooltip: _obscureKey ? '显示密钥' : '隐藏密钥',
                            icon: Icon(_obscureKey
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined),
                            onPressed: () =>
                                setState(() => _obscureKey = !_obscureKey),
                          ),
                        ],
                      ),
                    ),
                    validator: (v) =>
                        (v?.trim().isEmpty ?? true) ? '请填写 API Key' : null,
                  ),

                  const SizedBox(height: 24),

                  // ---------- 操作按钮 ----------
                  FilledButton.icon(
                    onPressed: _testing ? null : _test,
                    icon: _testing
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.wifi_tethering),
                    label: Text(_testing ? '正在测试连接…' : '测试连接'),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _saving ? null : _save,
                          icon: const Icon(Icons.lock_outline),
                          label: const Text('加密保存'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _hasSavedKey ? _delete : null,
                          icon: const Icon(Icons.delete_outline),
                          label: const Text('删除密钥'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: theme.colorScheme.error,
                          ),
                        ),
                      ),
                    ],
                  ),

                  const SizedBox(height: 20),

                  // ---------- 测试结果 ----------
                  if (_result != null) _ResultCard(result: _result!),

                  const SizedBox(height: 20),

                  // ---------- 安全说明 ----------
                  _SecurityNotice(provider: _provider),
                ],
              ),
            ),
    );
  }
}

/// 当前保存状态卡片
class _StatusCard extends StatelessWidget {
  const _StatusCard({
    required this.hasKey,
    required this.savedAt,
    required this.providerName,
  });

  final bool hasKey;
  final DateTime? savedAt;
  final String providerName;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = hasKey ? theme.colorScheme.primary : theme.colorScheme.error;
    return Card(
      color: hasKey
          ? theme.colorScheme.primaryContainer.withValues(alpha: 0.5)
          : theme.colorScheme.errorContainer.withValues(alpha: 0.5),
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Icon(hasKey ? Icons.verified_outlined : Icons.key_off_outlined,
                color: color),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    hasKey ? '已配置：$providerName' : '尚未配置 API Key',
                    style: theme.textTheme.titleSmall
                        ?.copyWith(fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    savedAt == null
                        ? '填写下方信息并测试连接后保存'
                        : '保存时间 ${DateFormat('yyyy-MM-dd HH:mm').format(savedAt!)}',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 测试结果卡片
class _ResultCard extends StatelessWidget {
  const _ResultCard({required this.result});

  final ConnectionTestResult result;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ok = result.success;
    final bg = ok
        ? theme.colorScheme.primaryContainer.withValues(alpha: 0.45)
        : theme.colorScheme.errorContainer.withValues(alpha: 0.55);
    final fg = ok
        ? theme.colorScheme.onPrimaryContainer
        : theme.colorScheme.onErrorContainer;

    return Card(
      color: bg,
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(ok ? Icons.check_circle_outline : Icons.error_outline,
                    color: fg),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    ok ? '连接成功' : '连接失败',
                    style: theme.textTheme.titleSmall
                        ?.copyWith(fontWeight: FontWeight.bold, color: fg),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (ok) ...[
              _InfoRow(label: '接口延迟', value: '${result.latencyMs} ms'),
              _InfoRow(label: '响应模型', value: result.model ?? '-'),
              if (result.balance != null && result.balance!.isNotEmpty)
                _InfoRow(label: '账户余额', value: result.balance!),
              if (result.usage != null)
                _InfoRow(
                  label: '本次消耗',
                  value: 'prompt ${result.usage!['prompt_tokens'] ?? '-'} / '
                      'completion ${result.usage!['completion_tokens'] ?? '-'} / '
                      'total ${result.usage!['total_tokens'] ?? '-'} tokens',
                ),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surface.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '模型回复：${result.reply ?? '-'}',
                  style: theme.textTheme.bodySmall,
                ),
              ),
            ] else ...[
              Text(
                result.message,
                style: theme.textTheme.bodyMedium?.copyWith(color: fg),
              ),
              if (result.statusCode != null) ...[
                const SizedBox(height: 8),
                _InfoRow(label: 'HTTP 状态', value: '${result.statusCode}'),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 80,
            child: Text(label,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ),
          Expanded(
            child: Text(value,
                style: theme.textTheme.bodySmall
                    ?.copyWith(fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
  }
}

/// 安全说明
class _SecurityNotice extends StatelessWidget {
  const _SecurityNotice({required this.provider});

  final LlmProvider provider;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('安全说明',
            style: theme.textTheme.titleSmall?.copyWith(
              color: theme.colorScheme.primary,
              fontWeight: FontWeight.bold,
            )),
        const SizedBox(height: 8),
        const _Bullet(text: '密钥加密保存在系统密钥链中（Android Keystore / iOS Keychain / Windows 凭据管理器），不写入数据库、不进日志'),
        const _Bullet(text: '所有请求均经过域名白名单校验，保存配置时会自动登记该服务商域名'),
        const _Bullet(text: '仅允许 HTTPS 接口，禁止 IP 直连、非常规端口与形似钓鱼域名'),
        const _Bullet(text: '测试请求仅发送极短文本（max_tokens=16），Token 消耗可忽略'),
        if (provider.docsUrl != null) ...[
          const SizedBox(height: 8),
          Text('官方文档：${provider.docsUrl}',
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        ],
      ],
    );
  }
}

class _Bullet extends StatelessWidget {
  const _Bullet({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('· '),
          Expanded(
            child: Text(text,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ),
        ],
      ),
    );
  }
}

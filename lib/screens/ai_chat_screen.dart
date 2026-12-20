import 'package:flutter/material.dart';

import '../core/log.dart';
import '../models/daily_report.dart';
import '../services/api_key_service.dart';
import '../services/llm_client.dart';

/// AI 对话页：围绕当前日报内容提问（接入已配置的第三方大模型）
class AiChatScreen extends StatefulWidget {
  const AiChatScreen({super.key, this.report});

  final DailyReport? report;

  @override
  State<AiChatScreen> createState() => _AiChatScreenState();
}

class _AiChatScreenState extends State<AiChatScreen> {
  final _messages = <_ChatMessage>[];
  final _controller = TextEditingController();
  final _scroll = ScrollController();
  bool _thinking = false;
  bool _hasKey = false;

  @override
  void initState() {
    super.initState();
    _checkKey();
    _messages.add(_ChatMessage(
      role: _Role.assistant,
      text: widget.report == null
          ? '你好！我可以围绕你的日报内容回答问题。'
          : '你好！我已经读到《${widget.report!.title}》，你可以问我其中的新闻背景、细节或延伸话题。',
    ));
  }

  Future<void> _checkKey() async {
    final cfg = await ApiKeyService.instance.load();
    if (!mounted) return;
    setState(() => _hasKey = cfg != null && cfg.hasKey);
  }

  @override
  void dispose() {
    _controller.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _controller.text.trim();
    if (text.isEmpty || _thinking) return;
    AppLog.enter(Layers.ui, 'AiChat·发送消息', text.length > 20 ? text.substring(0, 20) : text);
    _controller.clear();
    setState(() {
      _messages.add(_ChatMessage(role: _Role.user, text: text));
      _thinking = true;
    });
    _scrollToEnd();

    final cfg = await ApiKeyService.instance.load();
    if (cfg == null || !cfg.hasKey) {
      if (!mounted) return;
      setState(() {
        _hasKey = false;
        _thinking = false;
        _messages.add(const _ChatMessage(
          role: _Role.assistant,
          text: '尚未配置 API Key，请先到「设置 → 第三方 API Key」填写服务商与密钥。',
        ));
      });
      return;
    }

    final context = widget.report == null
        ? '（无指定日报）'
        : '日报标题：${widget.report!.title}\n摘要：${widget.report!.summary}\n正文：\n${widget.report!.content}';

    final prompt = '''
以下是用户的一份个性化日报内容，请基于它回答用户的问题。
仅使用日报提供的信息作答，信息不足时如实说明，不要编造。

==== 日报内容 ====
$context
==== 日报内容结束 ====

用户问题：$text
''';

    try {
      final reply = await LlmClient.instance.complete(
        baseUrl: cfg.baseUrl,
        apiKey: cfg.apiKey,
        model: cfg.model,
        prompt: prompt,
        maxTokens: 1024,
        temperature: 0.5,
      );
      if (!mounted) return;
      setState(() => _messages.add(_ChatMessage(
          role: _Role.assistant, text: reply.trim().isEmpty ? '（暂无回复）' : reply.trim())));
    } catch (e) {
      if (!mounted) return;
      setState(() => _messages.add(_ChatMessage(
          role: _Role.assistant, text: '调用失败：$e')));
    } finally {
      if (mounted) setState(() => _thinking = false);
      _scrollToEnd();
    }
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(_scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('AI 对话')),
      body: Column(
        children: [
          if (!_hasKey)
            Container(
              color: theme.colorScheme.errorContainer,
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  Icon(Icons.warning_amber_rounded,
                      color: theme.colorScheme.onErrorContainer),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '未配置 API Key，对话功能暂不可用',
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: theme.colorScheme.onErrorContainer),
                    ),
                  ),
                ],
              ),
            ),
          Expanded(
            child: ListView.builder(
              controller: _scroll,
              padding: const EdgeInsets.all(12),
              itemCount: _messages.length,
              itemBuilder: (ctx, i) {
                final m = _messages[i];
                final isUser = m.role == _Role.user;
                return Align(
                  alignment:
                      isUser ? Alignment.centerRight : Alignment.centerLeft,
                  child: Container(
                    margin: const EdgeInsets.symmetric(vertical: 4),
                    padding: const EdgeInsets.all(12),
                    constraints: BoxConstraints(
                        maxWidth: MediaQuery.of(context).size.width * 0.8),
                    decoration: BoxDecoration(
                      color: isUser
                          ? theme.colorScheme.primary
                          : theme.colorScheme.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      m.text,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: isUser
                            ? theme.colorScheme.onPrimary
                            : theme.colorScheme.onSurface,
                        height: 1.5,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          if (_thinking)
            const Padding(
              padding: EdgeInsets.all(8),
              child: LinearProgressIndicator(),
            ),
          Padding(
            padding: EdgeInsets.only(
              left: 12,
              right: 12,
              bottom: 12 + MediaQuery.of(context).viewInsets.bottom,
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _controller,
                    decoration: const InputDecoration(
                      hintText: '就这份日报提问…',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onSubmitted: (_) => _send(),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  onPressed: _send,
                  icon: const Icon(Icons.send),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

enum _Role { user, assistant }

class _ChatMessage {
  const _ChatMessage({required this.role, required this.text});
  final _Role role;
  final String text;
}

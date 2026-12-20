import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/log.dart';

/// 本地运行日志查看页（用户日志的"可读版本"）
///
/// 说明：这里展示的是**本机**分层调用日志（app_debug.log），
/// 用于排查「哪一层出错」。多设备云同步需要服务端，当前不具备条件，
/// 因此日志仅落在本机，可复制后自行发送。
class LogViewerScreen extends StatefulWidget {
  const LogViewerScreen({super.key});

  @override
  State<LogViewerScreen> createState() => _LogViewerScreenState();
}

class _LogViewerScreenState extends State<LogViewerScreen> {
  String _content = '';
  bool _loading = true;
  String? _path;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final text = await AppLog.readLog(maxLines: 500);
    if (!mounted) return;
    setState(() {
      _content = text;
      _path = AppLog.logFile?.path;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lines = _content.isEmpty
        ? const <String>[]
        : _content.split('\n').where((l) => l.isNotEmpty).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('运行日志'),
        actions: [
          IconButton(
            tooltip: '复制全部',
            icon: const Icon(Icons.copy_all_outlined),
            onPressed: _content.isEmpty
                ? null
                : () async {
                    await Clipboard.setData(ClipboardData(text: _content));
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('日志已复制到剪贴板')),
                    );
                  },
          ),
          IconButton(
            tooltip: '清空日志',
            icon: const Icon(Icons.delete_sweep_outlined),
            onPressed: () async {
              AppLog.clearLog();
              await _load();
            },
          ),
          IconButton(
            tooltip: '刷新',
            icon: const Icon(Icons.refresh),
            onPressed: _load,
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            margin: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: theme.colorScheme.secondaryContainer.withValues(alpha: 0.6),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.info_outline, size: 18),
                    const SizedBox(width: 8),
                    Text('日志说明',
                        style: theme.textTheme.titleSmall
                            ?.copyWith(fontWeight: FontWeight.bold)),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '仅保存本机的分层调用记录（最多展示最近 500 行，最新在上）。'
                  '出现问题时请重点搜索 [ERROR] 行，方括号内即为出错层级：'
                  'UI / STATE / SVC·AI / SVC·DB / SVC·LLM / SVC·KEY 等。',
                  style: theme.textTheme.bodySmall?.copyWith(height: 1.5),
                ),
                if (_path != null) ...[
                  const SizedBox(height: 6),
                  Text('文件：$_path',
                      style: theme.textTheme.labelSmall
                          ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                ],
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : lines.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            '暂无日志。日志文件仅在调试模式下写入；'
                            '正式发布包默认关闭文件日志以减少磁盘写入。',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyMedium?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant),
                          ),
                        ),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                        itemCount: lines.length,
                        itemBuilder: (context, i) {
                          final line = lines[i];
                          final isError = line.contains('[ERROR]');
                          final isWarn = line.contains('[WARN]');
                          final color = isError
                              ? theme.colorScheme.error
                              : isWarn
                                  ? theme.colorScheme.tertiary
                                  : theme.colorScheme.onSurfaceVariant;
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: SelectableText(
                              line,
                              style: theme.textTheme.labelSmall?.copyWith(
                                fontFamily: 'monospace',
                                color: color,
                                height: 1.4,
                              ),
                            ),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }
}

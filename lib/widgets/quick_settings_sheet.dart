import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/log.dart';
import '../providers/app_state.dart';
import '../screens/log_viewer_screen.dart';
import '../screens/whitelist_screen.dart';
import '../services/preferences_service.dart';
import '../services/tts_service.dart';

/// 通用设置弹窗（底部 sheet，竖屏优先）
///
/// 把最常用的阅读/生成开关集中在一个入口，避免用户进设置页翻找：
/// 输出详略、语音播报、立即刷新、缓存清理、白名单与日志查看。
void showQuickSettingsSheet(BuildContext context) {
  AppLog.enter(Layers.ui, 'Home·快速设置弹窗');
  showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (_) => const QuickSettingsSheet(),
  );
}

class QuickSettingsSheet extends StatelessWidget {
  const QuickSettingsSheet({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = context.watch<AppState>();

    return SafeArea(
      child: ConstrainedBox(
        // 竖屏下限制弹窗最大高度，内容超出时内部滚动，避免顶满整屏
        constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.85),
        child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('快速设置',
                style: theme.textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.bold)),
            const SizedBox(height: 12),

            // ---------- 输出详略 ----------
            Text('日报输出', style: theme.textTheme.labelLarge),
            const SizedBox(height: 8),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(
                  value: ReportDetailLevel.brief,
                  icon: Icon(Icons.compress_outlined),
                  label: Text('精简 · 只看要点'),
                ),
                ButtonSegment(
                  value: ReportDetailLevel.detailed,
                  icon: Icon(Icons.article_outlined),
                  label: Text('详细 · 完整正文'),
                ),
              ],
              selected: {state.detailLevel},
              onSelectionChanged: (v) =>
                  context.read<AppState>().setDetailLevel(v.first),
            ),
            const SizedBox(height: 16),

            // ---------- 语音播报 ----------
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              secondary: const Icon(Icons.record_voice_over_outlined),
              title: const Text('生成后自动语音播报'),
              subtitle: const Text('日报生成完毕即朗读摘要'),
              value: state.autoTts,
              onChanged: (v) => context.read<AppState>().setAutoTts(v),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: ValueListenableBuilder<bool>(
                valueListenable: TtsService.instance.speaking,
                builder: (_, speaking, _) =>
                    Icon(speaking ? Icons.stop_circle : Icons.volume_up),
              ),
              title: const Text('朗读今日日报'),
              subtitle: const Text('仅本地合成，不联网、不上传'),
              onTap: () async {
                final tts = TtsService.instance;
                if (tts.isSpeaking) {
                  await tts.stop();
                  return;
                }
                final r = state.todayReport;
                if (r == null) return;
                await tts.speak('${r.title}。${r.summary}');
              },
            ),
            const Divider(),

            // ---------- 生成与缓存 ----------
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.refresh),
              title: const Text('重新生成今日日报'),
              subtitle: const Text('忽略本地缓存，重新调用 AI'),
              onTap: () {
                Navigator.pop(context);
                context.read<AppState>().generateTodayReport(forceRefresh: true);
              },
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.download_for_offline_outlined),
              title: const Text('后台预加载今日日报'),
              onTap: () {
                Navigator.pop(context);
                context.read<AppState>().triggerPreload();
              },
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.cached_outlined),
              title: const Text('清除生成缓存'),
              subtitle: Text('当前 ${state.cacheCount} 条'),
              onTap: () async {
                await context.read<AppState>().clearCache();
                if (context.mounted) Navigator.pop(context);
              },
            ),
            const Divider(),

            // ---------- 数据与安全 / 诊断 ----------
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.verified_user_outlined),
              title: const Text('域名白名单（数据与安全）'),
              subtitle: Text('共 ${state.whitelist.length} 条规则'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                Navigator.pop(context);
                Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => const WhitelistScreen()),
                );
              },
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.bug_report_outlined),
              title: const Text('运行日志'),
              subtitle: const Text('查看分层调用日志，定位出错层级'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                Navigator.pop(context);
                Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (_) => const LogViewerScreen()),
                );
              },
            ),
            const SizedBox(height: 8),
            Text(
              '历史日报保留：${formatRetentionDays(state.retentionDays)}'
              '（可在设置页修改）',
              textAlign: TextAlign.center,
              style: theme.textTheme.labelSmall
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        ),
        ),
      ),
    );
  }
}

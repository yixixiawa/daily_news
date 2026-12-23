import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/responsive.dart';
import '../providers/source_state.dart';
import '../widgets/source_card.dart';
import '../widgets/source_editor.dart';
import 'raw_articles_screen.dart';
import 'source_detail_screen.dart';

class SourceManagementScreen extends StatefulWidget {
  const SourceManagementScreen({super.key});

  @override
  State<SourceManagementScreen> createState() => _SourceManagementScreenState();
}

class _SourceManagementScreenState extends State<SourceManagementScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<SourceState>().load();
    });
  }

  Future<void> _add() async {
    final draft = await showDialog<SourceDraft>(
      context: context,
      builder: (_) => const SourceEditorSheet(),
    );
    if (draft == null || !mounted) return;
    try {
      await context.read<SourceState>().createSource(
        name: draft.name,
        url: draft.url,
        description: draft.description,
        endpointType: draft.endpointType,
        sourceEnabled: draft.enabled,
      );
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('信息源已保存')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('保存失败：$e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<SourceState>();
    return Scaffold(
      appBar: AppBar(
        title: const Text('信息源管理'),
        actions: [
          IconButton(
            tooltip: '查看原始文章',
            icon: const Icon(Icons.article_outlined),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const RawArticlesScreen()),
            ),
          ),
        ],
      ),
      body: Center(child: Responsive.maxWidth(context, child: _body(state))),
      floatingActionButton: state.mutating
          ? null
          : FloatingActionButton.extended(
              onPressed: _add,
              icon: const Icon(Icons.add),
              label: const Text('添加信息源'),
            ),
    );
  }

  Widget _body(SourceState state) {
    if (state.loading && state.sources.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (state.error != null && state.sources.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('信息源加载失败'),
            Text('${state.error}'),
            FilledButton(onPressed: state.load, child: const Text('重试')),
          ],
        ),
      );
    }
    if (state.sources.isEmpty) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.rss_feed, size: 56),
            SizedBox(height: 16),
            Text('还没有信息源'),
            Text('添加你信任的网站，可配置多个独立入口'),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: state.load,
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
        itemCount: state.sources.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) {
            return Card(
              color: Theme.of(context).colorScheme.secondaryContainer,
              child: const ListTile(
                leading: Icon(Icons.info_outline),
                subtitle: Text(
                  '信息源用于描述“从哪里获取”。添加来源不会自动加入域名安全白名单；'
                  '可进入来源详情执行真实采集，原始文章独立于 AI 日报保存。',
                ),
              ),
            );
          }
          final source = state.sources[index - 1];
          return SourceCard(
            source: source,
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) =>
                    SourceDetailScreen(sourceId: source.source.sourceId),
              ),
            ),
          );
        },
      ),
    );
  }
}

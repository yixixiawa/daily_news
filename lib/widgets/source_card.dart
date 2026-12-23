import 'package:flutter/material.dart';

import '../models/source_registry.dart';

const sourceTypeLabels = {
  'rss': 'RSS',
  'atom': 'Atom',
  'webpage': '普通网页',
  'sitemap': 'Sitemap',
  'mixed': '多入口',
};

class SourceCard extends StatelessWidget {
  const SourceCard({super.key, required this.source, this.onTap});

  final SourceWithEndpoints source;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        onTap: onTap,
        leading: CircleAvatar(
          child: Icon(switch (source.source.sourceType) {
            'rss' => Icons.rss_feed,
            'sitemap' => Icons.account_tree,
            _ => Icons.language,
          }),
        ),
        title: Text(source.source.name),
        subtitle: Text(
          '${source.source.baseDomain}\n${source.endpoints.length} 个入口 · '
          '${source.enabledEndpointCount} 个启用',
          maxLines: 3,
        ),
        isThreeLine: true,
        trailing: source.source.enabled
            ? const Chip(label: Text('已启用'))
            : const Chip(label: Text('已暂停')),
      ),
    );
  }
}

String formatSourceTime(DateTime time) =>
    '${time.year}-${_two(time.month)}-${_two(time.day)} '
    '${_two(time.hour)}:${_two(time.minute)}';

String _two(int value) => value.toString().padLeft(2, '0');

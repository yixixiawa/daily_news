import 'dart:convert';

import 'package:crypto/crypto.dart';

/// 日报中的一条新闻条目（由 Markdown 正文结构化解析而来）
///
/// 存在意义：日报正文是一整块 Markdown，UI 无法按"条"展示、跳转与收藏。
/// [NewsItem] 把正文切成可路由、可朗读、可跳转来源的最小单元，
/// 详情页通过 [NewsItem.id] 定位（跨页面传 id 再回查，避免传大字符串）。
class NewsItem {
  NewsItem({
    required this.id,
    required this.category,
    required this.title,
    required this.summary,
    required this.body,
    required this.index,
    this.url,
    this.sourceHost,
    this.sourceLabel,
    this.keywords = const [],
  });

  /// 稳定 id：由「分类 + 标题」生成，同一条新闻跨刷新保持一致
  final String id;
  /// 所属小节（对应正文中的 `## 小标题`）
  final String category;
  /// 条目标题（优先取加粗段 / 首句）
  final String title;
  /// 一句话要点（精简模式展示）
  final String summary;
  /// 完整正文片段（Markdown，详情页渲染）
  final String body;
  /// 在整篇日报中的序号（用于展示「第 n 条」）
  final int index;
  /// 条目中提取到的来源链接（可能为 null）
  final String? url;
  /// 来源网站域名（如 people.com.cn），用于卡片上标注「从哪来的」
  final String? sourceHost;
  /// 来源原始标注（可能是完整链接或媒体名）
  final String? sourceLabel;
  /// 命中的用户关注关键词
  final List<String> keywords;

  /// 是否含可跳转的来源链接
  bool get hasUrl => url != null && url!.isNotEmpty;

  /// 是否知道这条内容来自哪个网站
  bool get hasSource =>
      (sourceLabel != null && sourceLabel!.isNotEmpty) ||
      (sourceHost != null && sourceHost!.isNotEmpty);

  /// 展示用的来源名（优先域名，其次原始标注）
  String get sourceDisplay =>
      (sourceHost?.isNotEmpty == true ? sourceHost! : sourceLabel) ?? '';

  /// 摘要是否与标题不同 —— 为 false 时卡片只显示标题，避免重复
  bool get hasDistinctSummary {
    final t = title.trim();
    final s = summary.trim();
    if (s.isEmpty || t.isEmpty) return false;
    return s != t && !s.startsWith(t) && !t.startsWith(s);
  }

  /// 详情页朗读用的完整文案
  String get speechText =>
      '${category.isEmpty ? '' : '$category。'}$title。'
      '${hasDistinctSummary ? summary : stripBodyForSpeech()}';

  /// 朗读回退：标题之外没有独立摘要时，读正文（去掉来源标注）
  String stripBodyForSpeech() => body
      .replaceAll(RegExp(r'来源\s*[:：][^\s，,。;；)）】]*'), '')
      .replaceAll(RegExp(r'https?://\S+'), '')
      .replaceAll(RegExp(r'[*`>#\-]'), '')
      .trim();

  static String makeId(String category, String title) => md5
      .convert(utf8.encode('$category|$title'))
      .toString()
      .substring(0, 12);

  @override
  String toString() => 'NewsItem($index, $category, $title)';
}

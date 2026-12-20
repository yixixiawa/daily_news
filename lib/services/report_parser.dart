import '../models/daily_report.dart';
import '../models/news_item.dart';

/// 把日报的 Markdown 正文解析为结构化新闻条目 [NewsItem]
///
/// 解析规则（对 AI 输出的容错设计）：
/// 1. 以 `## 小标题` 划分分类；没有小标题时统一归入「今日要闻」；
/// 2. 分类内优先按列表符号（`- ` `* ` `1. `）切条；
///    没有列表符号时退化为按空行分段；
/// 3. 标题优先取 `**加粗**` 内容，其次取首句；
/// 4. 摘要 = 去掉 Markdown 标记后的首句（≤ 80 字），用于精简模式；
/// 5. 自动提取条目中的 http(s) 链接作为来源。
class ReportParser {
  ReportParser._();

  static final RegExp _urlRe =
      RegExp(r'https?://[^\s)）】>"]+', caseSensitive: false);
  static final RegExp _bulletRe = RegExp(r'^(?:[-*]\s|\d+[.)]\s)');
  static final RegExp _headingRe = RegExp(r'^#{1,6}\s');
  /// 条目的显式来源标注：「来源：xxx.com」/「来源: xxx.com」
  static final RegExp _sourceHintRe = RegExp(
      r'来源\s*[:：]\s*([^\s，,。;；)）】]+)',
      caseSensitive: false);
  static final RegExp _hostLikeRe =
      RegExp(r'\b(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,24}\b',
          caseSensitive: false);

  /// 解析整篇日报；正文为空时返回空列表（调用方需自行兜底）
  static List<NewsItem> parse(DailyReport report) {
    final content = report.content;
    if (content.trim().isEmpty) return const [];

    final sections = _splitSections(content);
    final items = <NewsItem>[];

    for (final section in sections) {
      for (final raw in _splitEntries(section.lines)) {
        final body = raw.trim();
        if (body.isEmpty) continue;
        final plain = stripMarkdown(body);
        if (plain.isEmpty) continue;

        final title = _extractTitle(body, plain);
        final summary = _extractSummary(title, plain);
        final url = _urlRe.firstMatch(body)?.group(0);
        // 来源归属：条目自带链接 > 日报 sources 中命中的 > 兜底 null
        final source = _resolveSource(report, body, plain, items.length);

        items.add(NewsItem(
          id: NewsItem.makeId(section.category, title),
          category: section.category,
          title: title,
          summary: summary,
          body: body,
          index: items.length,
          url: url,
          sourceHost: source.host,
          sourceLabel: source.label,
          keywords: report.keywords
              .where((k) => k.isNotEmpty && plain.contains(k))
              .toList(),
        ));
      }
    }
    return items;
  }

  /// 归属来源：让每条新闻都能回答「这条是从哪个网站来的」
  static ({String? host, String? label}) _resolveSource(
      DailyReport report, String body, String plain, int index) {
    // 1) 条目正文里自带链接
    final m = _urlRe.firstMatch(body);
    if (m != null) {
      final host = Uri.tryParse(m.group(0)!)?.host;
      if (host != null && host.isNotEmpty) {
        return (host: host.toLowerCase(), label: host.toLowerCase());
      }
    }
    // 2) 条目里写了「（来源：xxx.com）」——优先用这个显式标注
    final declared = _sourceHintRe.firstMatch(plain);
    if (declared != null) {
      final v = declared.group(1)!.trim();
      return (host: _hostOf(v), label: v);
    }
    // 3) 日报级 sources 中，找与条目文本有交集的那个（域名或媒体名出现在条目里）
    for (final s in report.sources) {
      final host = _hostOf(s);
      if (host != null && plain.toLowerCase().contains(host)) {
        return (host: host, label: s);
      }
      if (s.trim().isNotEmpty && plain.contains(s.trim())) {
        return (host: host, label: s.trim());
      }
    }
    // 4) 兜底：按条目顺序对应 sources（AI 被要求按顺序给出来源）
    if (report.sources.isNotEmpty) {
      final s = report.sources[index % report.sources.length];
      return (host: _hostOf(s), label: s);
    }
    return (host: null, label: null);
  }

  /// 从来源字符串中提取 host（支持完整 URL、裸域名、媒体名）
  static String? _hostOf(String value) {
    final v = value.trim();
    if (v.isEmpty) return null;
    if (v.startsWith('http://') || v.startsWith('https://')) {
      return Uri.tryParse(v)?.host.toLowerCase();
    }
    if (_hostLikeRe.hasMatch(v)) {
      return _hostLikeRe.firstMatch(v)!.group(0)!.toLowerCase();
    }
    return null;
  }

  /// 按 `## ` 划分小节
  static List<_Section> _splitSections(String content) {
    final sections = <_Section>[];
    var category = '今日要闻';
    final buf = <String>[];

    void flush() {
      if (buf.isNotEmpty) {
        sections.add(_Section(category, List<String>.from(buf)));
        buf.clear();
      }
    }

    for (final line in content.split('\n')) {
      var l = line.trimRight();
      // 跳过分隔线与引用块标记行
      if (l.trim().isEmpty || RegExp(r'^\s*(---|\*\*\*|___)\s*$').hasMatch(l)) {
        buf.add('');
        continue;
      }
      if (l.startsWith('## ')) {
        flush();
        category = l.substring(3).trim();
        continue;
      }
      if (_headingRe.hasMatch(l)) {
        // # / ### 等其它级别标题：当作普通文本保留，避免丢失内容
        l = l.replaceFirst(_headingRe, '');
      }
      buf.add(l);
    }
    flush();
    return sections;
  }

  /// 小节内切条：优先列表符号，其次空行分段
  static List<String> _splitEntries(List<String> lines) {
    final bullets = <int>[];
    for (var i = 0; i < lines.length; i++) {
      if (_bulletRe.hasMatch(lines[i].trimLeft())) bullets.add(i);
    }

    final blocks = <StringBuffer>[];
    if (bullets.length >= 2) {
      for (var b = 0; b < bullets.length; b++) {
        final start = bullets[b];
        final end = b + 1 < bullets.length ? bullets[b + 1] : lines.length;
        blocks.add(StringBuffer(lines.sublist(start, end).join('\n')));
      }
    } else {
      var cur = StringBuffer();
      for (final line in lines) {
        if (line.trim().isEmpty) {
          if (cur.isNotEmpty) {
            blocks.add(cur);
            cur = StringBuffer();
          }
        } else {
          if (cur.isNotEmpty) cur.writeln();
          cur.write(line);
        }
      }
      if (cur.isNotEmpty) blocks.add(cur);
    }
    return blocks.map((b) => b.toString()).toList();
  }

  /// 标题：优先 `**加粗**`，否则取首个子句。
  ///
  /// 注意：标题是**短语式**的（不带句号、≤ 24 字），
  /// 与摘要（完整说明）必须不同 —— 早期实现把两者都取成"首句"，
  /// 导致卡片上标题与内容一字不差地重复。
  static String _extractTitle(String body, String plain) {
    final bold = RegExp(r'\*\*(.+?)\*\*').firstMatch(body);
    if (bold != null) {
      final t = _stripTailPunct(bold.group(1)!.trim());
      if (t.isNotEmpty) return t.length <= 40 ? t : '${t.substring(0, 39)}…';
    }
    // 取第一个"子句"：优先在句读处断开，保证标题是短语而非整句
    final first = plain
        .split(RegExp(r'[。！？!?\n，,；;：:—-]'))
        .map((e) => e.trim())
        .firstWhere((e) => e.isNotEmpty, orElse: () => plain.trim());
    final t = _stripTailPunct(first);
    if (t.isEmpty) return _stripTailPunct(plain.trim());
    if (t.length <= 24) return t;
    return '${t.substring(0, 23)}…';
  }

  /// 摘要：标题之后的**具体内容**，最多 100 字。
  ///
  /// 若标题后没有更多信息（如条目只有一句话），则回退为整条文本，
  /// 由 UI 通过 [NewsItem.hasDistinctSummary] 判断是否重复展示。
  static String _extractSummary(String title, String plain) {
    final s = plain.replaceAll('\n', ' ').trim();
    // 去掉标题前缀后，剩余部分是真正的"内容"
    final idx = s.indexOf(title);
    var rest = idx >= 0 ? s.substring(idx + title.length) : s;
    // 去掉「来源：xxx」标注，来源另在卡片底部单独展示
    rest = rest.replaceAll(_sourceHintRe, '').replaceAll(_urlRe, '');
    rest = rest.replaceAll(RegExp(r'^[：:，,、\-\s（(]+'), '').trim();

    final content = rest.length >= 6 ? rest : s;
    if (content.length <= 100) {
      // 全是标点等无效内容时原样返回，避免摘要变空
      return _stripTailPunct(content).trim().isEmpty ? content : content;
    }
    final cut = content.substring(0, 100);
    final stop = cut.lastIndexOf(RegExp(r'[。！？；;]'));
    return stop > 40 ? cut.substring(0, stop + 1) : '$cut…';
  }

  /// 去掉标题/摘要结尾的标点
  static String _stripTailPunct(String s) =>
      s.replaceAll(RegExp(r'[。！？!?，,；;：:\s]+$'), '');

  /// 去掉常见 Markdown 标记，得到纯文本（用于摘要、朗读、关键词匹配）
  static String stripMarkdown(String src) {
    var s = src;
    // 注意：带捕获组的替换必须用 replaceAllMapped —— replaceAll 不解析 `$1`，
    // 会把分组引用原样输出成字面量 "$1"，污染摘要与朗读文本。
    s = s.replaceAll(RegExp(r'!\[[^\]]*\]\([^)]*\)'), ''); // 图片
    s = s.replaceAllMapped(
        RegExp(r'\[([^\]]*)\]\([^)]*\)'), (m) => m.group(1) ?? ''); // 链接
    s = s.replaceAllMapped(
        RegExp(r'\*\*([^*]*)\*\*'), (m) => m.group(1) ?? ''); // 加粗
    s = s.replaceAllMapped(RegExp(r'(?<![\w*])\*([^*]*)\*(?![\w*])'),
        (m) => m.group(1) ?? ''); // 斜体
    s = s.replaceAllMapped(
        RegExp(r'`{1,3}([^`]*)`{1,3}'), (m) => m.group(1) ?? ''); // 代码
    s = s.replaceAll(RegExp(r'^\s*>\s?', multiLine: true), ''); // 引用
    s = s.replaceAll(RegExp(r'^\s*[-*]\s', multiLine: true), ''); // 列表符号
    s = s.replaceAll(RegExp(r'^\s*\d+[.)]\s', multiLine: true), ''); // 有序列表
    s = s.replaceAll(RegExp(r'^\s*#{1,6}\s', multiLine: true), ''); // 标题
    s = s.replaceAll(RegExp(r'[ \t]+'), ' ');
    return s.trim();
  }

  /// 按 id 查找条目（详情页路由回查用）
  static NewsItem? findById(List<NewsItem> items, String id) {
    for (final it in items) {
      if (it.id == id) return it;
    }
    return null;
  }
}

class _Section {
  _Section(this.category, this.lines);
  final String category;
  final List<String> lines;
}

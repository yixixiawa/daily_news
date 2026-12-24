import '../../models/collection_policy.dart';

/// 自然语言规则解析为结构化规则草稿。
///
/// 设计边界：
/// - 只解析规则条件，绝不改动资源预算或安全限制；
/// - 输出是「草稿」，必须由用户在界面检查并确认后才能保存生效；
/// - 本地确定性解析，不需要调用大模型，避免 AI 自行编造规则或绕过预算。
class NaturalLanguagePolicyParser {
  NaturalLanguagePolicyParser._();

  static PolicyDraft parse(
    String input, {
    required String subscriptionId,
    String? sourceId,
    String? endpointId,
  }) {
    final text = input.trim();
    final notes = <String>[];
    int? timeWindowHours;
    final include = <String>[];
    final exclude = <String>[];
    final contentTypes = <String>[];
    String? language;

    final window = RegExp(r'(?:最近|近|过去)\s*(\d+)\s*(小时|天|周)').firstMatch(text);
    if (window != null) {
      final n = int.tryParse(window.group(1)!) ?? 0;
      final unit = window.group(2)!;
      timeWindowHours =
          n *
          (unit == '小时'
              ? 1
              : unit == '天'
              ? 24
              : 168);
      notes.add('时间窗口：最近 $n $unit');
    }

    for (final excludeMatch in RegExp(
      r'(?:排除|不含|过滤|不要|屏蔽)\s*([^。；;\n]+)',
    ).allMatches(text)) {
      exclude.addAll(_splitTerms(excludeMatch.group(1)!));
    }
    if (exclude.isNotEmpty) {
      notes.add('排除关键词：${exclude.join('、')}');
    }

    for (final includeMatch in RegExp(
      r'(?:重点关注|重点|关注|有关|关于|包含)\s*([^。；;\n]+)',
    ).allMatches(text)) {
      var segment = includeMatch.group(1)!;
      // 截断同句中可能出现的排除子句
      final cut = segment.indexOf(RegExp(r'排除|不含|过滤|不要|屏蔽'));
      if (cut >= 0) segment = segment.substring(0, cut);
      include.addAll(_splitTerms(segment));
    }
    if (include.isNotEmpty) {
      notes.add('包含关键词：${include.join('、')}');
    }

    final langMatch = RegExp(r'(?:语言|仅)\s*(?:为|是)?\s*(中文|英文|zh|en)')
        .firstMatch(text);
    if (langMatch != null) {
      final raw = langMatch.group(1)!;
      language = raw == '英文' || raw.toLowerCase() == 'en' ? 'en' : 'zh';
      notes.add('语言：$language');
    }

    const typeMap = {
      '新闻': 'news',
      '技术文章': 'tech_article',
      '产品公告': 'announcement',
      '公告': 'announcement',
      'release': 'release',
      'issue': 'issue',
      '文档': 'docs',
      '研究报告': 'report',
    };
    for (final entry in typeMap.entries) {
      if (text.toLowerCase().contains(entry.key.toLowerCase()) &&
          !contentTypes.contains(entry.value)) {
        contentTypes.add(entry.value);
      }
    }
    if (contentTypes.isNotEmpty) notes.add('内容类型：${contentTypes.join('、')}');
    if (notes.isEmpty) {
      notes.add('未能识别出结构化条件，请手动填写规则；不会按空规则放行全部内容。');
    }
    notes.add('此为规则草稿，保存前请人工核对；自然语言不会修改预算或安全限制。');

    final policy = CollectionPolicy(
      subscriptionId: subscriptionId,
      sourceId: sourceId,
      endpointId: endpointId,
      includeKeywords: include,
      excludeKeywords: exclude,
      keywordMode: KeywordMode.or,
      contentTypes: contentTypes,
      language: language,
      timeWindowHours: timeWindowHours,
    );
    return PolicyDraft(policy: policy, notes: notes);
  }

  static List<String> _splitTerms(String raw) => raw
      .replaceAll(RegExp(r'以及|和|与'), '、')
      .split(RegExp(r'[、,，;；/]+|\s+'))
      .map((e) => e.replaceAll(RegExp(r'的内容$|相关内容$|的$'), '').trim())
      .where((e) => e.isNotEmpty)
      .toSet()
      .toList();
}

class PolicyDraft {
  const PolicyDraft({required this.policy, required this.notes});

  final CollectionPolicy policy;
  final List<String> notes;
}

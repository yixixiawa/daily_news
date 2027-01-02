/// 事实 / 推断标记：AI 输出中的每条内容都必须明确区分。
enum ClaimType {
  fact('fact', '事实'),
  inference('inference', '推断');

  const ClaimType(this.value, this.label);
  final String value;
  final String label;

  static ClaimType? tryParse(Object? raw) {
    final v = raw?.toString().trim().toLowerCase() ?? '';
    if (v.isEmpty) return null;
    if (v == 'fact' || v == '事实' || v == 'verified') return ClaimType.fact;
    if (v == 'inference' ||
        v == '推断' ||
        v == '推测' ||
        v == '待核实' ||
        v == 'speculation') {
      return ClaimType.inference;
    }
    return null;
  }
}

/// 可信度状态：由模型根据材料完备程度标注，默认 medium。
enum EditorialConfidence {
  high('high', '高'),
  medium('medium', '中'),
  low('low', '低');

  const EditorialConfidence(this.value, this.label);
  final String value;
  final String label;

  static EditorialConfidence parse(Object? raw) {
    final v = raw?.toString().trim().toLowerCase() ?? '';
    if (v == 'high' || v == '高') return EditorialConfidence.high;
    if (v == 'low' || v == '低') return EditorialConfidence.low;
    return EditorialConfidence.medium;
  }
}

/// 通过校验的编译条目（可追溯至真实采集的原始文章）。
class EditorialItem {
  const EditorialItem({
    required this.title,
    required this.summary,
    required this.detail,
    required this.category,
    required this.articleIds,
    required this.sourceUrls,
    required this.claimType,
    required this.confidence,
    this.publishedAt,
    this.mergedViewpoints = const [],
  });

  final String title;
  final String summary;
  final String detail;
  final String category;

  /// 所依据的原始文章 ID（必须存在于本次输入的采集记录）
  final List<String> articleIds;

  /// 来源 URL（必须存在于原始文章/来源关联记录）
  final List<String> sourceUrls;
  final DateTime? publishedAt;
  final ClaimType claimType;
  final EditorialConfidence confidence;

  /// 多来源合并时保留的不同观点
  final List<String> mergedViewpoints;

  Map<String, Object?> toTraceMap() => {
    'title': title,
    'summary': summary,
    'category': category,
    'article_ids': articleIds,
    'source_urls': sourceUrls,
    'published_at': publishedAt?.toIso8601String(),
    'claim_type': claimType.value,
    'confidence': confidence.value,
    'has_merged_viewpoints': mergedViewpoints.isNotEmpty,
  };
}

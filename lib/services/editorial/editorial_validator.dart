import 'dart:convert';

import '../../models/editorial_item.dart';
import '../../models/editorial_template.dart';
import '../../models/raw_article.dart';
import 'article_deduplicator.dart';

/// 模型输出未通过校验（非 JSON、缺少结构、无任何可入库条目等）。
/// 抛出后调用方必须拒绝入库并记录该次运行失败原因。
class EditorialValidationException implements Exception {
  EditorialValidationException(this.message, {this.rejected = const []});

  final String message;
  final List<String> rejected;

  @override
  String toString() =>
      rejected.isEmpty ? message : '$message（${rejected.join('；')}）';
}

/// 校验上下文：本次真正发送给模型的原始文章与最终输出上限。
class ValidationContext {
  ValidationContext({
    required this.clusters,
    this.maxOutputItems = 15,
    this.maxItemsPerCategory = 5,
    this.maxItemsPerSource = 5,
    this.mergeDuplicateEvents = true,
    this.fallbackKeywords = const [],
  }) : articlesById = {
         for (final c in clusters)
           for (final a in c.articles) a.articleId: a,
       },
       allowedUrlsByArticle = {
         for (final c in clusters)
           for (final a in c.articles)
             a.articleId: {
               a.canonicalUrl,
               for (final s in c.sources)
                 if (s.articleId == a.articleId &&
                     s.originalUrl.trim().isNotEmpty)
                   s.originalUrl,
             },
       },
       clusterIndexByArticleId = {
         for (var i = 0; i < clusters.length; i++)
           for (final a in clusters[i].articles) a.articleId: i,
       };

  final List<ArticleCluster> clusters;
  final int maxOutputItems;
  final int maxItemsPerCategory;
  final int maxItemsPerSource;
  final bool mergeDuplicateEvents;
  final List<String> fallbackKeywords;

  final Map<String, RawArticle> articlesById;
  final Map<String, Set<String>> allowedUrlsByArticle;

  /// 文章 ID → 所属事件簇下标（用于合并引用同一事件不同文章的条目）
  final Map<String, int> clusterIndexByArticleId;
}

class EditorialValidationResult {
  const EditorialValidationResult({
    required this.title,
    required this.summary,
    required this.keywords,
    required this.items,
    required this.rejected,
    required this.warnings,
    required this.mergedCount,
  });

  final String title;
  final String summary;
  final List<String> keywords;

  /// 通过校验且已应用合并/数量上限的条目
  final List<EditorialItem> items;

  /// 被拒绝条目的原因（写入运行记录，便于定位模型异常）
  final List<String> rejected;
  final List<String> warnings;

  /// 因多来源事件合并而减少的条目数
  final int mergedCount;

  /// 渲染为现有首页/详情页使用的 Markdown 正文。
  /// 每条都带真实来源 URL，ReportParser 可据此还原来源归属。
  String renderContent() {
    if (items.isEmpty) return '';
    final grouped = <String, List<EditorialItem>>{};
    for (final item in items) {
      (grouped[item.category] ??= []).add(item);
    }
    final buf = StringBuffer();
    var sectionIndex = 0;
    for (final entry in grouped.entries) {
      if (sectionIndex++ > 0) buf.writeln();
      buf.writeln('## ${entry.key}');
      buf.writeln();
      for (final item in entry.value) {
        final summary = _oneLine(item.summary);
        final detail = _oneLine(item.detail);
        final body = (detail.isNotEmpty && detail != summary)
            ? '$summary $detail'
            : summary;
        final primary = item.sourceUrls.first;
        final others = item.sourceUrls.skip(1).toList();
        var line = '- **${_oneLine(item.title)}**：$body（来源：$primary）';
        if (others.isNotEmpty) {
          line += '（另见：${others.join('、')}）';
        }
        if (item.mergedViewpoints.isNotEmpty) {
          line += '（多来源观点：${item.mergedViewpoints.map(_oneLine).join('；')}）';
        }
        if (item.claimType == ClaimType.inference) {
          line += '（推断，待核实）';
        }
        buf.writeln(line);
      }
    }
    return buf.toString().trim();
  }

  static String _oneLine(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// 编辑输出校验器：模型输出视为不可信数据，逐条校验后才允许入库。
///
/// 校验规则：
/// 1. 必须是合法 JSON 且包含 items 数组；
/// 2. 每条必须给出标题与至少一个 article_id，且所有 article_id 都来自本次输入；
/// 3. 来源 URL 必须属于所引用原始文章的真实采集记录，缺失时由采集记录补齐；
/// 4. 若模型给出发布时间，必须与所引用原始文章的发布时间一致（按 UTC 日期）；
/// 5. 事实/推断标记缺失时按「推断」保守处理；可信度非法时按 medium 处理；
/// 6. 按模板与资源预算限制最终输出条数、每分类条数与每来源条数；
/// 7. 允许时合并引用同一文章/同一标题的重复条目，合并时保留全部来源与不同内容。
class EditorialValidator {
  EditorialValidator._();

  static EditorialValidationResult validate({
    required String rawOutput,
    required EditorialTemplate template,
    required ValidationContext ctx,
    required String fallbackTitle,
  }) {
    final map = _extractJsonObject(rawOutput);
    final rawItems = map['items'];
    if (rawItems is! List) {
      throw EditorialValidationException('模型输出缺少 items 列表');
    }

    final rejected = <String>[];
    final warnings = <String>[];
    final parsed = <EditorialItem>[];

    for (var i = 0; i < rawItems.length; i++) {
      final raw = rawItems[i];
      final position = i + 1;
      if (raw is! Map) {
        rejected.add('第 $position 条不是对象');
        continue;
      }
      final item = _validateItem(
        Map<String, dynamic>.from(raw),
        ctx: ctx,
        position: position,
        rejected: rejected,
        warnings: warnings,
      );
      if (item != null) parsed.add(item);
    }

    if (parsed.isEmpty) {
      throw EditorialValidationException(
        rejected.isEmpty ? '模型未返回任何有效条目' : '模型输出没有通过来源校验的条目',
        rejected: rejected,
      );
    }

    var items = parsed;
    var mergedCount = 0;
    if (ctx.mergeDuplicateEvents) {
      final merged = _mergeDuplicateItems(items, ctx.clusterIndexByArticleId);
      items = merged.items;
      mergedCount = merged.mergedCount;
    }

    // 数量上限：按模型输出顺序（通常已按重要性排列）保留，超出部分拒绝并记录
    final limited = <EditorialItem>[];
    final categoryCount = <String, int>{};
    final sourceCount = <String, int>{};
    final maxItems = template.maxOutputItems < ctx.maxOutputItems
        ? template.maxOutputItems
        : ctx.maxOutputItems;
    for (final item in items) {
      if (maxItems <= 0 || limited.length >= maxItems) {
        rejected.add('「${item.title}」超出最终输出上限 $maxItems 条');
        continue;
      }
      if (ctx.maxItemsPerCategory > 0 &&
          (categoryCount[item.category] ?? 0) >= ctx.maxItemsPerCategory) {
        rejected.add(
          '「${item.title}」超出分类「${item.category}」上限 '
          '${ctx.maxItemsPerCategory} 条',
        );
        continue;
      }
      final hosts = <String>{
        for (final u in item.sourceUrls)
          if (Uri.tryParse(u)?.host.isNotEmpty == true)
            Uri.parse(u).host.toLowerCase(),
      };
      if (ctx.maxItemsPerSource > 0 &&
          hosts.any((h) => (sourceCount[h] ?? 0) >= ctx.maxItemsPerSource)) {
        rejected.add('「${item.title}」超出单来源展示上限 ${ctx.maxItemsPerSource} 条');
        continue;
      }
      limited.add(item);
      categoryCount[item.category] = (categoryCount[item.category] ?? 0) + 1;
      for (final h in hosts) {
        sourceCount[h] = (sourceCount[h] ?? 0) + 1;
      }
    }

    if (limited.isEmpty) {
      throw EditorialValidationException('所有条目均超出数量限制', rejected: rejected);
    }

    final title = _nonEmpty(map['title']) ?? fallbackTitle;
    final summary = _nonEmpty(map['summary']) ?? _fallbackSummary(limited);
    final keywords = _keywords(map['keywords'], ctx.fallbackKeywords);

    return EditorialValidationResult(
      title: title,
      summary: summary,
      keywords: keywords,
      items: limited,
      rejected: rejected,
      warnings: warnings,
      mergedCount: mergedCount,
    );
  }

  static EditorialItem? _validateItem(
    Map<String, dynamic> raw, {
    required ValidationContext ctx,
    required int position,
    required List<String> rejected,
    required List<String> warnings,
  }) {
    final title = _nonEmpty(raw['title']);
    if (title == null) {
      rejected.add('第 $position 条缺少标题');
      return null;
    }
    final label =
        '第 $position 条「${title.length > 18 ? '${title.substring(0, 18)}…' : title}」';

    final articleIds = _stringList(raw['article_ids']);
    if (articleIds.isEmpty) {
      rejected.add('$label 缺少 article_ids，无法追溯原始文章');
      return null;
    }
    final unknown = articleIds
        .where((id) => !ctx.articlesById.containsKey(id))
        .toList();
    if (unknown.isNotEmpty) {
      rejected.add('$label 引用了未提供的原始文章：${unknown.join(', ')}');
      return null;
    }

    // 收集所引用文章允许的 URL（真实采集记录）
    final allowedUrls = <String>{};
    for (final id in articleIds) {
      allowedUrls.addAll(ctx.allowedUrlsByArticle[id] ?? const {});
    }
    final providedUrls = _stringList(raw['source_urls']);
    final invalidUrls = providedUrls
        .where((u) => !allowedUrls.contains(u))
        .toList();
    if (invalidUrls.isNotEmpty) {
      rejected.add('$label 来源 URL 不在原始文章采集记录中：${invalidUrls.join(', ')}');
      return null;
    }
    var sourceUrls = providedUrls.isEmpty
        ? allowedUrls.take(1).toList()
        : providedUrls;
    if (sourceUrls.isEmpty) {
      rejected.add('$label 没有可用的真实来源 URL');
      return null;
    }

    // 发布时间只能来自所引用原始文章
    final referenced = [
      for (final id in articleIds)
        if (ctx.articlesById[id]?.publishedAt != null)
          ctx.articlesById[id]!.publishedAt!,
    ];
    DateTime? publishedAt;
    final rawPublished = raw['published_at'];
    if (rawPublished != null && rawPublished.toString().trim().isNotEmpty) {
      final parsed = DateTime.tryParse(rawPublished.toString().trim());
      if (parsed == null) {
        rejected.add('$label 发布时间格式无效');
        return null;
      }
      final matched = referenced.where((t) => _sameUtcDay(t, parsed)).toList();
      if (matched.isEmpty) {
        rejected.add('$label 发布时间与所引用原始文章不一致（不允许编造）');
        return null;
      }
      publishedAt = matched.first;
    } else {
      publishedAt = referenced.isEmpty ? null : referenced.first;
    }

    var claimType = ClaimType.tryParse(raw['claim_type']);
    if (claimType == null) {
      claimType = ClaimType.inference;
      warnings.add('$label 未标注事实/推断，已按推断处理');
    }

    final summary = _nonEmpty(raw['summary']) ?? title;
    final detail = _nonEmpty(raw['detail']) ?? summary;
    final category = _nonEmpty(raw['category']) ?? '未分类';
    final viewpoints = _stringList(raw['merged_viewpoints']);

    return EditorialItem(
      title: title.length > 80 ? '${title.substring(0, 79)}…' : title,
      summary: summary,
      detail: detail,
      category: category.length > 40 ? category.substring(0, 40) : category,
      articleIds: articleIds.toSet().toList(),
      sourceUrls: sourceUrls.toSet().toList(),
      publishedAt: publishedAt,
      claimType: claimType,
      confidence: EditorialConfidence.parse(raw['confidence']),
      mergedViewpoints: viewpoints,
    );
  }

  static ({List<EditorialItem> items, int mergedCount}) _mergeDuplicateItems(
    List<EditorialItem> items,
    Map<String, int> clusterIndexByArticleId,
  ) {
    bool sameEvent(EditorialItem a, EditorialItem b) {
      if (a.articleIds.any(b.articleIds.contains)) return true;
      // 引用同一事件簇内的不同文章，也视为对同一事件的重复输出
      final ca = {
        for (final id in a.articleIds)
          if (clusterIndexByArticleId.containsKey(id))
            clusterIndexByArticleId[id]!,
      };
      final cb = {
        for (final id in b.articleIds)
          if (clusterIndexByArticleId.containsKey(id))
            clusterIndexByArticleId[id]!,
      };
      if (ca.intersection(cb).isNotEmpty) return true;
      final ta = ArticleDeduplicator.normalizeTitle(a.title);
      final tb = ArticleDeduplicator.normalizeTitle(b.title);
      return ta.isNotEmpty && ta == tb && ta.length >= 6;
    }

    final merged = <EditorialItem>[];
    var mergedCount = 0;
    for (final item in items) {
      final idx = merged.indexWhere((e) => sameEvent(e, item));
      if (idx < 0) {
        merged.add(item);
        continue;
      }
      mergedCount++;
      final existing = merged[idx];
      final articleIds = {...existing.articleIds, ...item.articleIds}.toList();
      final urls = {...existing.sourceUrls, ...item.sourceUrls}.toList();
      final detailParts = <String>[existing.detail];
      if (item.detail.trim().isNotEmpty &&
          !existing.detail.contains(item.detail.trim()) &&
          item.detail.trim() != existing.detail.trim()) {
        detailParts.add(item.detail.trim());
      }
      final viewpoints = <String>{
        ...existing.mergedViewpoints,
        ...item.mergedViewpoints,
        if (item.detail.trim().isNotEmpty &&
            item.detail.trim() != existing.detail.trim())
          item.detail.trim(),
      }.toList();
      final claimType =
          existing.claimType == ClaimType.inference ||
              item.claimType == ClaimType.inference
          ? ClaimType.inference
          : ClaimType.fact;
      final confidence = existing.confidence.index <= item.confidence.index
          ? existing.confidence
          : item.confidence;
      merged[idx] = EditorialItem(
        title: existing.title,
        summary: existing.summary,
        detail: detailParts.join('\n\n'),
        category: existing.category,
        articleIds: articleIds,
        sourceUrls: urls,
        publishedAt: existing.publishedAt ?? item.publishedAt,
        claimType: claimType,
        confidence: confidence,
        mergedViewpoints: viewpoints,
      );
    }
    return (items: merged, mergedCount: mergedCount);
  }

  static Map<String, dynamic> _extractJsonObject(String raw) {
    var s = raw.trim();
    if (s.isEmpty) {
      throw EditorialValidationException('模型返回为空');
    }
    final fence = RegExp(r'```(?:json)?\s*([\s\S]*?)```', caseSensitive: false);
    final fenceMatch = fence.firstMatch(s);
    if (fenceMatch != null) s = fenceMatch.group(1)!.trim();
    final start = s.indexOf('{');
    final end = s.lastIndexOf('}');
    if (start < 0 || end <= start) {
      throw EditorialValidationException('模型输出不是 JSON 对象');
    }
    final candidate = s.substring(start, end + 1);
    try {
      final decoded = jsonDecode(candidate);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
      throw EditorialValidationException('模型输出 JSON 顶层不是对象');
    } on FormatException catch (e) {
      throw EditorialValidationException('模型输出 JSON 解析失败：${e.message}');
    }
  }

  static bool _sameUtcDay(DateTime a, DateTime b) {
    final ua = a.toUtc();
    final ub = b.toUtc();
    return ua.year == ub.year && ua.month == ub.month && ua.day == ub.day;
  }

  static String? _nonEmpty(Object? raw) {
    final s = raw?.toString().trim() ?? '';
    return s.isEmpty ? null : s;
  }

  static List<String> _stringList(Object? raw) {
    if (raw is List) {
      return [
        for (final v in raw)
          if (v != null && v.toString().trim().isNotEmpty) v.toString().trim(),
      ];
    }
    if (raw is String && raw.trim().isNotEmpty) {
      return raw
          .split(RegExp(r'[,，、\s]+'))
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
    }
    return const [];
  }

  static List<String> _keywords(Object? raw, List<String> fallback) {
    final parsed = _stringList(raw).toSet().take(12).toList();
    return parsed.isEmpty ? fallback : parsed;
  }

  static String _fallbackSummary(List<EditorialItem> items) {
    final joined = items.take(3).map((e) => e.summary.trim()).join('；');
    if (joined.length <= 120) return joined;
    return '${joined.substring(0, 119)}…';
  }
}

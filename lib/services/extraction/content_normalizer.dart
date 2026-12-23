import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../models/raw_article.dart';
import '../discovery/source_detector.dart';

/// 文本、日期、URL 与内容指纹的标准化。纯 Dart，可离线单测。
class ContentNormalizer {
  ContentNormalizer._();

  static const _months = {
    'jan': 1,
    'feb': 2,
    'mar': 3,
    'apr': 4,
    'may': 5,
    'jun': 6,
    'jul': 7,
    'aug': 8,
    'sep': 9,
    'oct': 10,
    'nov': 11,
    'dec': 12,
  };

  /// 统一不可见空白、换行与多余空行；不改动文字语义。
  static String normalizeWhitespace(String input) {
    var s = input
        .replaceAll('\u00A0', ' ')
        .replaceAll('\u200B', '')
        .replaceAll('\u200C', '')
        .replaceAll('\u200D', '')
        .replaceAll('\uFEFF', '')
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll(RegExp(r'[ \t]+'), ' ')
        .replaceAll(RegExp(r' *\n *'), '\n')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
    return s;
  }

  /// 将发现地址规范化为可保存的绝对 URL；非法/不安全地址返回 null。
  /// 不跟随重定向、不绕过 [SourceDetector.requireSafeUrl]。
  static String? canonicalUrl(String? raw, {String? baseUrl}) {
    if (raw == null || raw.trim().isEmpty) return null;
    Uri? uri = Uri.tryParse(raw.trim());
    if (uri == null) return null;
    if (!uri.hasScheme && baseUrl != null) {
      uri = Uri.parse(baseUrl).resolveUri(uri);
    }
    try {
      final safe = SourceDetector.requireSafeUrl(uri.toString());
      return safe.removeFragment().toString();
    } catch (_) {
      return null;
    }
  }

  /// 内容指纹：优先基于标题+正文；正文过短时退回规范化 URL，
  /// 避免不同站点仅因标题相同而误判为同一篇。
  /// 同一文章被多个来源发现时指纹一致，从而只存一份正文。
  static String fingerprint({
    required String canonicalUrl,
    required String title,
    required String content,
  }) {
    final normalizedTitle = normalizeWhitespace(title).toLowerCase();
    final normalizedContent = normalizeWhitespace(content);
    final compact = '$normalizedTitle\n$normalizedContent'.replaceAll(
      RegExp(r'\s+'),
      '',
    );
    final basis = compact.length >= 24
        ? '$normalizedTitle\n$normalizedContent'
        : canonicalUrl.toLowerCase();
    return sha256.convert(utf8.encode(basis)).toString();
  }

  /// 解析 RSS/Atom/网页中的发布时间：支持 ISO 8601 与 RFC 2822/1123。
  static DateTime? parsePublishedDate(String? raw) {
    if (raw == null) return null;
    final text = normalizeWhitespace(raw);
    if (text.isEmpty) return null;

    // 无时区的 ISO 日期/日期时间按 UTC 解释，避免设备时区影响发布时间。
    final naiveIso = RegExp(
      r'^(\d{4})-(\d{2})-(\d{2})'
      r'(?:[T ](\d{2}):(\d{2})(?::(\d{2})(?:\.\d+)?)?)?$',
    ).firstMatch(text);
    if (naiveIso != null) {
      return DateTime.utc(
        int.parse(naiveIso.group(1)!),
        int.parse(naiveIso.group(2)!),
        int.parse(naiveIso.group(3)!),
        int.tryParse(naiveIso.group(4) ?? '0') ?? 0,
        int.tryParse(naiveIso.group(5) ?? '0') ?? 0,
        int.tryParse(naiveIso.group(6) ?? '0') ?? 0,
      );
    }
    final iso = DateTime.tryParse(text);
    if (iso != null) return iso.toUtc();

    // RFC 2822: "Tue, 24 Dec 2026 08:15:00 GMT" / "24 Dec 2026 08:15:00 +0800"
    final rfc = RegExp(
      r'^(?:(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun),\s*)?'
      r'(\d{1,2})\s+([A-Za-z]{3})\s+(\d{4})\s+'
      r'(\d{2}):(\d{2})(?::(\d{2}))?\s*'
      r'(GMT|UTC|[+-]\d{4})?$',
      caseSensitive: false,
    ).firstMatch(text);
    if (rfc == null) return null;
    final month = _months[rfc.group(2)!.toLowerCase()];
    if (month == null) return null;
    final day = int.tryParse(rfc.group(1)!);
    final year = int.tryParse(rfc.group(3)!);
    final hour = int.tryParse(rfc.group(4)!);
    final minute = int.tryParse(rfc.group(5)!);
    final second = int.tryParse(rfc.group(6) ?? '0') ?? 0;
    if (day == null || year == null || hour == null || minute == null) {
      return null;
    }
    final zone = rfc.group(7);
    Duration offset = Duration.zero;
    if (zone != null && zone.startsWith(RegExp(r'[+-]'))) {
      final sign = zone.startsWith('-') ? -1 : 1;
      final h = int.tryParse(zone.substring(1, 3)) ?? 0;
      final m = int.tryParse(zone.substring(3, 5)) ?? 0;
      offset = Duration(minutes: sign * (h * 60 + m));
    }
    return DateTime.utc(
      year,
      month,
      day,
      hour,
      minute,
      second,
    ).subtract(offset);
  }

  /// 生成简短摘要：优先取显式摘要，否则取正文首段。
  static String buildSummary(
    String summary,
    String content, {
    int maxLength = 220,
  }) {
    final candidate = normalizeWhitespace(summary).isNotEmpty
        ? summary
        : content;
    final normalized = normalizeWhitespace(candidate).replaceAll('\n', ' ');
    if (normalized.length <= maxLength) return normalized;
    return '${normalized.substring(0, maxLength).trimRight()}…';
  }

  /// 从内容或页面元信息推断语言（粗略，仅用于后续筛选，不编造事实）。
  static String? detectLanguage(String text, {String? declared}) {
    if (declared != null && declared.trim().isNotEmpty) {
      return declared.trim().toLowerCase().split(RegExp(r'[-,_\s]')).first;
    }
    final cjk = RegExp(r'[\u4E00-\u9FFF]').allMatches(text).length;
    if (cjk >= 3) return 'zh';
    final latin = RegExp(r'[A-Za-z]').allMatches(text).length;
    if (latin >= 20) return 'en';
    return null;
  }

  /// 原始文章表的 DateTime 字段统一按 UTC 保存（便于排序与比较）
  static String nowIso() => DateTime.now().toUtc().toIso8601String();

  static DateTime? dateOf(Object? value) => RawArticle.parseArticleDate(value);
}

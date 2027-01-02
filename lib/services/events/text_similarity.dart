import 'dart:convert';
import 'dart:math' as math;

/// 文本规范化与相似度计算（§6.2 文章级去重 / §6.3 事件预筛）。
///
/// 仅用于判断“是否同一篇/同一事件”的规则预筛，不生成新闻内容。
class TextSimilarity {
  const TextSimilarity();

  static final _punctuation = RegExp(r'[\s\p{P}\p{S}]+', unicode: true);
  static final _htmlTag = RegExp(r'<[^>]+>');
  static final _latinWord = RegExp(r'[a-z0-9]+');
  static final _cjk = RegExp(r'[\u4e00-\u9fff]');

  /// 标题规范化：去 HTML、去标点空白、全角转半角、英文小写。
  static String normalizeTitle(String raw) {
    final decoded = _decodeEntities(raw.replaceAll(_htmlTag, ' '));
    final folded = _toHalfWidth(decoded).toLowerCase();
    return folded.replaceAll(_punctuation, '');
  }

  /// 正文规范化（去除 HTML 与多余空白）。
  static String normalizeContent(String raw) =>
      _toHalfWidth(_decodeEntities(raw.replaceAll(_htmlTag, ' ')))
          .toLowerCase()
          .replaceAll(_punctuation, '');

  /// 内容指纹：用于识别同一通讯社稿件的转载链。
  static String syndicationFingerprint(String content) {
    final normalized = normalizeContent(content);
    if (normalized.length < 120) return '';
    return base64.encode(utf8.encode(normalized.substring(0, 120)));
  }

  /// 中文按二元字切分、英文按词切分，得到可用于 Jaccard 的集合。
  static Set<String> tokens(String normalized) {
    final result = <String>{};
    for (final match in _latinWord.allMatches(normalized)) {
      final word = match.group(0)!;
      if (word.length >= 2) result.add(word);
    }
    var cjkRun = '';
    void flushRun() {
      for (var i = 0; i + 1 < cjkRun.length; i++) {
        result.add(cjkRun.substring(i, i + 2));
      }
      if (cjkRun.length == 1) result.add(cjkRun);
      cjkRun = '';
    }

    for (final run in normalized.runes) {
      if (_cjk.hasMatch(String.fromCharCode(run))) {
        cjkRun += String.fromCharCode(run);
      } else {
        flushRun();
      }
    }
    flushRun();
    return result;
  }

  static double jaccard(Set<String> a, Set<String> b) {
    if (a.isEmpty || b.isEmpty) return 0;
    final intersection = a.intersection(b).length;
    final union = a.length + b.length - intersection;
    return union == 0 ? 0 : intersection / union;
  }

  /// 标题相似度：规范化后完全一致记 1.0，否则做词/二元字 Jaccard。
  static double titleSimilarity(String a, String b) {
    final na = normalizeTitle(a);
    final nb = normalizeTitle(b);
    if (na.isEmpty || nb.isEmpty) return 0;
    if (na == nb) return 1;
    if (na == nb || nb.contains(na) || na.contains(nb)) {
      final shorter = math.min(na.length, nb.length);
      final longer = math.max(na.length, nb.length);
      if (shorter / longer >= 0.7) return 0.9;
    }
    return jaccard(tokens(na), tokens(nb));
  }

  /// 正文相似度：按 12 字滑窗 shingle 计算，避免长文被截断误判。
  static double contentSimilarity(String a, String b) {
    final na = normalizeContent(a);
    final nb = normalizeContent(b);
    if (na.length < 40 || nb.length < 40) return 0;
    return jaccard(_shingles(na, 12), _shingles(nb, 12));
  }

  static Set<String> _shingles(String text, int size) {
    final result = <String>{};
    for (var i = 0; i + size <= text.length && result.length < 400; i++) {
      result.add(text.substring(i, i + size));
    }
    return result;
  }

  /// 简单实体/关键词召回：提取连续英文专名与高频中文实体候选词。
  static Set<String> entityHints(String title, {String content = ''}) {
    final hints = <String>{};
    final source = '$title $content';
    for (final m in RegExp(r'\b[A-Z][A-Za-z0-9]{2,}\b').allMatches(source)) {
      hints.add(m.group(0)!.toLowerCase());
    }
    final normalized = normalizeTitle(title);
    for (final token in tokens(normalized)) {
      if (token.length >= 2) hints.add(token);
    }
    return hints;
  }

  static String _decodeEntities(String text) => text
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&nbsp;', ' ');

  static String _toHalfWidth(String text) {
    final buffer = StringBuffer();
    for (final rune in text.runes) {
      final code = rune - 0xFEE0;
      if (rune >= 0xFF01 && rune <= 0xFF5E) {
        buffer.writeCharCode(code);
      } else if (rune == 0x3000) {
        buffer.write(' ');
      } else {
        buffer.writeCharCode(rune);
      }
    }
    return buffer.toString();
  }
}

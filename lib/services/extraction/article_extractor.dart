import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' show parse;

import '../../models/raw_article.dart';
import 'content_normalizer.dart';
import 'html_cleaner.dart';

/// 从网页 HTML 中提取的结构化文章（尚未落库）
class ExtractedArticle {
  const ExtractedArticle({
    required this.canonicalUrl,
    required this.title,
    required this.content,
    required this.summary,
    required this.status,
    this.author,
    this.publishedAt,
    this.language,
    this.contentType = 'article',
    this.error,
  });

  final String canonicalUrl;
  final String title;
  final String content;
  final String summary;
  final String? author;
  final DateTime? publishedAt;
  final String? language;
  final String contentType;
  final ExtractionStatus status;
  final String? error;
}

/// 网页正文提取：定位主内容容器 → 清洗导航/广告 → 标准化并判定状态。
/// 提取失败只返回明确状态与原因，绝不凭空补写正文。
class ArticleExtractor {
  ArticleExtractor._();

  static const _containerSelectors = <String>[
    'article',
    '[role="main"]',
    'main',
    '.article-body',
    '.post-content',
    '.entry-content',
    '.article-content',
    '.content-body',
    '.post-body',
    '#article',
    '#content',
    '.content',
  ];

  static const _minContentLength = 30;
  static const _partialThreshold = 100;

  static ExtractedArticle extract(String html, {required String url}) {
    final document = parse(html);
    final title = _title(document);
    final metaSummary = _meta(document, ['description', 'og:description']);
    final author = _meta(document, ['author', 'article:author']);
    final publishedAt = _publishedAt(document);
    final language =
        document.documentElement?.attributes['lang'] ??
        _meta(document, ['content-language']);
    final canonical = _canonicalUrl(document, fallback: url);

    final container = _bestContainer(document);
    final content = container != null
        ? HtmlCleaner.clean(container.outerHtml)
        : HtmlCleaner.clean(html);
    final summary = ContentNormalizer.buildSummary(metaSummary ?? '', content);

    ExtractionStatus status;
    String? error;
    if (title.isEmpty || content.length < _minContentLength) {
      status = ExtractionStatus.failed;
      error = title.isEmpty
          ? '未能提取网页标题'
          : '正文内容过短或页面结构无法识别（${content.length} 字符）';
    } else if (content.length < _partialThreshold) {
      status = ExtractionStatus.partial;
      error = '仅提取到较短正文，可能受页面结构或登录/脚本限制';
    } else {
      status = ExtractionStatus.success;
    }

    return ExtractedArticle(
      canonicalUrl: canonical,
      title: title,
      content: status == ExtractionStatus.failed ? '' : content,
      summary: status == ExtractionStatus.failed ? '' : summary,
      author: author?.isEmpty == true ? null : author,
      publishedAt: publishedAt,
      language: ContentNormalizer.detectLanguage(
        '$title $content',
        declared: language,
      ),
      status: status,
      error: error,
    );
  }

  static String _title(dom.Document document) {
    final candidates = [
      _meta(document, ['og:title', 'twitter:title']),
      document.querySelector('title')?.text.trim(),
      document.querySelector('h1')?.text.trim(),
    ];
    for (final candidate in candidates) {
      if (candidate != null && candidate.isNotEmpty) {
        return HtmlCleaner.plainText(candidate);
      }
    }
    return '';
  }

  static String? _meta(dom.Document document, List<String> keys) {
    for (final key in keys) {
      for (final element in document.querySelectorAll('meta')) {
        final attr =
            element.attributes['property']?.toLowerCase() ??
            element.attributes['name']?.toLowerCase() ??
            element.attributes['itemprop']?.toLowerCase();
        if (attr == key) {
          final content = element.attributes['content'];
          if (content != null && content.trim().isNotEmpty) {
            return HtmlCleaner.plainText(content);
          }
        }
      }
    }
    return null;
  }

  static DateTime? _publishedAt(dom.Document document) {
    final raw =
        _meta(document, [
          'article:published_time',
          'pubdate',
          'date',
          'parsely-pub-date',
          'dc.date',
        ]) ??
        document.querySelector('time[datetime]')?.attributes['datetime'];
    return ContentNormalizer.parsePublishedDate(raw);
  }

  static String _canonicalUrl(
    dom.Document document, {
    required String fallback,
  }) {
    for (final link in document.querySelectorAll('link[rel]')) {
      final rel = link.attributes['rel']?.toLowerCase() ?? '';
      if (rel.split(RegExp(r'\s+')).contains('canonical')) {
        final canonical = ContentNormalizer.canonicalUrl(
          link.attributes['href'],
          baseUrl: fallback,
        );
        if (canonical != null) return canonical;
      }
    }
    return ContentNormalizer.canonicalUrl(fallback) ?? fallback;
  }

  static dom.Element? _bestContainer(dom.Document document) {
    dom.Element? best;
    var bestScore = 0;
    for (final selector in _containerSelectors) {
      for (final element in document.querySelectorAll(selector)) {
        final text = HtmlCleaner.clean(element.outerHtml);
        if (text.isEmpty) continue;
        final bonus = selector == 'article' || selector == '[role="main"]'
            ? 60
            : selector == 'main'
            ? 30
            : 0;
        final score = text.length + bonus;
        if (score > bestScore) {
          bestScore = score;
          best = element;
        }
      }
    }
    return best;
  }
}

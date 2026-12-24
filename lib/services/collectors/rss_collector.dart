import 'package:xml/xml.dart' as xml;

import '../../core/log.dart';
import '../../models/raw_article.dart';
import '../extraction/article_extractor.dart';
import '../extraction/content_normalizer.dart';
import '../extraction/html_cleaner.dart';
import 'collector_interface.dart';

/// RSS 2.0 / Atom Collector：从订阅源发现文章，并在正文不足时受控抓取原文。
/// 发现与正文提取均受 maxItems / maxBodyBytes / timeout 限制。
class RssCollector implements Collector {
  const RssCollector();

  @override
  List<String> get supportedTypes => const ['rss', 'atom'];

  static const int _minFeedContentLength = 100;

  @override
  Future<CollectionOutcome> collect(CollectorRequest request) async {
    final endpoint = request.endpoint;
    final feedUri = Uri.parse(endpoint.endpointUrl);
    var requests = 0;
    var bytes = 0;

    try {
      final feed = await request.fetcher.fetch(
        feedUri,
        maxBytes: request.maxBodyBytes,
        timeout: request.timeout,
      );
      requests++;
      bytes += feed.bytes.length;
      final document = xml.XmlDocument.parse(feed.decodeText());
      final isAtom = document.rootElement.localName.toLowerCase() == 'feed';
      final entries = <xml.XmlElement>[
        if (isAtom)
          ...document.findAllElements('entry', namespaceUri: '*')
        else
          ...document.findAllElements('item', namespaceUri: '*'),
      ].take(request.maxItems.clamp(0, 100)).toList();

      if (entries.isEmpty) {
        return const CollectionOutcome(
          status: CollectorStatus.partialSuccess,
          error: '订阅源中没有可采集的文章条目',
        );
      }

      final articles = <CollectedArticle>[];
      var failed = 0;
      for (final entry in entries) {
        final rawLink = isAtom
            ? _atomLink(entry)
            : _text(entry, ['link', 'guid']);
        final canonical = ContentNormalizer.canonicalUrl(
          rawLink,
          baseUrl: feedUri.toString(),
        );
        if (canonical == null) {
          failed++;
          AppLog.warn(
            Layers.collector,
            '跳过不安全或缺失链接的条目 · ${endpoint.endpointId} · ${rawLink ?? ''}',
          );
          continue;
        }
        final title = HtmlCleaner.plainText(_text(entry, ['title']) ?? '');
        final author = _text(entry, ['author', 'creator', 'name']);
        final publishedAt = ContentNormalizer.parsePublishedDate(
          _text(entry, ['pubDate', 'published', 'updated', 'date']),
        );
        final feedContent = _entryContent(entry, isAtom, feedUri.toString());
        final fetchedAt = DateTime.now().toUtc();

        String content;
        String summary;
        var status = ExtractionStatus.success;
        String? error;

        if (feedContent.length >= _minFeedContentLength) {
          content = feedContent;
          summary = ContentNormalizer.buildSummary('', content);
        } else {
          // 订阅源只给了标题/短摘要：受控抓取原文页面提取正文。
          summary = ContentNormalizer.buildSummary(feedContent, '');
          try {
            final page = await request.fetcher.fetch(
              Uri.parse(canonical),
              maxBytes: request.maxBodyBytes,
              timeout: request.timeout,
            );
            requests++;
            bytes += page.bytes.length;
            final extracted = ArticleExtractor.extract(
              page.decodeText(),
              url: canonical,
            );
            if (extracted.status == ExtractionStatus.failed) {
              status = feedContent.isNotEmpty
                  ? ExtractionStatus.partial
                  : ExtractionStatus.failed;
              error = extracted.error;
              content = status == ExtractionStatus.partial ? feedContent : '';
              summary = status == ExtractionStatus.partial
                  ? ContentNormalizer.buildSummary(feedContent, '')
                  : '';
            } else {
              content = extracted.content;
              summary = ContentNormalizer.buildSummary(
                extracted.summary.isNotEmpty ? extracted.summary : feedContent,
                content,
              );
              status = extracted.status;
              error = extracted.error;
            }
          } on BudgetStopException {
            rethrow;
          } catch (e) {
            failed++;
            AppLog.warn(Layers.collector, '原文抓取失败：$canonical · $e');
            status = feedContent.isNotEmpty
                ? ExtractionStatus.partial
                : ExtractionStatus.failed;
            error = '原文抓取失败：$e';
            content = status == ExtractionStatus.partial ? feedContent : '';
            summary = status == ExtractionStatus.partial
                ? ContentNormalizer.buildSummary(feedContent, '')
                : '';
          }
        }

        if (title.isEmpty || content.isEmpty) {
          failed++;
          status = ExtractionStatus.failed;
          error = error ?? '文章标题或正文为空';
        }

        articles.add(
          CollectedArticle(
            originalUrl: rawLink ?? canonical,
            canonicalUrl: canonical,
            title: title,
            content: content,
            summary: summary,
            author: author,
            publishedAt: publishedAt,
            fetchedAt: fetchedAt,
            language: ContentNormalizer.detectLanguage('$title $content'),
            extractionStatus: status,
            extractionError: error,
          ),
        );
      }

      final successCount = articles
          .where((a) => a.extractionStatus != ExtractionStatus.failed)
          .length;
      final outcomeStatus = successCount == 0
          ? CollectorStatus.failed
          : (successCount < entries.length || failed > 0)
          ? CollectorStatus.partialSuccess
          : CollectorStatus.success;
      return CollectionOutcome(
        status: outcomeStatus,
        articles: articles,
        requestsMade: requests,
        bytesDownloaded: bytes,
        error: outcomeStatus == CollectorStatus.failed
            ? '订阅源条目均未能提取有效正文'
            : null,
      );
    } on BudgetStopException {
      rethrow;
    } catch (e, st) {
      AppLog.fail(
        Layers.collector,
        'RssCollector.collect (${endpoint.endpointUrl})',
        e,
        st,
      );
      return CollectionOutcome(
        status: CollectorStatus.failed,
        requestsMade: requests,
        bytesDownloaded: bytes,
        error: '订阅源解析或下载失败：$e',
      );
    }
  }

  /// Atom 的 link 可能有多条，优先 rel=alternate 或无 rel 的 href。
  static String? _atomLink(xml.XmlElement entry) {
    final links = entry.findElements('link', namespaceUri: '*').toList();
    for (final link in links) {
      final rel = link.getAttribute('rel')?.toLowerCase();
      if ((rel == null || rel == 'alternate') &&
          link.getAttribute('href') != null) {
        return link.getAttribute('href');
      }
    }
    for (final link in links) {
      final href = link.getAttribute('href');
      if (href != null) return href;
    }
    return null;
  }

  static String? _text(xml.XmlElement parent, List<String> names) {
    for (final name in names) {
      final element = parent.findElements(name, namespaceUri: '*').firstOrNull;
      if (element != null) {
        final text = element.innerText.trim();
        if (text.isNotEmpty) return text;
      }
    }
    return null;
  }

  static String _entryContent(
    xml.XmlElement entry,
    bool isAtom,
    String baseUrl,
  ) {
    final names = isAtom
        ? const ['content', 'summary']
        : const ['encoded', 'content', 'description'];
    for (final name in names) {
      final element = entry.findElements(name, namespaceUri: '*').firstOrNull;
      if (element == null) continue;
      final type = element.getAttribute('type')?.toLowerCase();
      if (type == 'xhtml') {
        // XHTML 内容以子节点形式存在，去掉包裹标签后按 HTML 清洗
        final inner = element.children.map((n) => n.toXmlString()).join('');
        final cleaned = HtmlCleaner.cleanFragment(inner);
        if (cleaned.isNotEmpty) return cleaned;
      } else if (type == 'html' || type == 'text/html') {
        final cleaned = HtmlCleaner.cleanFragment(element.innerText);
        if (cleaned.isNotEmpty) return cleaned;
      } else {
        final raw = element.innerText.trim();
        if (raw.isEmpty) continue;
        final cleaned = raw.contains('<')
            ? HtmlCleaner.cleanFragment(raw)
            : HtmlCleaner.plainText(raw);
        if (cleaned.isNotEmpty) return cleaned;
      }
    }
    return '';
  }
}

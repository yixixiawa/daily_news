import '../../core/log.dart';
import '../../models/raw_article.dart';
import '../extraction/article_extractor.dart';
import '../extraction/content_normalizer.dart';
import 'collector_interface.dart';

/// 网页 Collector：只提取给定 URL 的正文，不做页面发现或连锁抓取。
class WebpageCollector implements Collector {
  const WebpageCollector();

  @override
  List<String> get supportedTypes => const ['webpage'];

  @override
  Future<CollectionOutcome> collect(CollectorRequest request) async {
    final endpoint = request.endpoint;
    final url = ContentNormalizer.canonicalUrl(endpoint.endpointUrl);
    if (url == null) {
      return const CollectionOutcome(
        status: CollectorStatus.failed,
        error: '入口地址不安全或格式不正确',
      );
    }
    if (request.maxItems <= 0) {
      return const CollectionOutcome(
        status: CollectorStatus.failed,
        error: '采集上限为 0，未发起请求',
      );
    }
    try {
      final payload = await request.fetcher.fetch(
        Uri.parse(url),
        maxBytes: request.maxBodyBytes,
        timeout: request.timeout,
      );
      final extracted = ArticleExtractor.extract(
        payload.decodeText(),
        url: payload.uri.toString(),
      );
      final article = CollectedArticle(
        originalUrl: endpoint.endpointUrl,
        canonicalUrl: extracted.canonicalUrl,
        title: extracted.title,
        content: extracted.content,
        summary: extracted.summary,
        author: extracted.author,
        publishedAt: extracted.publishedAt,
        fetchedAt: DateTime.now().toUtc(),
        language: extracted.language,
        contentType: extracted.contentType,
        extractionStatus: extracted.status,
        extractionError: extracted.error,
      );
      return CollectionOutcome(
        status: extracted.status == ExtractionStatus.failed
            ? CollectorStatus.failed
            : extracted.status == ExtractionStatus.partial
            ? CollectorStatus.partialSuccess
            : CollectorStatus.success,
        articles: [article],
        requestsMade: 1,
        bytesDownloaded: payload.bytes.length,
        error: extracted.error,
      );
    } on BudgetStopException {
      rethrow;
    } catch (e, st) {
      AppLog.fail(Layers.collector, 'WebpageCollector.collect ($url)', e, st);
      return CollectionOutcome(
        status: CollectorStatus.failed,
        error: '网页获取失败：$e',
      );
    }
  }
}

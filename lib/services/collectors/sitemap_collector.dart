import 'package:xml/xml.dart' as xml;

import '../../core/log.dart';
import '../extraction/content_normalizer.dart';
import 'collector_interface.dart';

/// Sitemap Collector：只发现页面 URL，不抓取正文。
/// 正文提取交由 [WebpageCollector] 作为独立的受控步骤执行。
class SitemapCollector implements Collector {
  const SitemapCollector();

  @override
  List<String> get supportedTypes => const ['sitemap'];

  @override
  Future<CollectionOutcome> collect(CollectorRequest request) async {
    final endpoint = request.endpoint;
    final url = ContentNormalizer.canonicalUrl(endpoint.endpointUrl);
    if (url == null) {
      return const CollectionOutcome(
        status: CollectorStatus.failed,
        error: 'Sitemap 地址不安全或格式不正确',
      );
    }
    final limit = request.maxItems.clamp(0, 500);
    if (limit == 0) {
      return const CollectionOutcome(
        status: CollectorStatus.failed,
        error: '发现上限为 0，未发起请求',
      );
    }
    try {
      final payload = await request.fetcher.fetch(
        Uri.parse(url),
        maxBytes: request.maxBodyBytes,
        timeout: request.timeout,
      );
      final document = xml.XmlDocument.parse(payload.decodeText());
      final root = document.rootElement.localName.toLowerCase();
      if (root != 'urlset' && root != 'sitemapindex') {
        return CollectionOutcome(
          status: CollectorStatus.failed,
          requestsMade: 1,
          bytesDownloaded: payload.bytes.length,
          error: '不是有效的 Sitemap（根节点为 $root）',
        );
      }
      final tag = root == 'urlset' ? 'url' : 'sitemap';
      final all = document.findAllElements(tag, namespaceUri: '*').toList();
      final discovered = <DiscoveredPage>[];
      for (final node in all.take(limit)) {
        final loc = node
            .findElements('loc', namespaceUri: '*')
            .firstOrNull
            ?.innerText;
        final canonical = ContentNormalizer.canonicalUrl(loc, baseUrl: url);
        if (canonical == null) continue;
        discovered.add(
          DiscoveredPage(
            url: canonical,
            lastModified: ContentNormalizer.parsePublishedDate(
              node
                  .findElements('lastmod', namespaceUri: '*')
                  .firstOrNull
                  ?.innerText,
            ),
          ),
        );
      }
      if (discovered.isEmpty) {
        return CollectionOutcome(
          status: CollectorStatus.failed,
          requestsMade: 1,
          bytesDownloaded: payload.bytes.length,
          error: 'Sitemap 中没有合法页面地址',
        );
      }
      return CollectionOutcome(
        status: all.length > limit
            ? CollectorStatus.partialSuccess
            : CollectorStatus.success,
        discoveredPages: discovered,
        requestsMade: 1,
        bytesDownloaded: payload.bytes.length,
        error: all.length > limit ? '仅发现前 $limit 个页面（共 ${all.length} 个）' : null,
      );
    } on BudgetStopException {
      rethrow;
    } catch (e, st) {
      AppLog.fail(Layers.collector, 'SitemapCollector.collect ($url)', e, st);
      return CollectionOutcome(
        status: CollectorStatus.failed,
        error: 'Sitemap 获取或解析失败：$e',
      );
    }
  }
}

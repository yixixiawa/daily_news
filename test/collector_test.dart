import 'dart:convert';
import 'dart:typed_data';

import 'package:daily_news/core/task/task_cancellation.dart';
import 'package:daily_news/models/raw_article.dart';
import 'package:daily_news/models/source_endpoint.dart';
import 'package:daily_news/services/collectors/collector_interface.dart';
import 'package:daily_news/services/collectors/rss_collector.dart';
import 'package:daily_news/services/collectors/sitemap_collector.dart';
import 'package:daily_news/services/collectors/webpage_collector.dart';
import 'package:daily_news/services/extraction/article_extractor.dart';
import 'package:daily_news/services/extraction/content_normalizer.dart';
import 'package:daily_news/services/extraction/html_cleaner.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

/// 用固定样本模拟远端响应，验证真实解析逻辑而不是伪造采集结果。
class FixtureFetcher implements ContentFetcher {
  FixtureFetcher(this.pages);

  final Map<String, String> pages;
  int requests = 0;

  @override
  Future<HttpPayload> fetch(
    Uri uri, {
    int maxBytes = SafeContentFetcher.defaultMaxBytes,
    Duration timeout = SafeContentFetcher.defaultTimeout,
    TaskCancellationToken? token,
  }) async {
    requests++;
    final body = pages[uri.toString()];
    if (body == null) {
      throw const CollectionFetchException('样本中不存在该地址');
    }
    final bytes = utf8.encode(body);
    if (bytes.length > maxBytes) {
      throw const CollectionFetchException('响应体超过大小上限');
    }
    return HttpPayload(
      uri: uri,
      bytes: bytes,
      contentType: 'text/html; charset=utf-8',
      statusCode: 200,
    );
  }
}

SourceEndpoint endpoint(String url, String type) => SourceEndpoint(
  endpointId: 'ep_test',
  sourceId: 'src_test',
  endpointUrl: url,
  endpointType: type,
);

const rssSample = '''<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:content="http://purl.org/rss/1.0/modules/content/">
  <channel>
    <title>示例新闻</title>
    <item>
      <title>首条真实报道</title>
      <link>https://news.example.com/a/1</link>
      <pubDate>Tue, 24 Dec 2026 08:15:00 GMT</pubDate>
      <author>编辑部</author>
      <description><![CDATA[<p>这段正文来自订阅源，包含足够长度的实际内容，用来验证 RSS Collector 能提取标题、正文、作者与发布时间并清洗无关的页面元素。文章中的事实和信息均来自示例订阅样本，不会由模型自行补写，也不会把导航或广告脚本混入正文。</p><script>alert('bad')</script>]]></description>
    </item>
    <item>
      <title>需要抓取原文的报道</title>
      <link>https://news.example.com/a/2</link>
      <description>短摘要</description>
    </item>
  </channel>
</rss>''';

const atomSample = '''<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
  <title>研究动态</title>
  <entry>
    <title>Atom 条目：新模型发布</title>
    <link rel="alternate" href="/entries/atom-1"/>
    <published>2026-12-23T09:30:00Z</published>
    <author><name>研究员</name></author>
    <content type="html">&lt;p&gt;这是 Atom 订阅内容里的真实正文段落，长度足以直接作为文章正文保存，不需要额外请求原文页面，也不会被 AI 补写任何内容。文中保留原始发布时间、作者与来源链接，便于后续编译阶段进行来源追溯与事件合并。&lt;/p&gt;</content>
  </entry>
</feed>''';

const articleHtml = '''<!doctype html>
<html lang="zh-CN"><head>
  <title>网页正文标题</title>
  <meta property="article:published_time" content="2026-12-22T06:00:00Z">
  <meta name="author" content="作者甲">
  <meta name="description" content="网页摘要">
</head><body>
  <nav class="navbar">导航 首页 关于我们 广告</nav>
  <div class="ad-banner">广告内容 ABC</div>
  <article>
    <h1>网页正文标题</h1>
    <p>这是网页正文的第一段，内容真实来自样本页面。它包含完整的叙述与事实描述，用于验证网页正文提取可以过滤页面中的无关元素。</p>
    <p>这是网页正文的第二段，进一步补充事件背景与影响。页面侧栏、评论与底部版权信息不应出现在提取结果中。</p>
  </article>
  <aside class="sidebar">侧栏推荐</aside>
  <footer class="footer">版权所有</footer>
  <script>var tracking = "不要进入正文";</script>
</body></html>''';

const sitemapSample = '''<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
  <url><loc>https://blog.example.com/p/1</loc><lastmod>2026-12-22</lastmod></url>
  <url><loc>https://blog.example.com/p/2</loc></url>
  <url><loc>http://127.0.0.1/private</loc></url>
</urlset>''';

const sitemapIndexSample = '''<?xml version="1.0" encoding="UTF-8"?>
<sitemapindex xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
  <sitemap><loc>https://blog.example.com/sitemap-1.xml</loc></sitemap>
  <sitemap><loc>https://blog.example.com/sitemap-2.xml</loc></sitemap>
</sitemapindex>''';

void main() {
  test('RSS Collector 提取真实条目并在正文不足时受控抓取原文', () async {
    final fetcher = FixtureFetcher({
      'https://news.example.com/feed.xml': rssSample,
      'https://news.example.com/a/2': articleHtml,
    });
    final outcome = await const RssCollector().collect(
      CollectorRequest(
        endpoint: endpoint('https://news.example.com/feed.xml', 'rss'),
        sourceId: 'src_test',
        fetcher: fetcher,
      ),
    );
    expect(outcome.status, CollectorStatus.success);
    expect(outcome.articles, hasLength(2));
    expect(fetcher.requests, 2); // 1 个 feed + 1 篇补抓原文（首条正文已足够）
    expect(outcome.articles.first.title, '首条真实报道');
    expect(outcome.articles.first.content, contains('这段正文来自订阅源'));
    expect(outcome.articles.first.content, isNot(contains('alert')));
    expect(outcome.articles.first.author, '编辑部');
    expect(
      outcome.articles.first.publishedAt,
      DateTime.utc(2026, 12, 24, 8, 15),
    );
    expect(outcome.articles.last.title, '需要抓取原文的报道');
    expect(outcome.articles.last.content, contains('网页正文的第一段'));
    expect(outcome.articles.last.content, isNot(contains('导航')));
    expect(outcome.articles.last.content, isNot(contains('广告')));
    expect(outcome.articles.last.content, isNot(contains('tracking')));
  });

  test('Atom Collector 解析相对链接、实体编码与发布时间', () async {
    final fetcher = FixtureFetcher({
      'https://research.example.org/atom.xml': atomSample,
    });
    final outcome = await const RssCollector().collect(
      CollectorRequest(
        endpoint: endpoint('https://research.example.org/atom.xml', 'atom'),
        sourceId: 'src_test',
        fetcher: fetcher,
      ),
    );
    expect(outcome.status, CollectorStatus.success);
    expect(fetcher.requests, 1);
    final article = outcome.articles.single;
    expect(article.canonicalUrl, 'https://research.example.org/entries/atom-1');
    expect(article.title, 'Atom 条目：新模型发布');
    expect(article.content, contains('这是 Atom 订阅内容里的真实正文段落'));
    expect(article.author, '研究员');
    expect(article.publishedAt, DateTime.utc(2026, 12, 23, 9, 30));
    expect(article.extractionStatus, ExtractionStatus.success);
  });

  test('Webpage Collector 提取正文，失败时给出明确状态不补写', () async {
    final fetcher = FixtureFetcher({
      'https://site.example.com/post': articleHtml,
    });
    final outcome = await const WebpageCollector().collect(
      CollectorRequest(
        endpoint: endpoint('https://site.example.com/post', 'webpage'),
        sourceId: 'src_test',
        fetcher: fetcher,
      ),
    );
    expect(outcome.status, CollectorStatus.success);
    final article = outcome.articles.single;
    expect(article.title, '网页正文标题');
    expect(article.author, '作者甲');
    expect(article.publishedAt, DateTime.utc(2026, 12, 22, 6));
    expect(article.content, isNot(contains('ABC')));
    expect(article.content, isNot(contains('版权所有')));

    final failed = await const WebpageCollector().collect(
      CollectorRequest(
        endpoint: endpoint('https://site.example.com/missing', 'webpage'),
        sourceId: 'src_test',
        fetcher: fetcher,
      ),
    );
    expect(failed.status, CollectorStatus.failed);
    expect(failed.error, contains('样本中不存在该地址'));
    expect(failed.articles, isEmpty);

    final empty = await const WebpageCollector().collect(
      CollectorRequest(
        endpoint: endpoint('https://site.example.com/post', 'webpage'),
        sourceId: 'src_test',
        fetcher: FixtureFetcher({
          'https://site.example.com/post': '<html><body></body></html>',
        }),
      ),
    );
    expect(empty.status, CollectorStatus.failed);
    expect(empty.error, contains('未能提取网页标题'));
  });

  test('Sitemap Collector 只发现页面并排除不安全地址', () async {
    final fetcher = FixtureFetcher({
      'https://blog.example.com/sitemap.xml': sitemapSample,
      'https://blog.example.com/index.xml': sitemapIndexSample,
    });
    final outcome = await const SitemapCollector().collect(
      CollectorRequest(
        endpoint: endpoint('https://blog.example.com/sitemap.xml', 'sitemap'),
        sourceId: 'src_test',
        fetcher: fetcher,
      ),
    );
    expect(outcome.status, CollectorStatus.success);
    expect(outcome.articles, isEmpty); // 发现与提取不混在一起
    expect(outcome.discoveredPages.map((p) => p.url), [
      'https://blog.example.com/p/1',
      'https://blog.example.com/p/2',
    ]);
    expect(
      outcome.discoveredPages.first.lastModified,
      DateTime.utc(2026, 12, 22),
    );

    final index = await const SitemapCollector().collect(
      CollectorRequest(
        endpoint: endpoint('https://blog.example.com/index.xml', 'sitemap'),
        sourceId: 'src_test',
        fetcher: fetcher,
      ),
    );
    expect(index.discoveredPages, hasLength(2));
  });

  test('内容标准化：日期、空白、安全 URL 与指纹', () {
    expect(
      ContentNormalizer.parsePublishedDate('Wed, 23 Dec 2026 17:30:00 +0800'),
      DateTime.utc(2026, 12, 23, 9, 30),
    );
    expect(
      ContentNormalizer.normalizeWhitespace('a\u00A0  b\r\n\r\n\r\nc'),
      'a b\n\nc',
    );
    expect(
      ContentNormalizer.canonicalUrl(
        '/p/1#top',
        baseUrl: 'https://a.example/x',
      ),
      'https://a.example/p/1',
    );
    expect(ContentNormalizer.canonicalUrl('http://127.0.0.1/admin'), isNull);
    expect(ContentNormalizer.canonicalUrl('http://localhost/admin'), isNull);
    expect(
      ContentNormalizer.fingerprint(
        canonicalUrl: 'https://a.example/1',
        title: '相同标题',
        content: '这是一段足够长的相同正文内容，用于验证跨来源去重时的指纹一致性。',
      ),
      ContentNormalizer.fingerprint(
        canonicalUrl: 'https://b.example/2',
        title: '相同标题',
        content: '这是一段足够长的相同正文内容，用于验证跨来源去重时的指纹一致性。',
      ),
    );
    final extractor = ArticleExtractor.extract(
      articleHtml,
      url: 'https://site.example.com/post',
    );
    expect(extractor.status, ExtractionStatus.success);
    expect(extractor.summary, isNotEmpty);
    expect(HtmlCleaner.cleanFragment('<p>A &amp; B</p><nav>菜单</nav>'), 'A & B');
  });

  test('SafeContentFetcher 拒绝重定向、超限与非安全地址', () async {
    final dio = Dio(BaseOptions(followRedirects: false));
    dio.httpClientAdapter = _StubAdapter([
      ResponseBody.fromString(
        '',
        302,
        headers: {
          'location': ['https://other.example/'],
        },
      ),
    ]);
    final fetcher = SafeContentFetcher(dio: dio);
    await expectLater(
      fetcher.fetch(Uri.parse('https://news.example.com/feed')),
      throwsA(isA<CollectionFetchException>()),
    );

    dio.httpClientAdapter = _StubAdapter([
      ResponseBody.fromString('x' * 100, 200),
    ]);
    await expectLater(
      fetcher.fetch(Uri.parse('https://news.example.com/feed'), maxBytes: 10),
      throwsA(isA<CollectionFetchException>()),
    );

    await expectLater(
      fetcher.fetch(Uri.parse('http://127.0.0.1/secret')),
      throwsA(isA<CollectionFetchException>()),
    );
  });
}

class _StubAdapter implements HttpClientAdapter {
  _StubAdapter(this.responses);

  final List<ResponseBody> responses;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => responses.removeAt(0);

  @override
  void close({bool force = false}) {}
}

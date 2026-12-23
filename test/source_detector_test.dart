import 'package:daily_news/services/discovery/source_detector.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('非法 URL 被拒绝', () {
    for (final url in [
      'ftp://example.com/feed',
      'not a url',
      'https://localhost/feed',
      'https://127.0.0.1/feed',
      'https://[::1]/feed',
      'https://user@example.com/feed',
      'https://example.com:8080/feed',
      'https://-bad.example/feed',
    ]) {
      expect(
        () => SourceDetector.requireSafeUrl(url),
        throwsFormatException,
        reason: url,
      );
    }
  });

  test('合法 URL 和路径初判', () {
    expect(
      SourceDetector.requireSafeUrl(' https://EXAMPLE.com/feed ').host,
      'example.com',
    );
    expect(SourceDetector.detectFromUrl('https://example.com/feed.xml'), 'rss');
    expect(
      SourceDetector.detectFromUrl('https://example.com/sitemap.xml'),
      'sitemap',
    );
    expect(SourceDetector.detectFromUrl('https://example.com/about'), isNull);
  });

  test('内容初判覆盖 RSS、Atom、网页、Sitemap 与未知内容', () {
    expect(
      SourceDetector.detectFromContent('<?xml?><rss version="2.0">', null),
      'rss',
    );
    expect(
      SourceDetector.detectFromContent(
        '<feed xmlns="http://www.w3.org/2005/Atom">',
        null,
      ),
      'atom',
    );
    expect(
      SourceDetector.detectFromContent('<!doctype html><html>', null),
      'webpage',
    );
    expect(SourceDetector.detectFromContent('<urlset>', null), 'sitemap');
    expect(SourceDetector.detectFromContent('<sitemapindex>', null), 'sitemap');
    expect(SourceDetector.detectFromContent('<unknown>', null), isNull);
  });
}

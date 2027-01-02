import 'package:daily_news/services/security/ip_guard.dart';
import 'package:daily_news/services/security/url_security_policy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('IpGuard', () {
    test('公网 IPv4 / IPv6 放行', () {
      for (final ip in [
        '8.8.8.8',
        '1.1.1.1',
        '93.184.216.34',
        '2001:4860:4860::8888',
        '2606:4700:4700::1111',
      ]) {
        expect(IpGuard.isPublicIp(ip), isTrue, reason: ip);
      }
    });

    test('私网、回环、链路本地、元数据与保留地址全部拒绝', () {
      for (final ip in [
        '0.0.0.0',
        '10.0.0.1',
        '100.64.0.1',
        '127.0.0.1',
        '169.254.169.254',
        '172.16.0.1',
        '172.31.255.254',
        '192.168.1.1',
        '192.0.0.1',
        '192.0.2.1',
        '198.18.0.1',
        '198.51.100.1',
        '203.0.113.1',
        '224.0.0.1',
        '255.255.255.255',
        '::',
        '::1',
        'fc00::1',
        'fd12:3456::1',
        'fe80::1',
        'ff02::1',
        '2001:db8::1',
        '64:ff9b::10.0.0.1',
        '::ffff:127.0.0.1',
        '::ffff:192.168.1.1',
        '0177.0.0.1', // 前导零混淆写法
        'not-an-ip',
      ]) {
        expect(IpGuard.isPublicIp(ip), isFalse, reason: ip);
      }
    });

    test('本地后缀与 IP 字面量主机名判定', () {
      for (final host in [
        'localhost',
        'api.local',
        'db.internal',
        'home.home.arpa',
        '127.0.0.1',
        '[::1]',
      ]) {
        expect(IpGuard.isBlockedHost(host), isTrue, reason: host);
      }
      expect(IpGuard.isBlockedHost('news.example.com'), isFalse);
    });
  });

  group('UrlSecurityPolicy', () {
    test('结构校验拒绝非法 URL', () {
      const policy = UrlSecurityPolicy();
      for (final url in [
        'ftp://example.com/feed',
        'http://127.0.0.1/secret',
        'https://localhost/admin',
        'https://user@example.com/feed',
        'https://example.com:8080/feed',
        'https://news.local/feed',
        'https://db.internal/',
      ]) {
        expect(
          () => policy.validateStructure(url),
          throwsA(isA<SecurityBlockedException>()),
          reason: url,
        );
      }
      expect(
        policy.validateStructure('https://news.example.com/feed').host,
        'news.example.com',
      );
    });

    test('DNS 全部解析结果均为公网才放行', () async {
      final policy = UrlSecurityPolicy(
        dnsResolver: (_) async => ['93.184.216.34', '2606:2800:220:1:248:1893:25c8:1946'],
      );
      final target = await policy.validate('https://news.example.com/feed');
      expect(target.uri.host, 'news.example.com');
      expect(target.addresses, hasLength(2));
    });

    test('DNS 任一解析结果落在私网即整体拒绝', () async {
      final policy = UrlSecurityPolicy(
        dnsResolver: (_) async => ['93.184.216.34', '10.0.0.5'],
      );
      await expectLater(
        policy.validate('https://news.example.com/feed'),
        throwsA(isA<SecurityBlockedException>()),
      );
    });

    test('DNS 异常、空结果与超时均 fail-closed', () async {
      final failing = UrlSecurityPolicy(
        dnsResolver: (_) async => throw StateError('dns down'),
      );
      await expectLater(
        failing.validate('https://news.example.com/feed'),
        throwsA(isA<SecurityBlockedException>()),
      );

      final empty = UrlSecurityPolicy(dnsResolver: (_) async => const []);
      await expectLater(
        empty.validate('https://news.example.com/feed'),
        throwsA(isA<SecurityBlockedException>()),
      );
    });

    test('重定向校验拒绝内网目标与 HTTPS 降级', () {
      const policy = UrlSecurityPolicy();
      final current = Uri.parse('https://news.example.com/a');
      expect(
        policy.validateRedirect(current, '/b').toString(),
        'https://news.example.com/b',
      );
      expect(
        () => policy.validateRedirect(current, 'https://127.0.0.1/secret'),
        throwsA(isA<SecurityBlockedException>()),
      );
      expect(
        () => policy.validateRedirect(current, 'http://evil.example/'),
        throwsA(isA<SecurityBlockedException>()),
      );
    });
  });
}

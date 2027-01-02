import 'dart:io';

import '../discovery/source_detector.dart';
import 'ip_guard.dart';

/// 可注入的 DNS 解析器；返回目标主机的全部 A / AAAA 地址字符串。
typedef DnsResolver = Future<List<String>> Function(String host);

/// 安全策略拒绝异常（统一对应错误分类 security_blocked）。
class SecurityBlockedException implements Exception {
  const SecurityBlockedException(this.reason, {this.host});

  final String reason;
  final String? host;

  @override
  String toString() =>
      '安全策略拦截：${host == null ? '' : '$host '}$reason';
}

/// 一次通过完整校验的目标：结构化 URI + 已校验的公网解析结果。
class ValidatedTarget {
  const ValidatedTarget({required this.uri, required this.addresses});

  final Uri uri;
  final List<String> addresses;
}

/// 统一 URL 安全策略（P3.1-A）。
///
/// 分两层：
/// - [validateStructure]：同步结构校验，复用 `SourceDetector.requireSafeUrl`，
///   补充本地后缀与 IP 字面量判定，不访问网络；
/// - [validateNetwork]：实时 DNS 解析（不缓存），校验**全部** A / AAAA 结果
///   必须落在公网；解析失败、空结果或任一地址非公网一律 fail-closed。
///
/// 说明：Dart `dart:io` 的 HttpClient 未公开「连接级 IP 绑定 + HTTPS SNI」
/// 接口，因此防 DNS Rebinding 采用「每次请求实时重解析 + 全量公网校验 +
/// 禁止自动重定向 + 逐跳重校验」策略；连接级 IP pinning 属于残余风险
/// （彻底解决需原生网络层支持，推测）。
class UrlSecurityPolicy {
  const UrlSecurityPolicy({
    this.dnsResolver,
    this.maxRedirects = 3,
  });

  final DnsResolver? dnsResolver;
  final int maxRedirects;

  /// 结构校验（同步、纯本地，不查 DNS）。
  Uri validateStructure(String url) {
    final Uri uri;
    try {
      uri = SourceDetector.requireSafeUrl(url);
    } catch (e) {
      throw SecurityBlockedException('URL 结构不合规：$e');
    }
    if (IpGuard.isBlockedHost(uri.host)) {
      throw SecurityBlockedException(
        '不允许本地地址或 IP 字面量',
        host: uri.host,
      );
    }
    return uri;
  }

  /// 网络校验：实时 DNS 解析与全量公网地址判定，异常一律 fail-closed。
  Future<List<String>> validateNetwork(Uri uri) async {
    final resolver = dnsResolver ?? defaultDnsResolver;
    final List<String> addresses;
    try {
      addresses = await resolver(uri.host).timeout(const Duration(seconds: 8));
    } catch (e) {
      throw SecurityBlockedException('DNS 解析失败：$e', host: uri.host);
    }
    if (addresses.isEmpty) {
      throw SecurityBlockedException('DNS 无解析结果', host: uri.host);
    }
    for (final address in addresses) {
      if (!IpGuard.isPublicIp(address)) {
        throw SecurityBlockedException(
          '解析结果包含非公网地址：$address',
          host: uri.host,
        );
      }
    }
    return addresses;
  }

  /// 完整校验：结构 + DNS/IP。
  Future<ValidatedTarget> validate(String url) async {
    final uri = validateStructure(url);
    final addresses = await validateNetwork(uri);
    return ValidatedTarget(uri: uri, addresses: addresses);
  }

  /// 校验重定向目标：重新做结构校验，并禁止 HTTPS → HTTP 降级。
  Uri validateRedirect(Uri current, String location) {
    final Uri next;
    try {
      next = validateStructure(current.resolve(location).toString());
    } on SecurityBlockedException {
      rethrow;
    }
    if (current.isScheme('https') && !next.isScheme('https')) {
      throw SecurityBlockedException('禁止 HTTPS → HTTP 降级', host: next.host);
    }
    return next;
  }

  /// 生产 DNS 解析器：查询全部 A / AAAA 记录。
  static Future<List<String>> defaultDnsResolver(String host) async {
    final records = await InternetAddress.lookup(
      host,
      type: InternetAddressType.any,
    );
    return [for (final record in records) record.address];
  }
}

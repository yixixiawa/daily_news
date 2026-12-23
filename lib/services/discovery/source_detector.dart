import 'dart:convert';

/// URL 结构校验与入口类型识别。纯 Dart，便于离线测试。
class SourceDetector {
  SourceDetector._();

  static final _hostLabel = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');
  static final _ipv4 = RegExp(r'^\d{1,3}(\.\d{1,3}){3}$');

  /// 仅做本地结构检查；不等于完成域名白名单或 DNS/IP 安全检查。
  static Uri requireSafeUrl(String value) {
    final url = value.trim();
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !uri.hasScheme ||
        !uri.isScheme('http') && !uri.isScheme('https')) {
      throw FormatException('只支持完整的 HTTP / HTTPS 地址');
    }
    if (uri.host.isEmpty || uri.userInfo.isNotEmpty) {
      throw const FormatException('地址不能包含用户信息，且必须包含域名');
    }
    if (uri.hasPort && uri.port != 80 && uri.port != 443) {
      throw const FormatException('不允许非标准端口');
    }
    final host = uri.host.toLowerCase();
    if (host == 'localhost' ||
        host.endsWith('.localhost') ||
        _ipv4.hasMatch(host) ||
        host.contains(':')) {
      throw const FormatException('不允许本地地址或 IP 直连');
    }
    if (!_hostLabel.hasMatch(host.split('.').first) ||
        !host
            .split('.')
            .every((label) => label.isNotEmpty && _hostLabel.hasMatch(label))) {
      throw const FormatException('域名格式不合法');
    }
    return uri;
  }

  /// 基于路径的初判。识别不出时返回 null，绝不伪装成已识别 RSS。
  static String? detectFromUrl(String value) {
    final uri = Uri.tryParse(value.trim());
    if (uri == null) return null;
    final path = uri.path.toLowerCase();
    if (path.endsWith('.rss') ||
        path.endsWith('.atom') ||
        path.contains('/rss') ||
        path.contains('/feed')) {
      return 'rss';
    }
    if (path.contains('sitemap')) return 'sitemap';
    return null;
  }

  /// 根据受限响应样本识别。返回 null 表示没有识别成功，由用户手工选择。
  static String? detectFromContent(String sample, String? contentType) {
    final type = contentType?.toLowerCase() ?? '';
    final text = sample.trimLeft();
    final lower = text.toLowerCase();
    if (lower.startsWith('<rss') ||
        lower.contains('<rss') ||
        type.contains('application/rss')) {
      return 'rss';
    }
    if (lower.startsWith('<feed') ||
        lower.contains('<feed') ||
        type.contains('application/atom')) {
      return 'atom';
    }
    if (lower.startsWith('<urlset') ||
        lower.contains('<urlset') ||
        lower.startsWith('<sitemapindex') ||
        lower.contains('<sitemapindex') ||
        type.contains('application/xml') && lower.contains('<sitemap')) {
      return 'sitemap';
    }
    if (lower.startsWith('<!doctype html') ||
        lower.startsWith('<html') ||
        type.contains('text/html')) {
      return 'webpage';
    }
    return null;
  }

  static String? inferParserType(String endpointType) => switch (endpointType) {
    'rss' || 'atom' => 'feed',
    'sitemap' => 'sitemap',
    'webpage' => 'html',
    _ => null,
  };

  static String? decodeSample(List<int> bytes, String? contentType) {
    try {
      final encoding =
          contentType?.toLowerCase().contains('charset=iso-8859-1') == true
          ? latin1
          : utf8;
      return encoding == utf8
          ? Utf8Decoder(allowMalformed: true).convert(bytes)
          : latin1.decode(bytes);
    } catch (_) {
      return null;
    }
  }
}

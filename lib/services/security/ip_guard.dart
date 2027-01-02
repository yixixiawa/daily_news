/// IP 地址公网性判定（纯 Dart，无 Flutter / dart:io 依赖）。
///
/// 用于 SSRF 防护：任何解析结果落入私网、回环、链路本地、云元数据地址或
/// 保留地址时，一律视为不安全。判定失败（无法解析）时按不安全处理。
class IpGuard {
  IpGuard._();

  /// 仅当 [raw] 是明确的公网 IPv4 / IPv6 字面量时返回 true。
  static bool isPublicIp(String raw) {
    final ip = raw.trim().toLowerCase().replaceAll(RegExp(r'^\[|\]$'), '');
    final v4 = _parseIPv4(ip);
    if (v4 != null) return _isPublicIPv4(v4);
    final v6 = _parseIPv6(ip);
    if (v6 != null) return _isPublicIPv6(v6);
    return false;
  }

  /// 主机名是否为禁止的本地后缀或 IP 字面量。
  ///
  /// 注意：这只是结构层初筛，不能替代 DNS 解析后的 IP 判定。
  static bool isBlockedHost(String host) {
    final h = host
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'^\[|\]$'), '')
        .replaceAll(RegExp(r'\.$'), '');
    if (h.isEmpty) return true;
    if (h == 'localhost' ||
        h.endsWith('.localhost') ||
        h.endsWith('.local') ||
        h.endsWith('.internal') ||
        h.endsWith('.home.arpa') ||
        h.endsWith('.test') ||
        h.endsWith('.invalid')) {
      return true;
    }
    return _parseIPv4(h) != null || _parseIPv6(h) != null;
  }

  static List<int>? _parseIPv4(String s) {
    final parts = s.split('.');
    if (parts.length != 4) return null;
    final out = <int>[];
    for (final p in parts) {
      // 拒绝前导零（0177.0.0.1 等八进制混淆写法）和非十进制字符。
      if (p.isEmpty || p.length > 3 || (p.length > 1 && p.startsWith('0'))) {
        return null;
      }
      if (!RegExp(r'^\d+$').hasMatch(p)) return null;
      final n = int.tryParse(p);
      if (n == null || n < 0 || n > 255) return null;
      out.add(n);
    }
    return out;
  }

  /// 解析 IPv6（含 `::` 压缩与末尾 IPv4 嵌入形式），失败返回 null。
  static List<int>? _parseIPv6(String s) {
    if (!s.contains(':')) return null;
    var ip = s;
    final lastColon = ip.lastIndexOf(':');
    final tail = ip.substring(lastColon + 1);
    if (tail.contains('.')) {
      final v4 = _parseIPv4(tail);
      if (v4 == null) return null;
      final hi = (v4[0] << 8) | v4[1];
      final lo = (v4[2] << 8) | v4[3];
      ip =
          '${ip.substring(0, lastColon)}:'
          '${hi.toRadixString(16)}:${lo.toRadixString(16)}';
    }

    final firstDouble = ip.indexOf('::');
    if (firstDouble != -1 && ip.indexOf('::', firstDouble + 2) != -1) {
      return null;
    }
    final left = firstDouble == -1 ? ip : ip.substring(0, firstDouble);
    final right = firstDouble == -1 ? '' : ip.substring(firstDouble + 2);
    final leftParts = left.isEmpty ? <String>[] : left.split(':');
    final rightParts = right.isEmpty ? <String>[] : right.split(':');
    if (firstDouble == -1 && leftParts.length != 8) return null;
    if (firstDouble != -1 && leftParts.length + rightParts.length >= 8) {
      return null;
    }

    List<int> parseGroups(List<String> groups) {
      final out = <int>[];
      for (final g in groups) {
        if (g.isEmpty || g.length > 4 || !RegExp(r'^[0-9a-fA-F]+$').hasMatch(g)) {
          return const [-1];
        }
        out.add(int.parse(g, radix: 16));
      }
      return out;
    }

    final l = parseGroups(leftParts);
    final r = parseGroups(rightParts);
    if ([...l, ...r].any((x) => x < 0)) return null;
    final fill = List<int>.filled(8 - l.length - r.length, 0);
    return [...l, ...fill, ...r];
  }

  static bool _inCidr(List<int> ip, List<int> network, int prefix) {
    int toInt(List<int> b) =>
        (b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3];
    final mask = prefix == 0 ? 0 : (0xFFFFFFFF << (32 - prefix)) & 0xFFFFFFFF;
    return (toInt(ip) & mask) == (toInt(network) & mask);
  }

  static bool _isPublicIPv4(List<int> b) {
    const blocked = <List<int>>[
      [0, 0, 0, 0], // "this network" / 0.0.0.0/8
      [10, 0, 0, 0], // 私网 10/8
      [100, 64, 0, 0], // CGNAT 100.64/10
      [127, 0, 0, 0], // 回环 127/8
      [169, 254, 0, 0], // 链路本地 + 云元数据 169.254.169.254
      [172, 16, 0, 0], // 私网 172.16/12
      [192, 0, 0, 0], // IETF 协议分配 192.0.0/24
      [192, 0, 2, 0], // TEST-NET-1
      [192, 168, 0, 0], // 私网 192.168/16
      [198, 18, 0, 0], // 基准测试 198.18/15
      [198, 51, 100, 0], // TEST-NET-2
      [203, 0, 113, 0], // TEST-NET-3
      [224, 0, 0, 0], // 组播 224/4
      [240, 0, 0, 0], // 保留（含 255.255.255.255）240/4
    ];
    const prefixes = <int>[8, 8, 10, 8, 16, 12, 24, 24, 16, 15, 24, 24, 4, 4];
    for (var i = 0; i < blocked.length; i++) {
      if (_inCidr(b, blocked[i], prefixes[i])) return false;
    }
    return true;
  }

  static bool _isPublicIPv6(List<int> g) {
    // :: 未指定地址
    if (g.every((x) => x == 0)) return false;
    // ::1 回环
    if (g[0] == 0 &&
        g[1] == 0 &&
        g[2] == 0 &&
        g[3] == 0 &&
        g[4] == 0 &&
        g[5] == 0 &&
        g[6] == 0 &&
        g[7] == 1) {
      return false;
    }
    // ::ffff:a.b.c.d（IPv4 映射）与 ::a.b.c.d（IPv4 兼容）
    if (g[0] == 0 && g[1] == 0 && g[2] == 0 && g[3] == 0 && g[4] == 0) {
      if (g[5] == 0 || g[5] == 0xFFFF) {
        return _isPublicIPv4([
          g[6] >> 8,
          g[6] & 0xFF,
          g[7] >> 8,
          g[7] & 0xFF,
        ]);
      }
    }
    // fc00::/7 ULA
    if ((g[0] & 0xFE00) == 0xFC00) return false;
    // fe80::/10 链路本地
    if ((g[0] & 0xFFC0) == 0xFE80) return false;
    // ff00::/8 组播
    if ((g[0] & 0xFF00) == 0xFF00) return false;
    // 2001:db8::/32 文档地址
    if (g[0] == 0x2001 && g[1] == 0x0DB8) return false;
    // 64:ff9b::/96 NAT64（可能映射私网 IPv4，保守拒绝）
    if (g[0] == 0x0064 && g[1] == 0xFF9B) return false;
    return true;
  }
}

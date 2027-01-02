import 'dart:async';

import 'package:dio/dio.dart';

import '../core/log.dart';
import '../models/domain_whitelist_entry.dart';
import 'database_service.dart';

/// 域名安全校验异常
class DomainBlockedException implements Exception {
  final String domain;
  DomainBlockedException(this.domain);

  @override
  String toString() => '域名安全拦截：$domain 不在白名单内，请求已被拒绝';
}

/// 域名安全服务
///
/// 安全策略：
/// 1. 仅允许白名单内的域名（支持后缀匹配与 re: 前缀正则）
/// 2. URL 解析防绕过：拒绝 IP 直连、非常规端口、用户信息欺骗（user@host）
/// 3. 相似字符钓鱼检测（如 g0v.cn 伪装 gov.cn、xn-- punycode 域名）
/// 4. 白名单存储于 SQLite，支持云端动态下发更新，无需发版
class DomainSecurityService {
  DomainSecurityService._();
  static final DomainSecurityService instance = DomainSecurityService._();

  /// 参与放行判定的规则（已启用 + 状态为 active）
  List<DomainWhitelistEntry> _whitelist = [];
  /// 全量规则（含待确认 / 已拒绝 / 已停用），供学习算法查询统计信号
  List<DomainWhitelistEntry> _allEntries = [];
  List<RegExp> _regexCache = [];
  DateTime _lastLoaded = DateTime.fromMillisecondsSinceEpoch(0);

  /// 刷新周期：白名单缓存 5 分钟
  static const _cacheDuration = Duration(minutes: 5);

  /// 并发加载合并锁：多个 Agent / Worker 同时触发刷新时只执行一次数据库读取。
  Future<void>? _loading;

  Future<void> _ensureLoaded({bool force = false}) async {
    bool fresh() =>
        DateTime.now().difference(_lastLoaded) < _cacheDuration &&
        _whitelist.isNotEmpty;
    if (!force && fresh()) return;

    final pending = _loading;
    if (pending != null) {
      await pending;
      if (!force && fresh()) return;
    }

    final loader = Completer<void>();
    _loading = loader.future;
    AppLog.enter(Layers.sec, '_ensureLoaded',
        force ? '强制刷新' : '缓存过期/未加载');
    try {
      _allEntries = await DatabaseService.instance.getAllWhitelistEntries();
      _whitelist = [
        for (final e in _allEntries)
          if (e.status == WhitelistStatus.active && e.isActive) e
      ];
      _regexCache = [
        for (final e in _whitelist)
          if (e.isRegex) RegExp(e.regexBody, caseSensitive: false)
      ];
      _lastLoaded = DateTime.now();
      AppLog.exit(Layers.sec, '_ensureLoaded',
          '生效 ${_whitelist.length} 条 / 全量 ${_allEntries.length} 条');
    } catch (e, st) {
      // 白名单加载失败：保留旧缓存（可能为空），由上层 fail-closed 拦截。
      AppLog.fail(Layers.sec, '_ensureLoaded', e, st);
      rethrow;
    } finally {
      if (identical(_loading, loader.future)) _loading = null;
      loader.complete();
    }
  }

  /// 云端下发白名单后调用，立即生效
  Future<void> refreshFromRemote(List<String> patterns) async {
    await DatabaseService.instance.syncWhitelistFromRemote(patterns);
    await _ensureLoaded(force: true);
  }

  /// 本地白名单变更后立即刷新缓存（例如新增了 AI 服务商域名）
  Future<void> refreshCache() => _ensureLoaded(force: true);

  /// 校验 URL 是否允许访问。返回 true=放行，false=拦截。
  Future<bool> isUrlAllowed(String url) async {
    AppLog.enter(Layers.sec, 'isUrlAllowed', url);
    try {
      await _ensureLoaded();
      final host = _extractSafeHost(url);
      if (host == null) {
        // 非法/危险 URL（IP 直连、非常规端口、钓鱼等）
        AppLog.warn(Layers.sec, 'isUrlAllowed 拒绝：URL 不合规 → $url');
        return false;
      }
      final allowed = _isHostAllowed(host);
      if (allowed) {
        AppLog.exit(Layers.sec, 'isUrlAllowed', '放行 $host');
      } else {
        AppLog.warn(Layers.sec, 'isUrlAllowed 拦截：未在白名单 → $host');
      }
      return allowed;
    } catch (e, st) {
      // 校验自身异常（如白名单库读取出错）：按"拒绝"处理并记录，避免静默放行。
      AppLog.fail(Layers.sec, 'isUrlAllowed', e, st);
      return false;
    }
  }

  /// 直接校验 host 是否放行（不做 URL 解析），供自动学习服务判定「是否已在名单内」
  Future<bool> isHostAllowed(String host) async {
    await _ensureLoaded();
    return _isHostAllowed(host.toLowerCase());
  }

  /// 提取并做防绕过校验。返回安全的 host，不安全则返回 null。
  String? _extractSafeHost(String url) {
    final Uri uri;
    try {
      uri = Uri.parse(url);
    } catch (_) {
      return null;
    }

    // 仅允许 http/https
    if (!uri.isScheme('http') && !uri.isScheme('https')) return null;

    final host = uri.host;
    if (host.isEmpty) return null;

    // 防 IP 直连绕过白名单
    if (_isIpLike(host)) return null;

    // 防用户信息欺骗：http://gov.cn@evil.com/
    if (uri.userInfo.isNotEmpty) return null;

    // 防非常规端口（仅允许 80/443/空）
    if (uri.hasPort && uri.port != 80 && uri.port != 443) return null;

    // 防 punycode 域名伪装（xn-- 开头的 IDNA 编码）
    final labels = host.split('.');
    if (labels.any((l) => l.toLowerCase().startsWith('xn--'))) return null;

    return host.toLowerCase();
  }

  bool _isIpLike(String host) {
    final ipV4 = RegExp(r'^\d{1,3}(\.\d{1,3}){3}$');
    final ipV6 = host.contains(':'); // [::1] 形式 Uri.host 会去掉括号
    return ipV4.hasMatch(host) || ipV6;
  }

  /// host 是否命中白名单（后缀匹配或正则匹配）
  bool _isHostAllowed(String host) {
    // 相似字符钓鱼检测：白名单匹配前先做 homoglyph 归一化对照
    final normalized = normalizeLookalike(host);

    // 归一化后能命中白名单、但原文不同 ⇒ 形似钓鱼域名，直接拒绝
    if (normalized != host && matchesWhitelistPattern(normalized)) {
      return false;
    }
    return matchesWhitelistPattern(host);
  }

  /// 判断 host 是否命中任一**生效中**的放行规则（精确 / 后缀 / 正则）
  ///
  /// 对外暴露：自动学习算法需要据此判断「同主体子域」等正向信号。
  bool matchesWhitelistPattern(String host) {
    final h = host.toLowerCase();
    for (final entry in _whitelist) {
      if (entry.isRegex) continue;
      final pattern = entry.domainPattern.toLowerCase();
      // 精确匹配 或 合法后缀匹配（gov.cn 匹配 www.gov.cn，但不匹配 evilgov.cn）
      if (h == pattern || h.endsWith('.$pattern')) return true;
    }
    for (final regex in _regexCache) {
      if (regex.hasMatch(h)) return true;
    }
    return false;
  }

  /// 该域名在规则库中的累计命中次数（含待确认/已拒绝条目）
  ///
  /// 用于学习算法的「重复出现即可信」信号。
  int hitCountOf(String host) {
    final h = host.toLowerCase();
    for (final e in _allEntries) {
      if (e.isRegex) continue;
      final pattern = e.domainPattern.toLowerCase();
      if (h == pattern || h.endsWith('.$pattern')) return e.hitCount;
    }
    return 0;
  }

  /// 将常见视觉混淆字符归一化（0->o, 1->l, 3->e, 5->s, rn->m 等）
  ///
  /// 对外暴露：学习服务需要用同一套归一化做形似钓鱼检测。
  String normalizeLookalike(String host) {
    return host
        .replaceAll('0', 'o')
        .replaceAll('1', 'l')
        .replaceAll('3', 'e')
        .replaceAll('5', 's')
        .replaceAll('rn', 'm')
        .replaceAll('vv', 'w');
  }
}

/// Dio 域名白名单拦截器
///
/// 所有网络请求必须经过本拦截器校验，拒绝非白名单域名的请求。
/// 用法：dio.interceptors.add(DomainWhitelistInterceptor());
class DomainWhitelistInterceptor extends Interceptor {
  final DomainSecurityService _security = DomainSecurityService.instance;

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    _security
        .isUrlAllowed(options.uri.toString())
        .then((allowed) {
          if (allowed) {
            AppLog.info(
                Layers.sec, '拦截器放行 → ${options.method} ${options.uri.host}');
            handler.next(options);
          } else {
            AppLog.warn(Layers.sec,
                '拦截器拒绝 → ${options.method} ${options.uri.host}（不在白名单）');
            handler.reject(
              DioException(
                requestOptions: options,
                type: DioExceptionType.unknown,
                error: DomainBlockedException(options.uri.host),
                message: '请求被域名白名单安全策略拦截',
              ),
            );
          }
        })
        .catchError((Object e, StackTrace st) {
      // fail-closed：校验链路异常一律拒绝，不得放行。
      AppLog.fail(Layers.sec, 'onRequest 校验异常', e, st);
      handler.reject(
        DioException(
          requestOptions: options,
          type: DioExceptionType.unknown,
          error: DomainBlockedException(options.uri.host),
          message: '请求被域名白名单安全策略拦截（校验异常）',
        ),
      );
    });
  }
}

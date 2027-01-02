import 'adapters/rss_search_provider.dart';
import '../security/url_security_policy.dart';
import 'search_provider.dart';

/// 搜索服务注册表（§5.3）：统一能力声明、启用状态与速率限制。
class SearchProviderRegistry {
  SearchProviderRegistry({Iterable<SearchProvider>? providers}) {
    for (final p in providers ?? const <SearchProvider>[]) {
      register(p);
    }
  }

  final Map<String, SearchProvider> _providers = {};
  final Map<String, bool> _enabled = {};
  final Map<String, DateTime> _lastCall = {};

  /// 生产默认注册表：仅包含真实供应商，不注册 Mock。
  factory SearchProviderRegistry.withRealProviders({
    UrlSecurityPolicy? policy,
  }) =>
      SearchProviderRegistry(providers: [
        GoogleNewsRssSearchProvider(policy: policy ?? const UrlSecurityPolicy()),
        BingNewsRssSearchProvider(policy: policy ?? const UrlSecurityPolicy()),
      ]);

  void register(SearchProvider provider, {bool enabled = true}) {
    _providers[provider.providerId] = provider;
    _enabled[provider.providerId] = enabled;
  }

  void setEnabled(String providerId, bool enabled) {
    if (!_providers.containsKey(providerId)) {
      throw StateError('搜索服务未注册：$providerId');
    }
    _enabled[providerId] = enabled;
  }

  SearchProvider? get(String providerId) => _enabled[providerId] == true
      ? _providers[providerId]
      : null;

  List<SearchProvider> get available => [
    for (final entry in _providers.entries)
      if (_enabled[entry.key] == true) entry.value,
  ];

  List<SearchProvider> get all => _providers.values.toList();

  /// 按提供商声明的最小请求间隔遵守速率限制。
  Duration rateLimitFor(String providerId) =>
      providerId.contains('google') || providerId.contains('bing')
          ? const Duration(milliseconds: 300)
          : Duration.zero;

  Future<void> throttle(String providerId) async {
    final gap = rateLimitFor(providerId);
    if (gap <= Duration.zero) return;
    final last = _lastCall[providerId];
    if (last != null) {
      final wait = gap - DateTime.now().toUtc().difference(last);
      if (wait > Duration.zero) await Future<void>.delayed(wait);
    }
    _lastCall[providerId] = DateTime.now().toUtc();
  }
}

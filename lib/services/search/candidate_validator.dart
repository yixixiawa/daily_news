import '../../core/ids.dart';
import '../../models/search/search_candidate.dart';
import '../security/url_security_policy.dart';

/// 候选 URL 验证结果：仅 valid 的候选才能触发正文下载。
class ValidatedCandidate {
  const ValidatedCandidate({
    required this.candidate,
    required this.canonicalUrl,
    required this.uri,
  });

  final SearchCandidate candidate;
  final String canonicalUrl;
  final Uri uri;
}

class CandidateValidationSummary {
  const CandidateValidationSummary({
    required this.valid,
    required this.rejected,
    required this.duplicates,
  });

  final List<ValidatedCandidate> valid;
  final int rejected;
  final int duplicates;
}

/// 搜索候选验证器（§5.5 / §9.3）。
///
/// 不信任 Agent 对「URL 已安全」「正文已核实」「时间准确」的任何声明：
/// 逐一做 URL 规范化、结构校验、实时 DNS/IP 全量公网校验、时间与标题有效性检查，
/// 并按规范化 URL 幂等去重。安全策略异常一律 fail-closed 拒绝。
class CandidateValidator {
  const CandidateValidator({this.policy = const UrlSecurityPolicy()});

  final UrlSecurityPolicy policy;

  static const _trackingParams = {
    'utm_source', 'utm_medium', 'utm_campaign', 'utm_term', 'utm_content',
    'fbclid', 'gclid', 'igshid', 'mc_cid', 'mc_eid', 'spm', 'from',
  };

  /// URL 规范化：小写 host/scheme、去默认端口、去 fragment 与常见追踪参数。
  static String canonicalize(String rawUrl) {
    final uri = Uri.parse(rawUrl.trim());
    if (!uri.hasScheme || uri.host.isEmpty) return '';
    final scheme = uri.scheme.toLowerCase();
    final host = uri.host.toLowerCase();
    final hasDefaultPort = (scheme == 'http' && uri.port == 80) ||
        (scheme == 'https' && uri.port == 443);
    final cleanParams = <String, String>{};
    uri.queryParameters.forEach((k, v) {
      if (!_trackingParams.contains(k.toLowerCase())) cleanParams[k] = v;
    });
    // 稳定参数顺序，避免同一 URL 因顺序差异绕过去重。
    final sortedKeys = cleanParams.keys.toList()..sort();
    final query = sortedKeys
        .map((k) => '${Uri.encodeComponent(k)}=${Uri.encodeComponent(cleanParams[k]!)}')
        .join('&');
    var path = uri.path.replaceAll(RegExp(r'/{2,}'), '/');
    if (path.length > 1 && path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    final port = hasDefaultPort || uri.port == 0 ? '' : ':${uri.port}';
    return '$scheme://$host$port$path${query.isEmpty ? '' : '?$query'}';
  }

  Future<CandidateValidationSummary> validate(
    List<SearchCandidate> candidates, {
    DateTime? now,
    int maxValid = 30,
  }) async {
    final current = now ?? DateTime.now().toUtc();
    final seen = <String>{};
    final valid = <ValidatedCandidate>[];
    var rejected = 0;
    var duplicates = 0;

    for (final candidate in candidates) {
      if (valid.length >= maxValid) break;
      final title = candidate.title.trim();
      if (title.isEmpty || title.length > 300) {
        rejected++;
        continue;
      }
      final canonical = canonicalize(candidate.url);
      if (canonical.isEmpty) {
        rejected++;
        continue;
      }
      // 发布时间只允许过去或轻微时钟偏差，不接受未来伪造时间。
      final published = candidate.publishedAt;
      if (published != null &&
          published.toUtc().isAfter(current.add(const Duration(days: 1)))) {
        rejected++;
        continue;
      }
      if (!seen.add(canonical)) {
        duplicates++;
        continue;
      }
      try {
        final target = await policy.validate(canonical);
        valid.add(
          ValidatedCandidate(
            candidate: candidate.copyWith(title: title),
            canonicalUrl: canonical,
            uri: target.uri,
          ),
        );
      } catch (_) {
        // fail-closed：结构/DNS/IP 任一失败一律拒绝，不放行。
        rejected++;
      }
    }
    return CandidateValidationSummary(
      valid: valid,
      rejected: rejected,
      duplicates: duplicates,
    );
  }
}

/// 为单个已验证候选生成结果 ID；幂等由
/// `(batch_id, provider_id, canonical_url)` 唯一索引保证（§5.7）。
String candidateResultId() => newLocalId('res');

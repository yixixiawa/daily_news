import '../../models/collection_policy.dart';
import '../collectors/collector_interface.dart';
import '../repositories/policy_repository.dart';
import 'content_filter.dart';

class PolicyFilterResult {
  const PolicyFilterResult({
    required this.accepted,
    required this.rejected,
    this.policy,
  });

  final List<CollectedArticle> accepted;
  final List<CollectedArticle> rejected;
  final CollectionPolicy? policy;
}

/// 采集规则引擎：按 specificity（入口级 > 来源级 > 订阅级）与 priority
/// 选择唯一生效规则，并对采集结果执行内容筛选与相关度评分。
class CollectionPolicyEngine {
  CollectionPolicyEngine(this._policies);

  final PolicyRepository _policies;

  Future<CollectionPolicy?> resolve({
    required String subscriptionId,
    String? sourceId,
    String? endpointId,
  }) async {
    final all = await _policies.getAll(subscriptionId: subscriptionId);
    final applicable =
        all.where((p) {
          if (!p.enabled) return false;
          if (p.sourceId != null && p.sourceId != sourceId) return false;
          if (p.endpointId != null && p.endpointId != endpointId) return false;
          return true;
        }).toList()..sort((a, b) {
          final c = b.specificity.compareTo(a.specificity);
          if (c != 0) return c;
          final p = b.priority.compareTo(a.priority);
          if (p != 0) return p;
          return b.updatedAt.compareTo(a.updatedAt);
        });
    return applicable.firstOrNull;
  }

  Future<PolicyFilterResult> filter(
    List<CollectedArticle> articles, {
    required String subscriptionId,
    String? sourceId,
    String? endpointId,
    DateTime? now,
  }) async {
    final policy = await resolve(
      subscriptionId: subscriptionId,
      sourceId: sourceId,
      endpointId: endpointId,
    );
    if (policy == null || articles.isEmpty) {
      return PolicyFilterResult(accepted: articles, rejected: const []);
    }
    final accepted = <CollectedArticle>[];
    final rejected = <CollectedArticle>[];
    for (final article in articles) {
      final decision = ContentFilter.evaluate(
        FilterSubject.fromCollected(article),
        policy,
        now: now,
      );
      if (decision.allowed) {
        // 相关度仅作为本任务内预算截断的优先级依据，不改变文章正文。
        accepted.add(article.copyWith(priority: decision.relevance));
      } else {
        rejected.add(article);
      }
    }
    return PolicyFilterResult(
      accepted: accepted,
      rejected: rejected,
      policy: policy,
    );
  }
}

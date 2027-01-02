import 'package:sqflite/sqflite.dart';

import '../../models/agent/agent_config.dart';
import '../collectors/collector_interface.dart';
import '../policies/budget_reservation_service.dart';
import '../repositories/agent_repository.dart';
import '../search/candidate_validator.dart';
import '../search/search_provider_registry.dart';
import '../security/url_security_policy.dart';
import 'agent_orchestrator.dart';

/// 组装生产/测试可用的 Agent 编排器（默认注册真实搜索供应商，不含 Mock）。
AgentOrchestrator createAgentOrchestrator(
  Database db, {
  SearchProviderRegistry? registry,
  UrlSecurityPolicy? policy,
  ContentFetcher? fetcher,
  DateTime Function()? now,
  AgentConfig? config,
}) {
  final resolvedPolicy = policy ?? const UrlSecurityPolicy();
  final resolvedConfig = (config ?? AgentConfig.defaults).normalize();
  final resolvedRegistry = registry ??
      SearchProviderRegistry.withRealProviders(policy: resolvedPolicy);
  if (resolvedConfig.enabledProviderIds.isNotEmpty) {
    final allowed = resolvedConfig.enabledProviderIds.toSet();
    for (final provider in resolvedRegistry.all) {
      resolvedRegistry.setEnabled(provider.providerId,
          allowed.contains(provider.providerId));
    }
  }
  return AgentOrchestrator(
    db: db,
    repository: AgentRepository(db),
    registry: resolvedRegistry,
    budgetService: BudgetReservationService(db),
    validator: CandidateValidator(policy: resolvedPolicy),
    fetcher: fetcher,
    now: now,
    config: resolvedConfig,
  );
}

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sqflite/sqflite.dart';

import '../../core/log.dart';
import '../../models/collection_policy.dart';
import '../../models/daily_report.dart';
import '../../models/editorial_run.dart';
import '../../models/editorial_template.dart';
import '../../models/raw_article.dart';
import '../../models/resource_budget.dart';
import '../../models/source_registry.dart';
import '../policies/content_filter.dart';
import '../policies/resource_budget_manager.dart';
import '../repositories/article_repository.dart';
import '../repositories/budget_repository.dart';
import '../repositories/editorial_repository.dart';
import '../repositories/policy_repository.dart';
import '../repositories/source_repository.dart';
import '../repositories/subscription_repository.dart';
import 'article_deduplicator.dart';
import 'article_ranker.dart';
import 'editorial_validator.dart';
import 'prompt_builder.dart';

/// 模型调用结果（含服务端返回的 Token 用量；未返回时为 0，由引擎估算）
class EditorialModelResponse {
  const EditorialModelResponse({
    required this.text,
    this.inputTokens = 0,
    this.outputTokens = 0,
  });

  final String text;
  final int inputTokens;
  final int outputTokens;
}

typedef EditorialModelCall = Future<EditorialModelResponse> Function({
  required String systemPrompt,
  required String userPrompt,
  required int maxOutputTokens,
});

/// 编译请求：指定订阅方案/模板/关键词/模型与日期。
class EditorialRequest {
  const EditorialRequest({
    required this.date,
    this.subscriptionId,
    this.taskId,
    this.templateId,
    this.keywords = const [],
    this.feedbackContext = const {},
    this.forceRefresh = false,
    this.model = '',
  });

  /// yyyy-MM-dd
  final String date;
  final String? subscriptionId;
  final String? taskId;
  final String? templateId;
  final List<String> keywords;
  final Map<String, int> feedbackContext;
  final bool forceRefresh;
  final String model;
}

/// 编译结果：日报 + 运行记录 + 实际使用的输入信息。
class EditorialOutcome {
  const EditorialOutcome({
    required this.report,
    required this.run,
    required this.cacheKey,
    required this.articleFingerprint,
    required this.fromCache,
    this.validation,
  });

  final DailyReport report;
  final EditorialRun run;
  final String cacheKey;
  final String articleFingerprint;
  final bool fromCache;
  final EditorialValidationResult? validation;
}

/// 编译失败（携带统一状态，便于写入运行记录与界面提示）。
class EditorialFailure implements Exception {
  EditorialFailure(
    this.message, {
    this.status = EditorialRunStatus.failed,
    this.rejected = const [],
  });

  final String message;
  final EditorialRunStatus status;
  final List<String> rejected;

  @override
  String toString() => message;
}

/// AI Editorial Engine：把「真实采集的原始文章」编译为日报的唯一入口。
///
/// 流程（对应整改方案 P4）：
/// 原始文章 → 规则筛选 → 事件合并 → 排序 → 预算裁剪 → PromptBuilder →
/// 模型 → EditorialValidator → DailyReport + EditorialRun。
///
/// 关键保证：
/// - 没有任何可用原始文章时不调用模型、不生成「实时新闻」；
/// - 模型输出必须逐条通过来源校验，编造的 article_id / URL / 发布时间会被拒绝；
/// - Token 输入/输出上限在提交模型请求前由 ResourceBudgetManager 校验并落库；
/// - 缓存键包含订阅/来源/规则/预算/模板/Prompt/文章集合指纹，任一变化即重新编译。
class EditorialEngine {
  EditorialEngine({
    required Database db,
    EditorialRepository? editorials,
    ArticleRepository? articles,
    SourceRepository? sources,
    SubscriptionRepository? subscriptions,
    PolicyRepository? policies,
    BudgetRepository? budgets,
    this.modelCall,
    DateTime Function()? clock,
  }) : _db = db,
       _editorials = editorials ?? EditorialRepository(db),
       _articles = articles ?? ArticleRepository(db),
       _sources = sources ?? SourceRepository(db),
       _policies = policies ?? PolicyRepository(db),
       _budgets = budgets ?? BudgetRepository(db),
       _clock = clock ?? DateTime.now {
    _subscriptions = subscriptions ?? SubscriptionRepository(db, _sources);
  }

  final Database _db;
  final EditorialRepository _editorials;
  final ArticleRepository _articles;
  final SourceRepository _sources;
  final PolicyRepository _policies;
  final BudgetRepository _budgets;
  late final SubscriptionRepository _subscriptions;
  final EditorialModelCall? modelCall;
  final DateTime Function() _clock;

  static const int _queryLimitPerSource = 200;

  Future<EditorialOutcome> compile(
    EditorialRequest request, {
    void Function(String stage)? onStage,
  }) async {
    AppLog.enter(
      Layers.ai,
      'EditorialEngine.compile',
      'date=${request.date} sub=${request.subscriptionId ?? '-'} '
          'tpl=${request.templateId ?? '-'}',
    );
    final now = _clock().toUtc();

    // 1. 解析订阅方案与模板
    SubscriptionWithSources? subscription;
    if (request.subscriptionId != null &&
        request.subscriptionId!.trim().isNotEmpty) {
      subscription = await _subscriptions.getById(request.subscriptionId!);
      if (subscription == null) {
        throw EditorialFailure('订阅方案不存在或已被删除');
      }
      if (!subscription.profile.enabled) {
        throw EditorialFailure('订阅方案「${subscription.profile.name}」已暂停，请先启用');
      }
    }
    final templateId =
        request.templateId ??
        subscription?.profile.editorialTemplateId ??
        EditorialTemplate.newsBriefTemplateId;
    var template = await _editorials.getTemplate(templateId);
    if (template == null) {
      throw EditorialFailure('编译模板不存在：$templateId');
    }
    if (!template.enabled) {
      throw EditorialFailure('编译模板「${template.name}」已停用，请先启用或更换模板');
    }

    // 2. 预算快照（用户后续修改预算不影响本次编译）
    final budget = subscription == null
        ? null
        : await _budgets.getForSubscription(
                subscription.profile.subscriptionId,
              ) ??
              await _budgets.getOrCreate(subscription.profile.subscriptionId);
    final snapshot =
        budget?.snapshot() ?? ResourceBudget(name: '默认预算').snapshot();
    final manager = budget == null
        ? null
        : ResourceBudgetManager(_budgets, budget, now: now);

    onStage?.call('正在读取原始文章…');

    // 3. 收集启用来源/入口的真实原始文章
    final resolved = await _collectCandidates(subscription);
    final warnings = <String>[...resolved.warnings];
    if (resolved.articles.isEmpty) {
      await _recordStandaloneFailure(
        request: request,
        templateId: template.templateId,
        model: request.model,
        status: EditorialRunStatus.failed,
        error: resolved.emptyReason,
        articleCount: 0,
      );
      throw EditorialFailure(resolved.emptyReason);
    }

    // 4. 采集规则筛选
    onStage?.call('正在筛选与合并重复事件…');
    final policies = subscription == null
        ? const <CollectionPolicy>[]
        : (await _policies.getAll(
            subscriptionId: subscription.profile.subscriptionId,
          )).where((p) => p.enabled).toList();
    final filteredResult = _applyPolicies(
      resolved.articles,
      policies: policies,
      now: now,
      minRelevance: snapshot.minRelevance,
    );
    if (filteredResult.rejected.isNotEmpty) {
      warnings.add('被采集规则筛除 ${filteredResult.rejected.length} 篇文章');
    }
    if (filteredResult.articles.isEmpty) {
      final reason = '原始文章均被采集规则筛除，没有可用于编译的内容';
      await _recordStandaloneFailure(
        request: request,
        templateId: template.templateId,
        model: request.model,
        status: EditorialRunStatus.failed,
        error: reason,
        articleCount: resolved.articles.length,
      );
      throw EditorialFailure(reason);
    }

    // 5. 事件去重（保留全部来源）与排序
    final dedupe = ArticleDeduplicator.dedupe(filteredResult.articles);
    final ranked = ArticleRanker.rankClusters(
      dedupe.clusters,
      keywords: request.keywords,
      feedbackContext: request.feedbackContext,
      now: now,
    );
    final articleCount = dedupe.clusters.fold<int>(
      0,
      (sum, c) => sum + c.articles.length,
    );
    if (dedupe.duplicateCount > 0) {
      warnings.add('合并重复报道 ${dedupe.duplicateCount} 篇（来源全部保留）');
    }

    // 6. 指纹与缓存键
    final articleFingerprint = md5
        .convert(
          utf8.encode(ArticleRanker.fingerprintClusters(dedupe.clusters)),
        )
        .toString();
    final cacheKey = _cacheKey(
      request: request,
      subscription: subscription,
      template: template,
      articleFingerprint: articleFingerprint,
      policies: policies,
      snapshot: snapshot,
      resolved: resolved,
    );

    if (!request.forceRefresh) {
      final cached = await _readCache(cacheKey);
      if (cached != null) {
        AppLog.info(Layers.ai, 'EditorialEngine 命中编译缓存');
        final run = EditorialRun(
          subscriptionId: request.subscriptionId,
          templateId: template.templateId,
          model: request.model,
          cacheKey: cacheKey,
          status: EditorialRunStatus.completed,
          articleFingerprint: articleFingerprint,
          promptVersion: PromptBuilder.promptVersion,
          articleCount: articleCount,
          outputCount: 0,
          warnings: const ['命中本地编译缓存，未调用模型'],
          reportDate: request.date,
          finishedAt: now,
        );
        final report = cached.copyWith(
          subscriptionId: request.subscriptionId,
          templateId: template.templateId,
        );
        return EditorialOutcome(
          report: report,
          run: run,
          cacheKey: cacheKey,
          articleFingerprint: articleFingerprint,
          fromCache: true,
        );
      }
    }

    // 7. 建立运行记录
    var run = EditorialRun(
      subscriptionId: request.subscriptionId,
      taskId: request.taskId,
      inputArticleIds: [
        for (final rankedCluster in ranked)
          for (final item in rankedCluster.cluster.articles) item.articleId,
      ],
      templateId: template.templateId,
      model: request.model,
      cacheKey: cacheKey,
      status: EditorialRunStatus.running,
      articleFingerprint: articleFingerprint,
      promptVersion: PromptBuilder.promptVersion,
      articleCount: articleCount,
      warnings: warnings,
      reportDate: request.date,
      createdAt: now,
    );
    await _editorials.insertRun(run);

    Future<Never> fail(
      EditorialFailure failure, {
      int rejectedCount = 0,
      List<String>? extraWarnings,
      EditorialValidationResult? validation,
    }) async {
      await _editorials.updateRun(
        run.copyWith(
          status: failure.status,
          error: failure.message,
          errorCode: failure.status.value,
          rejectedCount: rejectedCount,
          warnings: [...warnings, ...?extraWarnings],
          itemTrace: validation?.items.map((e) => e.toTraceMap()).toList(),
          finishedAt: _clock().toUtc(),
        ),
      );
      throw failure;
    }

    // 8. 按 Token 预算组装提示词
    onStage?.call('正在按预算整理输入…');
    final prompt = PromptBuilder.build(
      template: template,
      ranked: ranked,
      date: request.date,
      maxInputTokens: snapshot.maxInputTokens,
      keywords: request.keywords,
      feedbackContext: request.feedbackContext,
      subscriptionName: subscription?.profile.name,
    );
    if (prompt.truncated) {
      warnings.add(
        '按输入 Token 预算裁剪：纳入 ${prompt.included.length}/${ranked.length} 个事件',
      );
      run = run.copyWith(warnings: warnings);
    }
    if (prompt.included.isEmpty) {
      await fail(
        EditorialFailure(
          '输入 Token 预算不足（上限 ${snapshot.maxInputTokens}），无法容纳任何原始文章',
          status: EditorialRunStatus.budgetExceeded,
        ),
      );
    }
    final maxOutputTokens = template.maxOutputTokens < snapshot.maxOutputTokens
        ? template.maxOutputTokens
        : snapshot.maxOutputTokens;
    if (maxOutputTokens <= 0) {
      await fail(
        EditorialFailure(
          '输出 Token 预算为 $maxOutputTokens，无法调用模型',
          status: EditorialRunStatus.budgetExceeded,
        ),
      );
    }

    // 9. 提交模型前校验并记录 Token 预算
    if (manager != null) {
      final check = await manager.reserveAi(
        inputTokens: prompt.estimatedInputTokens,
        outputTokens: maxOutputTokens,
      );
      if (!check.allowed) {
        if (check.warning != null) {
          warnings.add(check.warning!);
        }
        await fail(
          EditorialFailure(
            check.stopReason ?? 'AI 编译预算不足',
            status: EditorialRunStatus.budgetExceeded,
          ),
        );
      }
      if (check.warning != null) {
        warnings.add(check.warning!);
      }
    }

    if (modelCall == null) {
      await fail(EditorialFailure('未配置模型调用器'));
    }

    // 10. 调用模型
    onStage?.call('正在调用模型编译日报…');
    EditorialModelResponse response;
    try {
      response = await modelCall!(
        systemPrompt: prompt.systemPrompt,
        userPrompt: prompt.userPrompt,
        maxOutputTokens: maxOutputTokens,
      );
    } catch (e, st) {
      AppLog.fail(Layers.ai, 'EditorialEngine.modelCall', e, st);
      return fail(EditorialFailure('AI 服务调用失败：$e'));
    }
    final inputTokens = response.inputTokens > 0
        ? response.inputTokens
        : prompt.estimatedInputTokens;
    final outputTokens = response.outputTokens > 0
        ? response.outputTokens
        : PromptBuilder.estimateTokens(response.text);
    run = run.copyWith(
      inputTokens: inputTokens,
      outputTokens: outputTokens,
      estimatedCost: manager?.usage().cost ?? 0,
    );

    // 11. 校验输出（来源追溯 / 上限 / 合并）
    onStage?.call('正在校验来源与输出…');
    EditorialValidationResult validation;
    try {
      validation = EditorialValidator.validate(
        rawOutput: response.text,
        template: template,
        ctx: ValidationContext(
          clusters: [for (final r in prompt.included) r.cluster],
          maxOutputItems: snapshot.maxOutputItems,
          maxItemsPerCategory: snapshot.maxItemsPerCategory,
          maxItemsPerSource: snapshot.maxItemsPerSource,
          mergeDuplicateEvents: snapshot.mergeDuplicateEvents,
          fallbackKeywords: request.keywords,
        ),
        fallbackTitle: '${request.date} ${template.name}',
      );
    } on EditorialValidationException catch (e) {
      AppLog.warn(Layers.ai, 'EditorialEngine 输出被拒绝：$e');
      return fail(
        EditorialFailure(
          '模型输出被拒绝：$e',
          status: EditorialRunStatus.rejected,
          rejected: e.rejected,
        ),
        rejectedCount: e.rejected.length,
        extraWarnings: [for (final r in e.rejected) '拒绝：$r'],
      );
    }

    final content = validation.renderContent();
    if (content.trim().isEmpty) {
      await fail(
        EditorialFailure('校验后的日报内容为空', status: EditorialRunStatus.rejected),
        rejectedCount: validation.rejected.length,
      );
    }

    // 12. 生成日报、写入缓存与运行记录
    final allWarnings = <String>[
      ...warnings,
      ...validation.warnings,
      for (final r in validation.rejected) '拒绝：$r',
      if (validation.mergedCount > 0) '合并重复事件 ${validation.mergedCount} 条',
    ];
    final urls = <String>[];
    final urlSeen = <String>{};
    for (final item in validation.items) {
      for (final u in item.sourceUrls) {
        if (urlSeen.add(u)) urls.add(u);
      }
    }
    final report = DailyReport(
      reportDate: request.date,
      title: validation.title,
      content: content,
      summary: validation.summary,
      sources: urls,
      keywords: validation.keywords,
      editorialRunId: run.runId,
      subscriptionId: request.subscriptionId,
      templateId: template.templateId,
    );
    await _writeCache(cacheKey, report, request.model);
    await _editorials.updateRun(
      run.copyWith(
        status: EditorialRunStatus.completed,
        inputTokens: inputTokens,
        outputTokens: outputTokens,
        outputCount: validation.items.length,
        rejectedCount: validation.rejected.length,
        warnings: allWarnings,
        itemTrace: validation.items.map((e) => e.toTraceMap()).toList(),
        finishedAt: _clock().toUtc(),
        clearError: true,
      ),
    );
    AppLog.exit(
      Layers.ai,
      'EditorialEngine.compile',
      '完成：输出 ${validation.items.length} 条 · 拒绝 ${validation.rejected.length} 条',
    );
    return EditorialOutcome(
      report: report,
      run: run.copyWith(
        status: EditorialRunStatus.completed,
        inputTokens: inputTokens,
        outputTokens: outputTokens,
        outputCount: validation.items.length,
        rejectedCount: validation.rejected.length,
        warnings: allWarnings,
        itemTrace: validation.items.map((e) => e.toTraceMap()).toList(),
        finishedAt: _clock().toUtc(),
      ),
      cacheKey: cacheKey,
      articleFingerprint: articleFingerprint,
      fromCache: false,
      validation: validation,
    );
  }

  // ---------------- 候选文章收集 ----------------

  Future<_CandidateResult> _collectCandidates(
    SubscriptionWithSources? subscription,
  ) async {
    final allowedSources = <String, SourceWithEndpoints>{};
    if (subscription != null) {
      for (final s in subscription.sources) {
        if (s.source.enabled) {
          allowedSources[s.source.sourceId] = s;
        }
      }
    } else {
      for (final s in await _sources.getAll()) {
        if (s.source.enabled) allowedSources[s.source.sourceId] = s;
      }
    }
    final allowedEndpoints = <String>{};
    for (final s in allowedSources.values) {
      for (final ep in s.endpoints) {
        if (ep.enabled) {
          allowedEndpoints.add(_linkKey(ep.sourceId, ep.endpointId));
        }
      }
    }
    final allowedSourceList = allowedSources.values.toList();
    if (allowedSources.isEmpty || allowedEndpoints.isEmpty) {
      final scope = subscription == null ? '全部信息源' : '当前订阅';
      return _CandidateResult(
        articles: const [],
        allowedSources: allowedSourceList,
        emptyReason:
            '$scope没有启用的信息源入口，无法生成日报。'
            '请先在「信息源管理」添加并启用入口，并采集到原始文章。',
      );
    }

    final merged = <String, RawArticleWithSources>{};
    for (final sourceId in allowedSources.keys) {
      final rows = await _articles.query(
        sourceId: sourceId,
        limit: _queryLimitPerSource,
      );
      for (final row in rows) {
        final links = row.sources
            .where(
              (s) =>
                  allowedSources.containsKey(s.sourceId) &&
                  allowedEndpoints.contains(_linkKey(s.sourceId, s.endpointId)),
            )
            .toList();
        if (links.isEmpty) continue;
        // 同一文章可能被多个来源查询返回，保留更完整的来源关联列表
        final existing = merged[row.article.articleId];
        if (existing == null) {
          merged[row.article.articleId] = RawArticleWithSources(
            row.article,
            links,
          );
        } else {
          final keys = {
            for (final s in existing.sources)
              '${s.articleId}|${s.sourceId}|${s.endpointId}',
          };
          final extra = links
              .where(
                (s) => keys.add('${s.articleId}|${s.sourceId}|${s.endpointId}'),
              )
              .toList();
          if (extra.isNotEmpty) {
            merged[row.article.articleId] = RawArticleWithSources(
              existing.article,
              [...existing.sources, ...extra],
            );
          }
        }
      }
    }

    final usable = <RawArticleWithSources>[];
    var unusable = 0;
    for (final row in merged.values) {
      final a = row.article;
      if (a.extractionStatus == ExtractionStatus.failed ||
          a.content.trim().isEmpty && a.summary.trim().isEmpty) {
        unusable++;
        continue;
      }
      usable.add(row);
    }
    final warnings = <String>[if (unusable > 0) '已忽略 $unusable 篇未成功提取正文的原始文章'];
    return _CandidateResult(
      articles: usable,
      allowedSources: allowedSourceList,
      emptyReason:
          '暂无采集到的可用原始文章，无法生成实时日报。'
          '请先在「信息源管理」对启用的入口执行采集。',
      warnings: warnings,
    );
  }

  _PolicyFilterResult _applyPolicies(
    List<RawArticleWithSources> input, {
    required List<CollectionPolicy> policies,
    required DateTime now,
    required double minRelevance,
  }) {
    final accepted = <RawArticleWithSources>[];
    final rejected = <String>[];
    for (final row in input) {
      final sourceIds = {for (final s in row.sources) s.sourceId};
      final endpointIds = {for (final s in row.sources) s.endpointId};
      final applicable = policies.where((p) {
        if (!p.enabled) return false;
        if (p.sourceId != null && !sourceIds.contains(p.sourceId)) return false;
        if (p.endpointId != null && !endpointIds.contains(p.endpointId)) {
          return false;
        }
        return true;
      }).toList();
      if (applicable.isEmpty) {
        accepted.add(row);
        continue;
      }
      var allowed = true;
      var maxRelevance = 0.0;
      String? reason;
      for (final policy in applicable) {
        final decision = ContentFilter.evaluate(
          FilterSubject.fromRaw(row.article),
          policy,
          now: now,
        );
        if (!decision.allowed) {
          allowed = false;
          reason = decision.reason;
          break;
        }
        if (decision.relevance > maxRelevance) {
          maxRelevance = decision.relevance;
        }
      }
      if (!allowed) {
        rejected.add('${row.article.title}：${reason ?? '被采集规则筛除'}');
        continue;
      }
      if (minRelevance > 0 && maxRelevance < minRelevance) {
        rejected.add(
          '${row.article.title}：相关度 ${maxRelevance.toStringAsFixed(2)} 低于最低相关度 $minRelevance',
        );
        continue;
      }
      accepted.add(row);
    }
    return _PolicyFilterResult(articles: accepted, rejected: rejected);
  }

  // ---------------- 缓存 ----------------

  String _cacheKey({
    required EditorialRequest request,
    required SubscriptionWithSources? subscription,
    required EditorialTemplate template,
    required String articleFingerprint,
    required List<CollectionPolicy> policies,
    required BudgetSnapshot snapshot,
    required _CandidateResult resolved,
  }) {
    String hash(String value) => md5.convert(utf8.encode(value)).toString();

    final sourceParts = <String>[];
    for (final s in resolved.allowedSources) {
      sourceParts.add(
        '${s.source.sourceId}:${s.source.updatedAt.toIso8601String()}:'
        '${s.source.enabled ? 1 : 0}',
      );
      for (final ep in s.endpoints) {
        sourceParts.add(
          '${ep.endpointId}:${ep.endpointUrl}:${ep.endpointType}:'
          '${ep.enabled ? 1 : 0}',
        );
      }
    }
    sourceParts.sort();

    final policyParts = [
      for (final p in policies)
        '${p.policyId}:${p.updatedAt.toIso8601String()}:${p.enabled ? 1 : 0}',
    ]..sort();

    final budgetConfig = [
      snapshot.maxInputTokens,
      snapshot.maxOutputTokens,
      snapshot.maxOutputItems,
      snapshot.maxItemsPerCategory,
      snapshot.maxItemsPerSource,
      snapshot.minRelevance.toStringAsFixed(3),
      snapshot.mergeDuplicateEvents ? 1 : 0,
    ].join(',');

    final keywordKey =
        (request.keywords.map((e) => e.trim().toLowerCase()).toSet().toList()
              ..sort())
            .join(',');
    final base = [
      subscription?.profile.subscriptionId ?? '',
      subscription?.profile.configVersion ?? 0,
      hash(sourceParts.join('|')),
      articleFingerprint,
      hash(policyParts.join('|')),
      budgetConfig,
      PromptBuilder.promptVersion,
      template.templateId,
      template.version,
      request.model,
      request.date,
      keywordKey,
    ].join('|');
    return hash(base);
  }

  Future<DailyReport?> _readCache(String key) async {
    final rows = await _db.query(
      'report_response_cache',
      where: 'cache_key = ?',
      whereArgs: [key],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return DailyReport.fromMap(rows.first);
  }

  Future<void> _writeCache(String key, DailyReport report, String model) async {
    await _db.insert('report_response_cache', {
      'cache_key': key,
      'report_date': report.reportDate,
      'title': report.title,
      'content': report.content,
      'summary': report.summary,
      'sources': jsonEncode(report.sources),
      'keywords': jsonEncode(report.keywords),
      'model': model,
      'created_at': DateTime.now().toUtc().toIso8601String(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    final count =
        Sqflite.firstIntValue(
          await _db.rawQuery('SELECT COUNT(*) AS c FROM report_response_cache'),
        ) ??
        0;
    if (count > 60) {
      await _db.execute(
        'DELETE FROM report_response_cache WHERE cache_key IN ('
        'SELECT cache_key FROM report_response_cache '
        'ORDER BY created_at ASC LIMIT ?)',
        [count - 60],
      );
    }
  }

  /// 在不调用模型的情况下记录失败运行（例如无可用原始文章）
  Future<void> _recordStandaloneFailure({
    required EditorialRequest request,
    required String templateId,
    required String model,
    required EditorialRunStatus status,
    required String error,
    required int articleCount,
  }) async {
    final run = EditorialRun(
      subscriptionId: request.subscriptionId,
      templateId: templateId,
      model: model,
      status: status,
      promptVersion: PromptBuilder.promptVersion,
      articleCount: articleCount,
      error: error,
      reportDate: request.date,
      finishedAt: _clock().toUtc(),
    );
    try {
      await _editorials.insertRun(run);
    } catch (e, st) {
      AppLog.fail(Layers.db, 'EditorialEngine._recordStandaloneFailure', e, st);
    }
  }

  static String _linkKey(String sourceId, String endpointId) =>
      '$sourceId|$endpointId';
}

class _CandidateResult {
  const _CandidateResult({
    required this.articles,
    required this.allowedSources,
    required this.emptyReason,
    this.warnings = const [],
  });

  final List<RawArticleWithSources> articles;

  /// 本次启用的来源配置（用于缓存键，配置变化会使旧缓存失效）
  final List<SourceWithEndpoints> allowedSources;
  final String emptyReason;
  final List<String> warnings;
}

class _PolicyFilterResult {
  const _PolicyFilterResult({required this.articles, required this.rejected});

  final List<RawArticleWithSources> articles;
  final List<String> rejected;
}

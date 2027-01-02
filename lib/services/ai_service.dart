import 'dart:async';
import 'dart:math';

import 'package:dio/dio.dart';

import '../core/log.dart';
import '../models/daily_report.dart';
import '../models/editorial_run.dart';
import '../models/keyword_suggestion.dart';
import '../models/llm_provider.dart';
import 'api_key_service.dart';
import 'database_service.dart';
import 'domain_security_service.dart';
import 'editorial/editorial_engine.dart';
import 'llm_client.dart';

/// 日报生成进度步骤
///
/// [stage] 当前阶段描述；[current]/[total] 用于进度条（如 2/5）；
/// 完成时 [report] 非空；出错时 [isError]=true 且 [errorMessage] 有值。
class ReportGenerationStep {
  const ReportGenerationStep({
    required this.stage,
    required this.current,
    required this.total,
    this.report,
    this.isError = false,
    this.errorMessage,
    this.fromCache = false,
  });

  final String stage;
  final int current;
  final int total;
  final DailyReport? report;
  final bool isError;
  final String? errorMessage;

  /// 是否来自本地缓存（命中智能缓存秒出，未实际调用 LLM）
  final bool fromCache;

  bool get done => report != null;
}

/// AI 日报生成服务（P4 起为 EditorialEngine 的流式门面）
///
/// 不再根据关键词让模型凭空生成新闻：必须先通过信息源真实采集原始文章，
/// 再由 [EditorialEngine] 按「筛选 → 事件合并 → 排序 → 预算 → 提示词 →
/// 模型 → 校验 → 日报」的流程编译。没有原始文章时直接返回明确错误。
///
/// 保留：LLM 调用、重试机制、离线兜底、进度、缓存（缓存已移入引擎）。
/// 安全：API Key 不在此处落地，仅在使用时从 [ApiKeyService] 内存读取。
class AiService {
  AiService._();
  static final AiService instance = AiService._();

  static const int maxRetries = 3;

  /// 生成当日个性化日报（流式进度）
  ///
  /// [subscriptionId] 指定订阅方案（不传则使用全部启用的信息源/入口）；
  /// [templateId] 指定编译模板（不传则用订阅绑定的模板或默认「新闻简报」）。
  /// [forceRefresh] 为 true 时跳过缓存，强制重新调用 LLM 编译。
  Stream<ReportGenerationStep> generateDailyReportStream({
    required List<String> keywords,
    Map<String, int> feedbackContext = const {},
    bool forceRefresh = false,
    String? subscriptionId,
    String? templateId,
  }) {
    AppLog.enter(
      Layers.ai,
      'generateDailyReportStream',
      '关键词 ${keywords.length} · forceRefresh=$forceRefresh '
          '· sub=${subscriptionId ?? '-'} · tpl=${templateId ?? '-'}',
    );
    final controller = StreamController<ReportGenerationStep>();
    const total = 6;
    var current = 0;

    void emit(String stage, {DailyReport? report, bool fromCache = false}) {
      current = min(current + 1, total);
      if (!controller.isClosed) {
        controller.add(
          ReportGenerationStep(
            stage: stage,
            current: current,
            total: total,
            report: report,
            fromCache: fromCache,
          ),
        );
      }
    }

    void emitError(String stage, String message) {
      if (!controller.isClosed) {
        controller.add(
          ReportGenerationStep(
            stage: stage,
            current: current,
            total: total,
            isError: true,
            errorMessage: message,
          ),
        );
      }
    }

    Future<void> run() async {
      try {
        // 1. 未配置服务时立即给出明确错误（不访问网络、不读取文章）
        final config = await ApiKeyService.instance.load();
        if (config == null || !config.hasKey) {
          AppLog.warn(Layers.ai, 'generateDailyReportStream 未配置 API Key');
          emitError('尚未配置 AI 服务', '请前往「设置 → 第三方 API Key」填写服务商与密钥');
          return;
        }
        AppLog.info(
          Layers.ai,
          '已加载配置：${config.provider.name} / ${config.model}',
        );
        emit('正在准备编译环境…');

        // 确保服务商域名已登记白名单，避免请求被安全策略拦截
        final host = LlmProvider.hostOf(config.baseUrl);
        if (host.isNotEmpty) {
          await DatabaseService.instance.addWhitelistEntry(host);
          await DomainSecurityService.instance.refreshCache();
        }

        final db = await DatabaseService.instance.database;
        final engine = EditorialEngine(
          db: db,
          modelCall:
              ({
                required String systemPrompt,
                required String userPrompt,
                required int maxOutputTokens,
              }) async {
                final completion = await _callWithRetry(
                  () => LlmClient.instance.completeDetailed(
                    baseUrl: config.baseUrl,
                    apiKey: config.apiKey,
                    model: config.model,
                    prompt: userPrompt,
                    systemPrompt: systemPrompt,
                    maxTokens: maxOutputTokens,
                    temperature: 0.4,
                  ),
                );
                return EditorialModelResponse(
                  text: completion.text,
                  inputTokens: completion.inputTokens,
                  outputTokens: completion.outputTokens,
                );
              },
        );

        final outcome = await engine.compile(
          EditorialRequest(
            date: _today(),
            subscriptionId: subscriptionId,
            templateId: templateId,
            keywords: keywords,
            feedbackContext: feedbackContext,
            forceRefresh: forceRefresh,
            model: config.model,
          ),
          onStage: (stage) => emit(stage),
        );

        if (outcome.fromCache) {
          AppLog.info(Layers.ai, '命中本地编译缓存，秒出（未调用 LLM）');
          emit('已读取本地缓存 ⚡', report: outcome.report, fromCache: true);
        } else {
          AppLog.exit(
            Layers.ai,
            'generateDailyReportStream',
            '生成完成：输出 ${outcome.validation?.items.length ?? 0} 条',
          );
          emit('生成完成 ☀️', report: outcome.report);
        }
      } on EditorialFailure catch (e) {
        AppLog.warn(Layers.ai, 'generateDailyReportStream 失败：${e.message}');
        emitError(switch (e.status) {
          EditorialRunStatus.budgetExceeded => '预算超限',
          EditorialRunStatus.rejected => '输出被拒绝',
          _ => '生成失败',
        }, e.message);
      } catch (e, st) {
        AppLog.fail(Layers.ai, 'generateDailyReportStream', e, st);
        emitError('生成失败', 'AI 服务调用失败：$e');
      } finally {
        await controller.close();
      }
    }

    unawaited(run());
    return controller.stream;
  }

  /// 带指数退避的重试包装
  Future<T> _callWithRetry<T>(Future<T> Function() fn) async {
    Object? lastErr;
    for (var i = 0; i < maxRetries; i++) {
      try {
        return await fn();
      } catch (e) {
        lastErr = e;
        AppLog.warn(Layers.ai, 'LLM 调用第 ${i + 1}/$maxRetries 次失败：$e');
        if (e is DioException) {
          final status = e.response?.statusCode;
          // 4xx（429 除外）不重试
          if (status != null &&
              status >= 400 &&
              status < 500 &&
              status != 429) {
            rethrow;
          }
        }
        if (i < maxRetries - 1) {
          await Future<void>.delayed(
            Duration(milliseconds: 500 * pow(2, i).toInt()),
          );
        }
      }
    }
    throw lastErr ?? StateError('unknown error');
  }

  /// 离线兜底：基于本地历史日报生成"历史回顾"。
  ///
  /// 明确标记为历史回顾，不使用 AI 编造实时新闻，也不冒充本次实时采集结果。
  Future<DailyReport> generateOfflineReport() async {
    final db = DatabaseService.instance;
    final today = _today();
    AppLog.enter(Layers.ai, 'generateOfflineReport');
    final recent = await AppLog.trace(
      Layers.db,
      'getReportHistory',
      () => db.getReportHistory(limit: 3),
      detail: 'limit=3',
    );
    if (recent.isEmpty) {
      AppLog.exit(Layers.ai, 'generateOfflineReport', '无历史缓存');
    } else {
      AppLog.exit(
        Layers.ai,
        'generateOfflineReport',
        '已聚合 ${recent.length} 天历史',
      );
    }
    return buildOfflineReview(today: today, recent: recent);
  }

  /// 离线回顾日报的纯函数构建（不访问数据库/网络，便于测试）。
  ///
  /// 无论有无历史，标题、摘要与正文都明确标记「历史回顾 / 非实时」，
  /// 不会用模型编造当日新闻。
  static DailyReport buildOfflineReview({
    required String today,
    required List<DailyReport> recent,
  }) {
    if (recent.isEmpty) {
      return DailyReport(
        reportDate: today,
        title: '$today 历史回顾（离线）',
        summary: '当前离线，且本地没有可回顾的历史日报。这不是实时新闻。',
        content:
            '## 历史回顾（非实时）\n\n当前离线，且本地没有历史日报缓存，无法提供历史回顾。\n\n'
            '> 本内容为离线提示，不包含任何实时采集的新闻。联网并采集原始文章后可生成实时日报。',
      );
    }

    final last = recent.first;
    final hotKeywords = <String>{
      ...last.keywords,
      ...recent.expand((r) => r.keywords),
    };
    final hotBullets = hotKeywords.isEmpty
        ? '- 暂无关注关键词记录'
        : hotKeywords.map((k) => '- $k').join('\n');

    final yesterdayDigest = recent
        .map((r) => '### ${r.reportDate}\n${r.summary}')
        .join('\n\n');

    return DailyReport(
      reportDate: today,
      title: '$today 历史回顾（离线）',
      summary: '离线模式：以下为本地历史日报回顾，不是本次实时采集结果。',
      content:
          '## 历史回顾（非实时日报）\n\n$yesterdayDigest\n\n'
          '## 往期关注关键词\n\n$hotBullets\n\n'
          '---\n\n> 以上为本地历史日报回顾，非实时采集结果，不代表今日新闻。'
          '联网并完成原始文章采集后将生成实时日报。',
      sources: last.sources,
      keywords: hotKeywords.toList(),
    );
  }

  /// 基于阅读历史的关键词自动发现（共现分析）
  Future<List<KeywordSuggestion>> suggestKeywords() async {
    final db = DatabaseService.instance;
    AppLog.enter(Layers.ai, 'suggestKeywords');
    final existing = (await AppLog.trace(
      Layers.db,
      'getAllKeywords',
      () => db.getAllKeywords(),
    )).map((k) => k.keyword).toSet();
    final history = await AppLog.trace(
      Layers.db,
      'getReportHistory',
      () => db.getReportHistory(limit: 20),
      detail: 'limit=20',
    );
    if (history.isEmpty) {
      AppLog.exit(Layers.ai, 'suggestKeywords', '历史为空');
      return const [];
    }

    // 统计与用户关键词共现的"候选关键词"，按共现频次打分
    final cooccur = <String, int>{};
    for (final r in history) {
      for (final a in r.keywords) {
        for (final b in r.keywords) {
          if (a == b) continue;
          // a 已在用户列表，则 b 为候选；反之亦然
          if (existing.contains(a) && !existing.contains(b)) {
            cooccur[b] = (cooccur[b] ?? 0) + 1;
          } else if (existing.contains(b) && !existing.contains(a)) {
            cooccur[a] = (cooccur[a] ?? 0) + 1;
          }
        }
      }
    }
    final maxCo = cooccur.values.isEmpty ? 1 : cooccur.values.reduce(max);
    final suggestions =
        cooccur.entries
            .where((e) => e.value >= 2) // 至少共现 2 次才推荐
            .map(
              (e) => KeywordSuggestion(
                keyword: e.key,
                reason: '近期与你的关注常一起出现（共现 ${e.value} 次）',
                score: (e.value / maxCo).clamp(0.0, 1.0),
              ),
            )
            .toList()
          ..sort((a, b) => b.score.compareTo(a.score));
    final result = suggestions.take(8).toList();
    AppLog.exit(Layers.ai, 'suggestKeywords', '推荐 ${result.length} 个');
    return result;
  }

  /// 关键词自动发现（供调用方无 Key 时返回空，不阻塞）
  Future<List<String>> suggestNewKeywords() async {
    try {
      return (await suggestKeywords()).map((s) => s.keyword).toList();
    } catch (_) {
      return const [];
    }
  }

  /// 本地情绪分析（轻量词典法）：返回 正面 / 中性 / 负面 与得分（-1~1）
  SentimentResult analyzeSentiment(String text) {
    const positive = [
      '增长',
      '上涨',
      '突破',
      '利好',
      '成功',
      '达成',
      '创新高',
      '复苏',
      '繁荣',
      '合作',
      '共赢',
      '盈利',
      '改善',
      '胜利',
      '首发',
      '领先',
      '优秀',
    ];
    const negative = [
      '下跌',
      '暴跌',
      '下滑',
      '危机',
      '风险',
      '失败',
      '亏损',
      '冲突',
      '制裁',
      '裁员',
      '衰退',
      '质疑',
      '下调',
      '推迟',
      '暂停',
      '事故',
      '死亡',
    ];
    var score = 0;
    for (final w in positive) {
      if (text.contains(w)) score++;
    }
    for (final w in negative) {
      if (text.contains(w)) score--;
    }
    final norm = score > 0
        ? 1.0
        : score < 0
        ? -1.0
        : 0.0;
    final label = score > 0
        ? '正面'
        : score < 0
        ? '负面'
        : '中性';
    return SentimentResult(label: label, score: norm, hits: score.abs());
  }

  String _today() {
    final now = DateTime.now();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }
}

/// 情绪分析结果
class SentimentResult {
  const SentimentResult({
    required this.label,
    required this.score,
    required this.hits,
  });

  final String label;
  final double score;
  final int hits;

  bool get isPositive => label == '正面';
  bool get isNegative => label == '负面';
}

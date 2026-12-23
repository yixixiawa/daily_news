import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../core/log.dart';
import '../models/daily_report.dart';
import '../models/keyword_suggestion.dart';
import '../models/llm_provider.dart';
import 'api_key_service.dart';
import 'database_service.dart';
import 'domain_security_service.dart';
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

/// AI 日报生成服务
///
/// 通过用户在「设置 → 第三方 API Key」中配置的服务商（DeepSeek / Kimi / 智谱 等
/// OpenAI 兼容接口）生成个性化日报。所有请求经 [LlmClient] 统一走域名白名单校验。
///
/// 安全：API Key 不在此处落地，仅在使用时从 [ApiKeyService] 内存读取，注入请求头后
/// 随请求释放，不进日志。
class AiService {
  AiService._();
  static final AiService instance = AiService._();

  static const int maxRetries = 3;

  /// 生成当日个性化日报（流式进度）
  ///
  /// 顺序：准备 →（智能缓存命中则直接秒出）→ 生成 → 解析去重 → 完成。
  /// [forceRefresh] 为 true 时跳过缓存，强制重新调用 LLM 生成（"重新生成"用）。
  /// 命中白名单的已配服务商域名才允许访问。
  ///
  /// 已移除原先按关键词逐个等待 280ms 的模拟检索进度。当前关键词仍作为
  /// 传统 Prompt 输入；P4 将把 AiService 重构为基于真实采集原始文章编译。
  Stream<ReportGenerationStep> generateDailyReportStream({
    required List<String> keywords,
    Map<String, int> feedbackContext = const {},
    bool forceRefresh = false,
  }) async* {
    AppLog.enter(
      Layers.ai,
      'generateDailyReportStream',
      '关键词 ${keywords.length} · forceRefresh=$forceRefresh',
    );
    if (keywords.isEmpty) {
      AppLog.warn(Layers.ai, 'generateDailyReportStream 关键词为空');
      yield const ReportGenerationStep(
        stage: '请先添加至少一个关注关键词',
        current: 0,
        total: 1,
        isError: true,
        errorMessage: '关键词为空，无法生成日报',
      );
      return;
    }

    final total = 3; // 准备 + 生成 + 解析去重（无模拟检索步骤）
    var cur = 0;
    yield ReportGenerationStep(
      stage: '正在准备生成环境…',
      current: ++cur,
      total: total,
    );

    final config = await ApiKeyService.instance.load();
    if (config == null || !config.hasKey) {
      AppLog.warn(Layers.ai, 'generateDailyReportStream 未配置 API Key');
      yield ReportGenerationStep(
        stage: '尚未配置 AI 服务',
        current: cur,
        total: total,
        isError: true,
        errorMessage: '请前往「设置 → 第三方 API Key」填写服务商与密钥',
      );
      return;
    }
    AppLog.info(Layers.ai, '已加载配置：${config.provider.name} / ${config.model}');

    final today = _today();
    final cacheKey = _cacheKey(today, keywords, config.model);

    // 智能缓存：相同输入（日期+关键词+模型）直接命中本地缓存，秒出且省 Token
    if (!forceRefresh) {
      final cached = await AppLog.trace(Layers.db, 'getCachedReport', () async {
        return DatabaseService.instance.getCachedReport(cacheKey);
      }, detail: cacheKey.substring(0, 8));
      if (cached != null) {
        AppLog.info(Layers.ai, '命中本地缓存，秒出（未调用 LLM）');
        yield ReportGenerationStep(
          stage: '已读取本地缓存 ⚡',
          current: total,
          total: total,
          report: cached,
          fromCache: true,
        );
        return;
      }
    }

    // 生成阶段（不伪造检索进度，也不在失败时编造新闻）
    yield ReportGenerationStep(
      stage: '正在生成今日日报…',
      current: ++cur,
      total: total,
    );
    final prompt = _buildPrompt(today, keywords, feedbackContext);

    // 健壮性修复：LlmClient.complete 本身不会登记域名白名单，
    // 若用户未点过"测试连接"，请求可能被域名安全策略拦截。
    // 这里在正式调用前确保服务商域名已在白名单内。
    final host = LlmProvider.hostOf(config.baseUrl);
    if (host.isNotEmpty) {
      await DatabaseService.instance.addWhitelistEntry(host);
      await DomainSecurityService.instance.refreshCache();
    }

    String raw;
    try {
      raw = await _callWithRetry(
        () => LlmClient.instance.complete(
          baseUrl: config.baseUrl,
          apiKey: config.apiKey,
          model: config.model,
          prompt: prompt,
          maxTokens: 2000,
          temperature: 0.7,
        ),
      );
    } on DioException catch (e) {
      AppLog.fail(Layers.ai, 'generateDailyReportStream', e);
      final msg = e.error is DomainBlockedException
          ? '请求被域名安全策略拦截，请检查服务商域名白名单'
          : 'AI 服务调用失败：${e.message ?? e.toString()}';
      yield ReportGenerationStep(
        stage: '生成失败',
        current: cur,
        total: total,
        isError: true,
        errorMessage: msg,
      );
      return;
    } catch (e, st) {
      AppLog.fail(Layers.ai, 'generateDailyReportStream', e, st);
      yield ReportGenerationStep(
        stage: '生成失败',
        current: cur,
        total: total,
        isError: true,
        errorMessage: 'AI 服务调用失败：$e',
      );
      return;
    }

    // 解析 + 去重阶段
    yield ReportGenerationStep(stage: '正在解析与去重…', current: ++cur, total: total);
    final report = _parseReport(raw, today, keywords);
    // 写入智能缓存：相同输入下次秒出（关键词或模型变化则视为新输入重新生成）
    await AppLog.trace(Layers.db, 'putCachedReport', () async {
      await DatabaseService.instance.putCachedReport(
        cacheKey,
        report,
        config.model,
      );
    });
    AppLog.exit(Layers.ai, 'generateDailyReportStream', '成功生成日报');
    yield ReportGenerationStep(
      stage: '生成完成 ☀️',
      current: cur,
      total: total,
      report: report,
    );
  }

  /// 计算日报缓存键：日期 + 排序后的关键词 + 模型，MD5 摘要。
  /// 决定"相同输入"的定义——关键词/模型改动即视为不同输入，重新生成。
  String _cacheKey(String date, List<String> keywords, String? model) {
    final kw = [...keywords]..sort();
    final base = '$date|${kw.join(',')}|${model ?? ''}';
    return md5.convert(utf8.encode(base)).toString();
  }

  /// 带指数退避的重试包装
  Future<String> _callWithRetry(Future<String> Function() fn) async {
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

  String _buildPrompt(
    String today,
    List<String> keywords,
    Map<String, int> feedback,
  ) {
    final buf = StringBuffer()
      ..writeln('今天是 $today。请基于以下用户关注关键词，生成一份个性化"早晨日报"。')
      ..writeln('关键词（按兴趣权重降序）：${keywords.join('、')}');
    if (feedback.isNotEmpty) {
      final sorted = feedback.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      buf.writeln(
        '用户近期互动热度（越高越感兴趣）：${sorted.take(8).map((e) => '${e.key}=${e.value}').join('、')}',
      );
    }
    buf.writeln('');
    buf.writeln('要求：');
    buf.writeln('1. 只输出一个 JSON 对象，不要任何额外解释或 Markdown 代码块标记；');
    buf.writeln(
      '2. 结构：{"title":"标题","summary":"80字内摘要","content":"Markdown正文(用 ## 小标题分段)","sources":["来源或链接"],"keywords":["关键词"]}；',
    );
    buf.writeln('3. 内容客观准确、条理清晰；不确定的事实不要编造，可写"暂无可靠来源"。');
    buf.writeln('4. 使用简体中文。');
    buf.writeln('5. content 中每条新闻必须写成一行，格式为：');
    buf.writeln(
      '   - **不超过 20 字的小标题**：80~150 字的具体内容，写清发生了什么、'
      '涉及谁、影响是什么，末尾用「（来源：域名）」标注出处，例如「（来源：people.com.cn）」；',
    );
    buf.writeln(
      '   小标题必须是"概括这件事的短语"，不要照抄内容首句，也不要以句号结尾；'
      '内容部分不得与小标题重复。',
    );
    buf.writeln('6. 每个 ## 小节下 2~4 条；sources 数组给出每条对应的完整链接或媒体名，顺序与正文条目一致。');
    return buf.toString();
  }

  DailyReport _parseReport(String raw, String date, List<String> keywords) {
    final json = _extractJson(raw);
    final map = json is Map ? json : <String, dynamic>{};
    final contentRaw = (map['content'] as String?) ?? '';
    // 基于标题 MD5 去重重复小节
    final content = _dedupeContent(contentRaw);
    return DailyReport(
      reportDate: date,
      title: (map['title'] as String?)?.isNotEmpty == true
          ? map['title'] as String
          : '$date 个性化日报',
      content: content,
      summary: (map['summary'] as String?) ?? '',
      sources: List<String>.from(map['sources'] as List? ?? const []),
      keywords: List<String>.from(map['keywords'] as List? ?? keywords),
    );
  }

  /// 从模型文本中提取 JSON（兼容 ```json 代码块 与多余前后文本）
  dynamic _extractJson(String raw) {
    var s = raw.trim();
    final fence = RegExp(r'```(?:json)?\s*([\s\S]*?)```', caseSensitive: false);
    final m = fence.firstMatch(s);
    if (m != null) s = m.group(1)!.trim();
    final start = s.indexOf('{');
    final end = s.lastIndexOf('}');
    if (start >= 0 && end > start) s = s.substring(start, end + 1);
    try {
      return jsonDecode(s);
    } catch (_) {
      // 解析失败时退化为纯文本日报
      return {
        'title': '个性化日报',
        'summary': s.length > 80 ? '${s.substring(0, 80)}…' : s,
        'content': s,
        'sources': <String>[],
        'keywords': <String>[],
      };
    }
  }

  /// 基于标题（## 小节标题）的 MD5 去重，去除重复小节
  String _dedupeContent(String content) {
    final lines = content.split('\n');
    final blocks = <String>[];
    final seen = <String>{};
    var current = StringBuffer();

    void flush() {
      final block = current.toString().trim();
      if (block.isEmpty) return;
      final heading = RegExp(r'^##\s+(.*)$', multiLine: true).firstMatch(block);
      final key = heading != null
          ? md5
                .convert(utf8.encode(heading.group(1)!.trim().toLowerCase()))
                .toString()
          : 'body';
      if (seen.contains(key)) return; // 重复标题小节，丢弃
      seen.add(key);
      blocks.add(block);
    }

    for (final line in lines) {
      if (line.startsWith('## ')) {
        flush();
        current = StringBuffer();
      }
      current.writeln(line);
    }
    flush();
    return blocks.join('\n\n');
  }

  /// 离线兜底：基于本地缓存生成"昨日精选 + 近 3 天热门"回顾版日报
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
      return DailyReport(
        reportDate: today,
        title: '$today 离线日报',
        summary: '当前处于离线状态，且暂无历史缓存。',
        content:
            '## 离线提示\n\n当前无法连接网络，且本地没有历史日报缓存。\n\n'
            '请检查网络连接后下拉刷新，重新生成今日日报。',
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

    AppLog.exit(Layers.ai, 'generateOfflineReport', '已聚合 ${recent.length} 天历史');
    return DailyReport(
      reportDate: today,
      title: '$today 离线回顾日报',
      summary: '离线模式：已为你聚合昨日精选与近 ${recent.length} 天热门关注。',
      content:
          '## 昨日精选\n\n$yesterdayDigest\n\n'
          '## 今日要闻（基于你的关注）\n\n$hotBullets\n\n'
          '---\n\n> 以上为本地缓存回顾。联网后将生成实时个性化日报。',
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
      '利好',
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
      '暴跌',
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

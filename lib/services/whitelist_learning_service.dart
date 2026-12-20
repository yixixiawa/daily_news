import '../core/log.dart';
import '../models/daily_report.dart';
import '../models/domain_whitelist_entry.dart';
import 'database_service.dart';
import 'domain_security_service.dart';
import 'preferences_service.dart';

/// 域名白名单自动学习服务
///
/// 解决问题：初始内置规则有限，且 AI 日报每天会引用大量不同的新闻来源域名，
/// 靠手工维护白名单不现实。
///
/// 做法参考业界成熟的动态白名单思路（APWG 统计学习白名单、WAF 的 URL 自学习）：
///   观察数据 → 去重 → 合法性校验 → 统计打分 → 阈值决策 → 入库 → 人工确认闭环
///
/// 与业界的差异（受限于端侧、无服务端）：
///  - 不使用外部威胁情报/流行度榜单（无服务端、不希望联网画像）；
///  - 学习样本来自**用户自己的日报内容**（sources 与正文中的链接），
///    即"用户实际看到、AI 实际引用过的域名"；
///  - 采用**一票否决 + 加权打分 + 阈值**三段式，低于阈值的一律不自动放行，
///    而是进入待确认列表由用户决定，保证可解释、可回退。
class WhitelistLearningService {
  WhitelistLearningService._();
  static final WhitelistLearningService instance =
      WhitelistLearningService._();

  /// 自动放行阈值（可信度 ≥ 该值时，若学习模式为 auto 则直接放行）
  static const double autoApproveThreshold = 4.0;

  /// 一票否决：这些顶级域几乎是免费/滥用高发区，永不自动放行
  static const Set<String> _highRiskTlds = {
    'tk', 'ml', 'ga', 'cf', 'gq', 'xyz', 'top', 'click', 'download',
    'stream', 'gdn', 'loan', 'work', 'men', 'date', 'racing', 'bid',
  };

  /// 可信顶级域（加分的统计信号）
  static const Set<String> _trustedTlds = {
    'cn', 'com', 'net', 'org', 'gov', 'edu', 'int', 'io', 'co', 'info',
    'biz', 'news', 'media', 'press',
  };

  static final RegExp _urlRe =
      RegExp(r'https?://[^\s)）】>"]+', caseSensitive: false);
  static final RegExp _bareHostRe = RegExp(
      r'\b(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,24}\b',
      caseSensitive: false);

  /// 从一篇日报中学习域名规则
  ///
  /// 返回本次学习的结果（新增 / 自动放行 / 待确认 / 被拒数量），供 UI 提示。
  Future<LearningOutcome> learnFromReport(DailyReport report) async {
    AppLog.enter(Layers.sec, 'learnFromReport', report.reportDate);
    final hosts = <String>{};
    for (final s in report.sources) {
      hosts.addAll(extractHosts(s));
    }
    hosts.addAll(extractHosts(report.content));
    return learnFromHosts(hosts);
  }

  /// 从任意文本中学习（例如用户粘贴的新闻、AI 回答）
  Future<LearningOutcome> learnFromText(String text) =>
      learnFromHosts(extractHosts(text));

  /// 批量学习一组域名
  Future<LearningOutcome> learnFromHosts(Iterable<String> hosts) async {
    final mode = await PreferencesService.instance.getWhitelistLearnMode();
    final outcome = LearningOutcome();
    if (mode == WhitelistLearnMode.off) {
      AppLog.info(Layers.sec, 'learnFromHosts 已关闭，跳过');
      return outcome;
    }

    for (final raw in hosts) {
      final host = _normalizeHost(raw);
      if (host == null) continue;

      // 已在放行名单内：只累计统计，不重复产生建议
      if (await _isAlreadyAllowed(host)) {
        outcome.seen += 1;
        continue;
      }

      final verdict = evaluate(host);
      switch (verdict.decision) {
        case LearningDecision.reject:
          // 一票否决：登记为 rejected，之后不再反复建议打扰用户
          await _upsert(host, verdict.score, WhitelistStatus.rejected);
          outcome.rejected += 1;
          AppLog.warn(Layers.sec, '学习拒绝 $host：${verdict.reason}');
          break;
        case LearningDecision.autoApprove:
          if (mode == WhitelistLearnMode.auto) {
            await _upsert(host, verdict.score, WhitelistStatus.active);
            outcome.approved += 1;
            AppLog.info(Layers.sec, '学习放行 $host（${verdict.score} 分）');
          } else {
            // 确认模式：即便达标也先让用户过目
            await _upsert(host, verdict.score, WhitelistStatus.pending);
            outcome.pending += 1;
          }
          break;
        case LearningDecision.needConfirm:
          await _upsert(host, verdict.score, WhitelistStatus.pending);
          outcome.pending += 1;
          break;
      }
    }

    // 放行名单发生变化时刷新安全服务缓存，使新规则立即生效
    if (outcome.approved > 0) {
      await DomainSecurityService.instance.refreshCache();
    }
    AppLog.exit(Layers.sec, 'learnFromHosts',
        '新增${outcome.pending}待确认 / 放行${outcome.approved} / 拒绝${outcome.rejected}');
    return outcome;
  }

  Future<void> _upsert(String host, double score, String status) async {
    try {
      await DatabaseService.instance
          .upsertLearnedDomain(host, trustScore: score, status: status);
    } catch (e, st) {
      AppLog.fail(Layers.sec, 'upsertLearnedDomain', e, st);
    }
  }

  Future<bool> _isAlreadyAllowed(String host) async {
    try {
      return await DomainSecurityService.instance.isHostAllowed(host);
    } catch (e, st) {
      AppLog.fail(Layers.sec, 'isHostAllowed', e, st);
      return false;
    }
  }

  /// 从文本中提取 host（支持 http(s) 链接与裸域名）
  static Set<String> extractHosts(String text) {
    final out = <String>{};
    for (final m in _urlRe.allMatches(text)) {
      final h = Uri.tryParse(m.group(0)!)?.host;
      if (h != null && h.isNotEmpty) out.add(h);
    }
    // 文本里常出现「来源：xxx.com」这类裸域名，一并收集
    for (final m in _bareHostRe.allMatches(text)) {
      final h = m.group(0)!;
      if (!_looksLikeFileOrEmail(h)) out.add(h);
    }
    return out;
  }

  static bool _looksLikeFileOrEmail(String h) {
    const fileExt = {
      'png', 'jpg', 'jpeg', 'gif', 'svg', 'webp', 'css', 'js', 'json',
      'xml', 'txt', 'md', 'pdf', 'zip', 'apk', 'mp4', 'mp3', 'html', 'htm',
    };
    final last = h.split('.').last.toLowerCase();
    return fileExt.contains(last) || h.contains('@');
  }

  /// 归一化：小写、去首尾点、去 www. 前缀保留原域（记录时保留完整 host）
  static String? _normalizeHost(String raw) {
    var h = raw.trim().toLowerCase();
    if (h.startsWith('http://') || h.startsWith('https://')) {
      h = Uri.tryParse(h)?.host ?? '';
    }
    h = h.replaceAll(RegExp(r'^[.:]+|[.:]+$'), '');
    if (h.isEmpty || h.length > 253) return null;
    if (!h.contains('.')) return null; // 无点号不是合法域名
    if (RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(h)) return null; // IP
    if (h.contains(':')) return null;
    return h;
  }

  /// 评估一个域名：一票否决 + 加权打分 + 阈值决策
  ///
  /// 打分信号（均为本地可得的统计/结构信号，不依赖任何外部服务）：
  ///  +3  已被引用 ≥3 次（重复出现是可信度最强的信号）
  ///  +2  顶级域在可信列表内
  ///  +2  是某条已放行规则的子域（同主体延伸）
  ///  +1  出现在日报 sources 中（AI 主动引用的来源）
  ///  +1  域名层级 ≤3 且无异常字符（结构正常）
  ///  -∞  命中一票否决（IP / punycode / 高风险 TLD / 与白名单域名形似钓鱼）
  static DomainVerdict evaluate(String host) {
    final h = host.toLowerCase();

    // ---------- 一票否决 ----------
    if (RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(h)) {
      return DomainVerdict.reject('IP 直连');
    }
    final labels = h.split('.');
    if (labels.any((l) => l.startsWith('xn--'))) {
      return DomainVerdict.reject('punycode 伪装');
    }
    if (_highRiskTlds.contains(labels.last)) {
      return DomainVerdict.reject('高风险顶级域 .${labels.last}');
    }
    final lookalike = DomainSecurityService.instance.normalizeLookalike(h);
    if (lookalike != h) {
      // 归一化后能匹配到白名单 ⇒ 是形似钓鱼域名，必须拒绝
      if (DomainSecurityService.instance.matchesWhitelistPattern(lookalike)) {
        return DomainVerdict.reject('与白名单域名形似（疑似钓鱼）');
      }
    }

    // ---------- 加权打分 ----------
    double score = 0;
    final reasons = <String>[];

    final hits = DomainSecurityService.instance.hitCountOf(h);
    if (hits >= 3) {
      score += 3;
      reasons.add('已出现 $hits 次');
    }
    if (_trustedTlds.contains(labels.last)) {
      score += 2;
      reasons.add('可信顶级域 .${labels.last}');
    }
    if (DomainSecurityService.instance.matchesWhitelistPattern(h)) {
      score += 2;
      reasons.add('同主体子域');
    }
    if (labels.length <= 3 && !RegExp(r'[^a-z0-9.-]').hasMatch(h)) {
      score += 1;
      reasons.add('结构规范');
    }

    if (score >= autoApproveThreshold) {
      return DomainVerdict.autoApprove(score, reasons.join('、'));
    }
    if (score <= 1) {
      return DomainVerdict.needConfirm(score,
          reasons.isEmpty ? '信息不足，需人工判断' : reasons.join('、'));
    }
    return DomainVerdict.needConfirm(score, reasons.join('、'));
  }
}

/// 学习决策
enum LearningDecision { autoApprove, needConfirm, reject }

/// 单个域名的判定结果
class DomainVerdict {
  DomainVerdict._(this.decision, this.score, this.reason);

  factory DomainVerdict.reject(String reason) =>
      DomainVerdict._(LearningDecision.reject, 0, reason);
  factory DomainVerdict.autoApprove(double score, String reason) =>
      DomainVerdict._(LearningDecision.autoApprove, score, reason);
  factory DomainVerdict.needConfirm(double score, String reason) =>
      DomainVerdict._(LearningDecision.needConfirm, score, reason);

  final LearningDecision decision;
  final double score;
  final String reason;
}

/// 一次学习的汇总结果
class LearningOutcome {
  int seen = 0; // 已在放行名单内，仅累计
  int approved = 0; // 自动放行
  int pending = 0; // 待用户确认
  int rejected = 0; // 一票否决

  bool get isEmpty => approved == 0 && pending == 0 && rejected == 0;

  @override
  String toString() =>
      '待确认 $pending · 放行 $approved · 拒绝 $rejected · 已存在 $seen';
}

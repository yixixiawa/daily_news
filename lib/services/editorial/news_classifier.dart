import '../../core/log.dart';
import '../../models/category/news_category.dart';
import '../../models/raw_article.dart';
import '../repositories/category_repository.dart';

/// 可选的 LLM 分类适配器；业务层只接收结构化分类结果，不接触数据库。
typedef LlmCategoryClassifier = Future<List<ArticleCategory>> Function(
  RawArticle article,
  List<NewsCategory> activeCategories,
);

/// 规则 + LLM 分类适配（§4.6）。
///
/// 规则分类先处理高确定性关键词；置信度不足时可交给注入的 LLM 适配器。
/// 本类不直接写库：由 [CategoryRepository.applyAutoClassification] 统一
/// 校验分类有效性并保护手动锁定的关联。
class NewsClassifier {
  NewsClassifier(this._repository, {this.llmClassifier});

  final CategoryRepository _repository;
  final LlmCategoryClassifier? llmClassifier;
  static const String ruleVersion = 'rule_v1';
  static const String llmVersion = 'llm_v1';

  /// 内置分类关键词表（标题权重高于正文摘要）。
  static const Map<String, List<String>> keywords = {
    'tech.ai': [
      '人工智能', '大模型', 'AI', 'LLM', 'GPT', '生成式', '机器学习',
      '深度学习', '算力', '推理模型', '智能体', 'Agent',
    ],
    'tech.software': [
      '软件开发', '编程', '代码', '框架', 'IDE', '开发者', '编程语言',
      'Rust', 'Python', 'Flutter', 'Dart', '开源框架',
    ],
    'tech.opensource': ['开源', 'GitHub', 'Apache', 'MIT 协议', '社区项目', '仓库'],
    'tech.network': ['5G', '6G', '网络通信', '光纤', '基站', '卫星互联网', '宽带'],
    'tech.cloud': ['云计算', '云服务', '阿里云', 'AWS', 'Kubernetes', '容器', '服务器'],
    'tech.hardware': ['手机', '芯片组', '硬件', '电脑', '显卡', '设备发布', '消费电子'],
    'tech.semiconductor': ['半导体', '芯片', '晶圆', '台积电', '光刻机', 'GPU', 'DRAM'],
    'security.vuln': ['漏洞', 'CVE', '补丁', '0day', '安全更新', '修复'],
    'security.incident': ['攻击', '勒索', '入侵', 'DDoS', '安全事件', '应急响应'],
    'security.intel': ['威胁情报', '恶意软件', '钓鱼', 'APT', '黑产'],
    'security.breach': ['数据泄露', '信息泄露', '撞库', '隐私泄露'],
    'security.policy': ['网络安全法', '数据安全', '合规', '等保', '监管要求'],
    'business.macro': ['宏观经济', 'GDP', 'CPI', '央行', '利率', '货币政策', '通胀'],
    'business.market': ['股市', 'A股', '港股', '美股', '汇率', '债券', '期货', '指数'],
    'business.company': ['财报', '营收', '裁员', 'CEO', '企业动态', '公司'],
    'business.funding': ['融资', '并购', 'IPO', '估值', '投资', '收购'],
    'business.product': ['发布会', '新品', '产品发布', '上线'],
    'world.relations': ['外交', '会谈', '国际关系', '多边', '联合国'],
    'world.policy': ['政策法规', '法案', '条例', '国务院', '监管政策'],
    'world.industry': ['产业政策', '规划', '补贴', '扶持', '行业规范'],
    'world.trade': ['贸易', '关税', '进出口', '自贸', '供应链'],
    'society.events': ['社会事件', '民生', '法院', '判决', '公益'],
    'society.safety': ['公共安全', '消防', '应急', '事故', '交通管制'],
    'society.education': ['教育', '高校', '招生', '考试', '教育部'],
    'society.transport': ['交通', '高铁', '地铁', '航空', '公路'],
  };

  /// 规则分类：返回按置信度排序的候选（通常 1–3 个标签）。
  List<ArticleCategory> ruleCandidates(
    RawArticle article, {
    List<NewsCategory>? categories,
    double minConfidence = 0.35,
    int maxCategories = 3,
  }) {
    final title = article.title.toLowerCase();
    final body = '${article.summary} ${article.content}'.toLowerCase();
    final active = categories ?? const <NewsCategory>[];
    final bySlug = {for (final c in active) c.slug: c};
    final scored = <({String slug, double score})>[];

    for (final entry in keywords.entries) {
      final category = bySlug[entry.key];
      if (category == null || !category.isActive) continue;
      var hits = 0.0;
      for (final kw in entry.value) {
        final lower = kw.toLowerCase();
        if (title.contains(lower)) {
          hits += 2;
        } else if (body.contains(lower)) {
          hits += 1;
        }
      }
      if (hits <= 0) continue;
      final confidence = (0.35 + hits * 0.15).clamp(0.0, 0.98);
      scored.add((slug: entry.key, score: confidence));
    }

    // 用户自定义分类：按分类名/描述命中标题或正文。
    for (final c in active) {
      if (c.origin != CategoryOrigin.user) continue;
      final terms = [c.name, ...c.description.split(RegExp(r'[,，、\s]+'))]
          .map((s) => s.trim().toLowerCase())
          .where((s) => s.length >= 2)
          .toList();
      var hits = 0.0;
      for (final term in terms) {
        if (title.contains(term)) {
          hits += 2;
        } else if (body.contains(term)) {
          hits += 1;
        }
      }
      if (hits > 0) {
        scored.add((slug: c.slug, score: (0.35 + hits * 0.15).clamp(0.0, 0.98)));
      }
    }

    scored.sort((a, b) => b.score.compareTo(a.score));
    return [
      for (final s in scored.take(maxCategories))
        if (s.score >= minConfidence)
          ArticleCategory(
            articleId: article.articleId,
            categoryId: bySlug[s.slug]!.categoryId,
            confidence: s.score,
            classificationSource: ClassificationSource.rule,
            classifierVersion: ruleVersion,
          ),
    ];
  }

  /// 完整分类流程：规则优先，低置信度时调用可选 LLM 适配器，最后统一入库。
  Future<List<ArticleCategory>> classify(
    RawArticle article, {
    bool useLlm = true,
    bool allowOverrideManual = false,
  }) async {
    final active = await _repository.getAll();
    var candidates = ruleCandidates(article, categories: active);
    var source = ClassificationSource.rule;
    var version = ruleVersion;
    if (useLlm && llmClassifier != null && candidates.isEmpty) {
      try {
        final llm = await llmClassifier!(article, active);
        if (llm.isNotEmpty) {
          candidates = llm;
          source = ClassificationSource.llm;
          version = llmVersion;
        }
      } catch (e, st) {
        AppLog.fail(Layers.ai, 'NewsClassifier.llm', e, st);
      }
    }
    final normalized = [
      for (final c in candidates)
        ArticleCategory(
          articleId: article.articleId,
          categoryId: c.categoryId,
          confidence: c.confidence,
          classificationSource: c.classificationSource == ClassificationSource.manual
              ? source
              : c.classificationSource,
          classifierVersion: c.classifierVersion ?? version,
        ),
    ];
    return _repository.applyAutoClassification(
      article.articleId,
      normalized,
      allowOverrideManual: allowOverrideManual,
    );
  }

  Future<int> classifyArticles(
    List<RawArticle> articles, {
    bool useLlm = true,
  }) async {
    var count = 0;
    for (final article in articles) {
      final written = await classify(article, useLlm: useLlm);
      if (written.isNotEmpty) count++;
    }
    return count;
  }
}

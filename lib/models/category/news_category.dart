enum CategoryOrigin {
  system('system'),
  user('user');

  const CategoryOrigin(this.value);
  final String value;
}

enum ClassificationSource {
  rule('rule'),
  llm('llm'),
  agent('agent'),
  manual('manual');

  const ClassificationSource(this.value);
  final String value;
}

/// 分类实体：ID 稳定、名称可改；支持层级与软停用（§4.2）。
class NewsCategory {
  NewsCategory({
    String? categoryId,
    this.parentId,
    required this.slug,
    required this.name,
    this.description = '',
    this.origin = CategoryOrigin.user,
    this.isActive = true,
    this.sortOrder = 0,
    DateTime? createdAt,
    DateTime? updatedAt,
  })  : categoryId = categoryId ?? 'cat_$slug',
        createdAt = createdAt ?? DateTime.now().toUtc(),
        updatedAt = updatedAt ?? DateTime.now().toUtc();

  final String categoryId;
  final String? parentId;
  final String slug;
  final String name;
  final String description;
  final CategoryOrigin origin;
  final bool isActive;
  final int sortOrder;
  final DateTime createdAt;
  final DateTime updatedAt;

  NewsCategory copyWith({
    String? parentId,
    String? slug,
    String? name,
    String? description,
    bool? isActive,
    int? sortOrder,
    DateTime? updatedAt,
  }) => NewsCategory(
    categoryId: categoryId,
    parentId: parentId ?? this.parentId,
    slug: slug ?? this.slug,
    name: name ?? this.name,
    description: description ?? this.description,
    origin: origin,
    isActive: isActive ?? this.isActive,
    sortOrder: sortOrder ?? this.sortOrder,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  Map<String, Object?> toMap() => {
    'category_id': categoryId,
    'parent_id': parentId,
    'slug': slug,
    'name': name,
    'description': description,
    'origin': origin.value,
    'is_active': isActive ? 1 : 0,
    'sort_order': sortOrder,
    'created_at': createdAt.toIso8601String(),
    'updated_at': updatedAt.toIso8601String(),
  };

  factory NewsCategory.fromMap(Map<String, Object?> m) => NewsCategory(
    categoryId: m['category_id'] as String,
    parentId: m['parent_id'] as String?,
    slug: m['slug'] as String,
    name: m['name'] as String,
    description: m['description'] as String? ?? '',
    origin: m['origin'] == 'system'
        ? CategoryOrigin.system
        : CategoryOrigin.user,
    isActive: (m['is_active'] as num?) != 0,
    sortOrder: (m['sort_order'] as num?)?.toInt() ?? 0,
    createdAt: DateTime.parse(m['created_at'] as String).toUtc(),
    updatedAt: DateTime.parse(m['updated_at'] as String).toUtc(),
  );

  /// 系统内置分类：稳定 slug / ID，幂等写入，不随启动重复创建（§8.2）。
  static List<NewsCategory> builtins() {
    final now = DateTime.utc(2026, 1, 1);
    const specs = <(String, String, String?, String, int)>[
      ('tech', '科技与互联网', null, '技术产业与互联网动态', 10),
      ('tech.ai', '人工智能', 'cat_tech', '大模型、算法与智能应用', 1),
      ('tech.software', '软件开发', 'cat_tech', '工程实践与开发工具', 2),
      ('tech.opensource', '开源项目', 'cat_tech', '开源社区与项目发布', 3),
      ('tech.network', '网络与通信', 'cat_tech', '通信基础设施与网络技术', 4),
      ('tech.cloud', '云计算', 'cat_tech', '云服务与基础设施', 5),
      ('tech.hardware', '硬件', 'cat_tech', '消费电子与硬件设备', 6),
      ('tech.semiconductor', '半导体', 'cat_tech', '芯片制造与供应链', 7),
      ('security', '网络安全', null, '漏洞、威胁与合规', 20),
      ('security.vuln', '漏洞与补丁', 'cat_security', 'CVE 与修复公告', 1),
      ('security.incident', '安全事件', 'cat_security', '攻击事件与应急响应', 2),
      ('security.intel', '威胁情报', 'cat_security', '团伙、恶意代码与情报', 3),
      ('security.breach', '数据泄露', 'cat_security', '数据泄露与隐私事故', 4),
      ('security.policy', '合规与政策', 'cat_security', '安全法规与合规要求', 5),
      ('business', '财经与商业', null, '宏观、市场与企业', 30),
      ('business.macro', '宏观经济', 'cat_business', '经济数据与货币政策', 1),
      ('business.market', '金融市场', 'cat_business', '股市、汇市与债券', 2),
      ('business.company', '企业动态', 'cat_business', '公司经营与人事', 3),
      ('business.funding', '融资并购', 'cat_business', '投融资与并购交易', 4),
      ('business.product', '产品发布', 'cat_business', '新品与商业发布', 5),
      ('world', '国际与政策', null, '国际关系与产业政策', 40),
      ('world.relations', '国际关系', 'cat_world', '外交与国际合作', 1),
      ('world.policy', '政策法规', 'cat_world', '法律法规与监管', 2),
      ('world.industry', '产业政策', 'cat_world', '行业规划与扶持', 3),
      ('world.trade', '贸易', 'cat_world', '进出口与贸易协定', 4),
      ('society', '社会与公共事务', null, '社会民生与公共安全', 50),
      ('society.events', '社会事件', 'cat_society', '社会热点与民生', 1),
      ('society.safety', '公共安全', 'cat_society', '应急与治安', 2),
      ('society.education', '教育', 'cat_society', '教育政策与院校', 3),
      ('society.transport', '交通', 'cat_society', '交通出行与基础设施', 4),
    ];
    return [
      for (final (slug, name, parentId, desc, order) in specs)
        NewsCategory(
          categoryId: 'cat_${slug.replaceAll('.', '_')}',
          parentId: parentId,
          slug: slug,
          name: name,
          description: desc,
          origin: CategoryOrigin.system,
          sortOrder: order,
          createdAt: now,
          updatedAt: now,
        ),
    ];
  }
}

/// 文章与分类的多对多关联：手动分类带锁，自动分类不得覆盖（§4.2 / §4.6）。
class ArticleCategory {
  ArticleCategory({
    required this.articleId,
    required this.categoryId,
    this.confidence,
    required this.classificationSource,
    this.classifierVersion,
    bool isManual = false,
    DateTime? classifiedAt,
  })  : isManual = isManual || classificationSource == ClassificationSource.manual,
        classifiedAt = classifiedAt ?? DateTime.now().toUtc();

  final String articleId;
  final String categoryId;
  final double? confidence;
  final ClassificationSource classificationSource;
  final String? classifierVersion;
  final bool isManual;
  final DateTime classifiedAt;

  Map<String, Object?> toMap() => {
    'article_id': articleId,
    'category_id': categoryId,
    'confidence': confidence,
    'classification_source': classificationSource.value,
    'classifier_version': classifierVersion,
    'is_manual': isManual ? 1 : 0,
    'classified_at': classifiedAt.toIso8601String(),
  };

  factory ArticleCategory.fromMap(Map<String, Object?> m) => ArticleCategory(
    articleId: m['article_id'] as String,
    categoryId: m['category_id'] as String,
    confidence: (m['confidence'] as num?)?.toDouble(),
    classificationSource: ClassificationSource.values.firstWhere(
      (s) => s.value == m['classification_source'],
      orElse: () => ClassificationSource.rule,
    ),
    classifierVersion: m['classifier_version'] as String?,
    isManual: (m['is_manual'] as num?) == 1,
    classifiedAt: DateTime.parse(m['classified_at'] as String).toUtc(),
  );
}

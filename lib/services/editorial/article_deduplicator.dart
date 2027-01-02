import '../../models/raw_article.dart';

/// 同一事件的文章簇：一篇文章 + 被判定为同一事件的其他来源报道。
///
/// 去重不会丢弃任何来源：簇内保留全部 [articles] 与 [sources]，
/// 提示词会把全部 article_id / 来源 URL 一并提供给模型，
/// 避免多来源报道的不同观点在去重阶段被抹掉。
class ArticleCluster {
  ArticleCluster({
    required this.primary,
    required this.articles,
    required this.sources,
  });

  /// 代表文章（正文最完整的一篇）
  final RawArticle primary;

  /// 簇内全部文章（primary 在首位）
  final List<RawArticle> articles;

  /// 簇内全部「文章—来源」关联（去重后）
  final List<ArticleSource> sources;

  bool get isMultiSource => articles.length > 1 || sourceIds.length > 1;

  List<String> get articleIds => [for (final a in articles) a.articleId];

  Set<String> get sourceIds => {for (final s in sources) s.sourceId};

  Set<String> get endpointIds => {for (final s in sources) s.endpointId};

  /// 簇内出现的全部真实 URL（文章规范 URL 优先，其次是来源原始链接）
  List<String> get sourceUrls {
    final seen = <String>{};
    final out = <String>[];
    for (final a in articles) {
      if (seen.add(a.canonicalUrl)) out.add(a.canonicalUrl);
    }
    for (final s in sources) {
      if (seen.add(s.originalUrl)) out.add(s.originalUrl);
    }
    return out;
  }

  Set<String> get sourceHosts => {
    for (final url in sourceUrls)
      if (Uri.tryParse(url)?.host.isNotEmpty == true)
        Uri.parse(url).host.toLowerCase(),
  };

  DateTime get effectiveTime {
    final t = primary.publishedAt ?? primary.fetchedAt;
    return t.toUtc();
  }
}

class DedupeResult {
  const DedupeResult({required this.clusters, required this.duplicateCount});

  final List<ArticleCluster> clusters;

  /// 被合并进同一事件簇的重复文章数量（总文章数 - 簇数）
  final int duplicateCount;
}

/// 文章去重与多来源事件合并。
///
/// 判定同一事件的条件（满足其一）：
/// 1. 内容指纹相同（正文完全一致）；
/// 2. 规范化标题相同（短标题额外要求同域或摘要/正文有重叠，避免误合并通用标题）；
/// 3. 规范化标题的字符二元组 Jaccard 相似度 >= 0.78（短标题要求更高）。
///
/// 纯 Dart，无网络/数据库依赖，可离线单测。
class ArticleDeduplicator {
  ArticleDeduplicator._();

  static DedupeResult dedupe(List<RawArticleWithSources> input) {
    if (input.isEmpty) {
      return const DedupeResult(clusters: [], duplicateCount: 0);
    }
    final n = input.length;
    final parent = List<int>.generate(n, (i) => i);

    int find(int x) {
      while (parent[x] != x) {
        parent[x] = parent[parent[x]];
        parent[x] = parent[x];
        x = parent[x];
      }
      return x;
    }

    void union(int a, int b) {
      final ra = find(a);
      final rb = find(b);
      if (ra != rb) parent[rb] = ra;
    }

    // 预计算标题与内容特征，避免 O(n²) 中重复计算
    final normTitles = [for (final e in input) normalizeTitle(e.article.title)];
    final hosts = [for (final e in input) _hostOf(e.article.canonicalUrl)];
    final contentKeys = [for (final e in input) _contentFingerprint(e.article)];

    for (var i = 0; i < n; i++) {
      for (var j = i + 1; j < n; j++) {
        if (find(i) == find(j)) continue;
        if (_isSameEvent(
          titleA: normTitles[i],
          titleB: normTitles[j],
          hostA: hosts[i],
          hostB: hosts[j],
          contentA: contentKeys[i],
          contentB: contentKeys[j],
          hashA: input[i].article.contentHash,
          hashB: input[j].article.contentHash,
        )) {
          union(i, j);
        }
      }
    }

    final groups = <int, List<int>>{};
    for (var i = 0; i < n; i++) {
      (groups[find(i)] ??= []).add(i);
    }

    // 按输入中首次出现的顺序输出簇，保证结果稳定
    final emitted = <int>{};
    final clusters = <ArticleCluster>[];
    for (var i = 0; i < n; i++) {
      final root = find(i);
      if (!emitted.add(root)) continue;
      final indices = groups[root]!;
      final members = [for (final idx in indices) input[idx]];
      // 正文最完整的文章作为代表；并列时取更早发布的
      members.sort((a, b) {
        final byLen = b.article.content.length.compareTo(
          a.article.content.length,
        );
        if (byLen != 0) return byLen;
        final byTime = (a.article.publishedAt ?? a.article.fetchedAt).compareTo(
          b.article.publishedAt ?? b.article.fetchedAt,
        );
        if (byTime != 0) return byTime;
        return a.article.articleId.compareTo(b.article.articleId);
      });
      final articles = <RawArticle>[];
      final sources = <ArticleSource>[];
      final articleSeen = <String>{};
      final sourceSeen = <String>{};
      for (final m in members) {
        if (articleSeen.add(m.article.articleId)) {
          articles.add(m.article);
        }
        for (final s in m.sources) {
          final key = '${s.articleId}|${s.sourceId}|${s.endpointId}';
          if (sourceSeen.add(key)) sources.add(s);
        }
      }
      clusters.add(
        ArticleCluster(
          primary: articles.first,
          articles: articles,
          sources: sources,
        ),
      );
    }
    return DedupeResult(
      clusters: clusters,
      duplicateCount: n - clusters.length,
    );
  }

  static bool _isSameEvent({
    required String titleA,
    required String titleB,
    required String hostA,
    required String hostB,
    required String contentA,
    required String contentB,
    required String hashA,
    required String hashB,
  }) {
    if (hashA.isNotEmpty && hashA == hashB) return true;
    if (titleA.isEmpty || titleB.isEmpty) return false;
    final sameTitle = titleA == titleB;
    final titleSim = similarity(titleA, titleB);
    final short = titleA.length < 6 || titleB.length < 6;
    final sameHost = hostA == hostB && hostA.isNotEmpty;
    final contentSim = similarity(contentA, contentB);

    if (short) {
      // 通用短标题误合并风险高：必须同域且正文/摘要高度重叠
      return sameTitle && sameHost && contentSim >= 0.6;
    }
    if (sameTitle) {
      // 标题完全相同：同域或正文/摘要存在明显重叠才视为同一事件
      return sameHost || contentSim >= 0.35 || contentA == contentB;
    }
    return titleSim >= 0.78 && (sameHost || contentSim >= 0.25);
  }

  /// 规范化标题：小写，去除空白与中英文标点，仅保留字母数字与 CJK 字符
  static String normalizeTitle(String input) {
    final lower = input.toLowerCase();
    return lower.replaceAll(
      RegExp(
        r'''[\s,.;:!?'"`~@#$%^&*()_+\-=\[\]{}\\|/<>，。；：！？、·—…（）【】「」『』“”‘’《》]+''',
      ),
      '',
    );
  }

  /// 字符二元组 Jaccard 相似度（0~1）。短字符串退化为完全相等判定。
  static double similarity(String a, String b) {
    if (a.isEmpty || b.isEmpty) return 0;
    if (a == b) return 1;
    final ra = a.runes.toList();
    final rb = b.runes.toList();
    if (ra.length < 2 || rb.length < 2) return 0;
    final setA = <String>{};
    for (var i = 0; i < ra.length - 1; i++) {
      setA.add('${ra[i]}-${ra[i + 1]}');
    }
    final setB = <String>{};
    for (var i = 0; i < rb.length - 1; i++) {
      setB.add('${rb[i]}-${rb[i + 1]}');
    }
    final inter = setA.intersection(setB).length;
    final union = setA.union(setB).length;
    return union == 0 ? 0 : inter / union;
  }

  /// 正文指纹（取前 600 个字符的规范化二元组集合描述），用于近似重复判断
  static String _contentFingerprint(RawArticle a) {
    final base = a.content.trim().isNotEmpty ? a.content : a.summary;
    final normalized = normalizeTitle(
      base.length > 600 ? base.substring(0, 600) : base,
    );
    return normalized;
  }

  static String _hostOf(String url) =>
      Uri.tryParse(url)?.host.toLowerCase() ?? '';
}

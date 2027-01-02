import 'package:daily_news/models/category/news_category.dart';
import 'package:daily_news/models/raw_article.dart';
import 'package:daily_news/services/repositories/category_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/migration_test_db.dart';

RawArticle sampleArticle(String id, String title, String content) => RawArticle(
  articleId: id,
  canonicalUrl: 'https://news.example.com/$id',
  title: title,
  content: content,
  summary: content.substring(0, content.length > 40 ? 40 : content.length),
  contentHash: 'hash_$id',
  fetchedAt: DateTime.utc(2026, 12, 25, 8),
);

void main() {
  setUpAll(initTestFfi);

  Future<(dynamic, CategoryRepository)> setup() async {
    final db = await openMigratedTestDb();
    final repo = CategoryRepository(db);
    await repo.ensureBuiltins();
    return (db, repo);
  }

  test('内置分类幂等写入，支持父子层级与自定义分类 CRUD', () async {
    final (db, repo) = await setup();
    addTearDown(db.close);
    final count1 = (await repo.getAll()).length;
    await repo.ensureBuiltins();
    await repo.ensureBuiltins();
    expect((await repo.getAll()).length, count1);
    expect(count1, greaterThan(20));

    final tree = repo.buildTree(await repo.getAll());
    expect(tree.map((n) => n.category.slug), containsAll(['tech', 'security', 'business', 'world', 'society']));
    final tech = tree.firstWhere((n) => n.category.slug == 'tech');
    expect(tech.children.map((n) => n.category.slug), contains('tech.ai'));

    final custom = await repo.createUserCategory(
      name: '量子计算',
      slug: 'quantum',
      parentId: 'cat_tech',
      description: '量子硬件与算法',
    );
    expect(custom.origin, CategoryOrigin.user);
    expect(custom.parentId, 'cat_tech');
    final updated = custom.copyWith(name: '量子信息');
    await repo.updateCategory(updated);
    expect((await repo.getById(custom.categoryId))!.name, '量子信息');

    expect(
      () => repo.createUserCategory(name: '非法', slug: 'Bad Slug!'),
      throwsA(isA<ArgumentError>()),
    );
    expect(
      () => repo.updateCategory(custom.copyWith(parentId: custom.categoryId)),
      throwsArgumentError,
    );
  });

  test('系统分类不可物理删除，停用后不再参与自动分类', () async {
    final (db, repo) = await setup();
    addTearDown(db.close);
    expect(
      () => repo.deleteUserCategory('cat_tech'),
      throwsA(isA<StateError>()),
    );
    await repo.setActive('cat_tech_ai', false);
    expect((await repo.getAll()).map((c) => c.categoryId), isNot(contains('cat_tech_ai')));

    expect(
      () => repo.applyAutoClassification(
        'a1',
        [ArticleCategory(
          articleId: 'a1',
          categoryId: 'cat_tech_ai',
          classificationSource: ClassificationSource.rule,
        )],
      ),
      throwsA(isA<StateError>()),
    );
    expect(await repo.getForArticle('a1'), isEmpty);
  });

  test('多标签、手动分类锁、统计与分页查询一致且不修改原文', () async {
    final (db, repo) = await setup();
    addTearDown(db.close);
    for (var i = 0; i < 5; i++) {
      await db.insert('raw_articles', sampleArticle('a$i', 'AI 与安全漏洞 $i', '大模型出现 CVE 漏洞').toMap());
    }
    final c1 = ArticleCategory(
      articleId: 'a0',
      categoryId: 'cat_tech_ai',
      confidence: 0.9,
      classificationSource: ClassificationSource.rule,
      classifierVersion: 'rule_v1',
    );
    final c2 = ArticleCategory(
      articleId: 'a0',
      categoryId: 'cat_security_vuln',
      confidence: 0.8,
      classificationSource: ClassificationSource.llm,
    );
    expect(await repo.applyAutoClassification('a0', [c1, c2]), hasLength(2));
    expect(await repo.countArticles('cat_tech_ai'), 1);
    expect(await repo.countArticles('cat_tech', includeChildren: true), 1);

    // 手动锁定后，自动分类不得覆盖
    await repo.setManualCategories('a0', ['cat_security_incident']);
    expect(await repo.getManualCategoryIds('a0'), ['cat_security_incident']);
    await repo.applyAutoClassification('a0', [c1, c2]);
    final after = await repo.getForArticle('a0');
    expect(after.map((c) => c.categoryId), ['cat_security_incident']);
    expect(after.single.isManual, isTrue);

    // 其余文章自动分类并分页
    for (var i = 1; i < 5; i++) {
      await repo.applyAutoClassification('a$i', [
        ArticleCategory(
          articleId: 'a$i',
          categoryId: 'cat_tech_ai',
          classificationSource: ClassificationSource.rule,
        ),
      ]);
    }
    expect(await repo.countArticles('cat_tech', includeChildren: true), 4);
    final page1 = await repo.queryArticlesByCategory('cat_tech', includeChildren: true, limit: 2, offset: 0);
    final page2 = await repo.queryArticlesByCategory('cat_tech', includeChildren: true, limit: 2, offset: 2);
    expect(page1, hasLength(2));
    expect(page2, hasLength(2));
    expect(page1.map((e) => e.article.articleId).toSet().intersection(page2.map((e) => e.article.articleId).toSet()), isEmpty);

    // 分类变更不改动原始文章正文
    final raw = (await db.query('raw_articles', where: "article_id = 'a0'")).single;
    expect(raw['title'], 'AI 与安全漏洞 0');
    expect(raw['content'], '大模型出现 CVE 漏洞');
  });
}

import 'package:daily_news/models/category/news_category.dart';
import 'package:daily_news/services/editorial/news_classifier.dart';
import 'package:daily_news/services/repositories/category_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'category_repository_test.dart' as fixtures;
import 'helpers/migration_test_db.dart';

void main() {
  setUpAll(initTestFfi);

  test('规则分类输出多标签并带置信度与版本，可追溯', () async {
    final db = await openMigratedTestDb();
    addTearDown(db.close);
    final repo = CategoryRepository(db);
    await repo.ensureBuiltins();
    final classifier = NewsClassifier(repo);
    final article = fixtures.sampleArticle(
      'c1',
      '人工智能大模型发布新版本',
      '新模型在开源社区引发关注，涉及 GPU 算力与推理优化，并修复了安全漏洞 CVE。',
    );
    await db.insert('raw_articles', article.toMap());
    final candidates = classifier.ruleCandidates(article, categories: await repo.getAll());
    expect(candidates.map((c) => c.categoryId), contains('cat_tech_ai'));
    expect(candidates.first.confidence, greaterThan(0.35));
    expect(candidates.first.classifierVersion, NewsClassifier.ruleVersion);

    final written = await classifier.classify(article);
    expect(written, isNotEmpty);
    expect((await repo.getForArticle('c1')).first.classificationSource,
        ClassificationSource.rule);
  });

  test('规则无命中时调用 LLM 适配器并保留来源与版本', () async {
    final db = await openMigratedTestDb();
    addTearDown(db.close);
    final repo = CategoryRepository(db);
    await repo.ensureBuiltins();
    final classifier = NewsClassifier(
      repo,
      llmClassifier: (article, active) async => [
        ArticleCategory(
          articleId: article.articleId,
          categoryId: 'cat_world_trade',
          confidence: 0.72,
          classificationSource: ClassificationSource.llm,
          classifierVersion: 'llm_v2',
        ),
      ],
    );
    final article = fixtures.sampleArticle('c2', '地方举行年度工作会议', '会议讨论了年度工作安排与后勤保障');
    await db.insert('raw_articles', article.toMap());
    final written = await classifier.classify(article);
    expect(written.single.classificationSource, ClassificationSource.llm);
    expect(written.single.classifierVersion, 'llm_v2');
    expect(written.single.confidence, 0.72);
  });

  test('手动锁定分类后重复自动分类不会覆盖', () async {
    final db = await openMigratedTestDb();
    addTearDown(db.close);
    final repo = CategoryRepository(db);
    await repo.ensureBuiltins();
    await db.insert('raw_articles',
        fixtures.sampleArticle('c3', '大模型芯片融资', 'AI 芯片企业完成融资').toMap());
    await repo.setManualCategories('c3', ['cat_business_funding']);
    final classifier = NewsClassifier(repo);
    await classifier.classify(fixtures.sampleArticle('c3', '大模型芯片融资', 'AI 芯片企业完成融资'));
    expect(await repo.getManualCategoryIds('c3'), ['cat_business_funding']);
  });
}

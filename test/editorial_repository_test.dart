import 'package:daily_news/models/editorial_run.dart';
import 'package:daily_news/models/editorial_template.dart';
import 'package:daily_news/services/repositories/editorial_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/migration_test_db.dart';

void main() {
  setUpAll(initTestFfi);

  test('内置模板惰性种子：六个默认模板、不可改不可删', () async {
    final db = await openMigratedTestDb();
    addTearDown(db.close);
    final repo = EditorialRepository(db);

    final templates = await repo.getTemplates();
    expect(templates, hasLength(6));
    expect(templates.map((t) => t.templateId), [
      EditorialTemplate.newsBriefTemplateId,
      EditorialTemplate.timelineTemplateId,
      EditorialTemplate.deepAnalysisTemplateId,
      EditorialTemplate.techTrackingTemplateId,
      EditorialTemplate.securityIntelTemplateId,
      EditorialTemplate.customTemplateId,
    ]);
    expect(templates.every((t) => t.isBuiltin), isTrue);

    // 重复调用不会重复插入
    expect(await repo.getTemplates(), hasLength(6));

    final brief = templates.first;
    await expectLater(
      repo.updateTemplate(brief.copyWith(name: '改名')),
      throwsA(isA<StateError>()),
    );
    await expectLater(
      repo.deleteTemplate(brief.templateId),
      throwsA(isA<StateError>()),
    );
  });

  test('自定义模板创建、校验、版本递增、启停与删除', () async {
    final db = await openMigratedTestDb();
    addTearDown(db.close);
    final repo = EditorialRepository(db);

    await expectLater(
      repo.createCustom(name: ' ', systemPrompt: 'x'),
      throwsA(isA<FormatException>()),
    );
    await expectLater(
      repo.createCustom(name: 'x', systemPrompt: 'x', maxOutputItems: 0),
      throwsA(isA<FormatException>()),
    );
    await expectLater(
      repo.createCustom(name: 'x', systemPrompt: 'x', maxOutputTokens: 10),
      throwsA(isA<FormatException>()),
    );

    final created = await repo.createCustom(
      name: '我的模板',
      description: '说明',
      systemPrompt: '只保留最重要的三条',
      maxOutputItems: 3,
      maxOutputTokens: 600,
    );
    expect(created.isBuiltin, isFalse);
    expect(created.version, 1);

    await repo.updateTemplate(
      created.copyWith(systemPrompt: '只保留最重要的两条', maxOutputItems: 2),
    );
    final updated = (await repo.getTemplate(created.templateId))!;
    expect(updated.systemPrompt, '只保留最重要的两条');
    expect(updated.maxOutputItems, 2);
    expect(updated.version, 2);

    await repo.setEnabled(created.templateId, false);
    expect((await repo.getTemplate(created.templateId))!.enabled, isFalse);
    expect(
      (await repo.getTemplates(includeDisabled: false))
          .any((t) => t.templateId == created.templateId),
      isFalse,
    );

    expect(await repo.deleteTemplate(created.templateId), 1);
    expect(await repo.getTemplate(created.templateId), isNull);
  });

  test('复制内置模板为自定义模板保留原指令', () async {
    final db = await openMigratedTestDb();
    addTearDown(db.close);
    final repo = EditorialRepository(db);
    final brief = (await repo.getTemplate(
      EditorialTemplate.newsBriefTemplateId,
    ))!;
    final copy = await repo.duplicateAsCustom(brief, name: '简报副本');
    expect(copy.isBuiltin, isFalse);
    expect(copy.systemPrompt, brief.systemPrompt);
    expect(copy.maxOutputItems, brief.maxOutputItems);
  });

  test('编译运行记录持久化、状态、追溯与关联日报', () async {
    final db = await openMigratedTestDb();
    addTearDown(db.close);
    final repo = EditorialRepository(db);
    await db.insert('subscription_profiles', {
      'subscription_id': 'sub1',
      'name': '订阅一',
      'created_at': '2026-12-24T00:00:00Z',
      'updated_at': '2026-12-24T00:00:00Z',
    });

    final run = EditorialRun(
      runId: 'run_1',
      subscriptionId: 'sub1',
      templateId: EditorialTemplate.newsBriefTemplateId,
      model: 'deepseek-chat',
      cacheKey: 'abc',
      status: EditorialRunStatus.completed,
      articleCount: 3,
      outputCount: 2,
      rejectedCount: 1,
      warnings: const ['拒绝：来源 URL 不在采集记录中'],
      itemTrace: const [
        {
          'title': '条目一',
          'article_ids': ['a1', 'a2'],
          'source_urls': ['https://a.example/1'],
          'claim_type': 'fact',
          'confidence': 'high',
        },
        {
          'title': '条目二',
          'article_ids': ['a3'],
          'source_urls': ['https://b.example/2'],
          'claim_type': 'inference',
          'confidence': 'low',
        },
      ],
      createdAt: DateTime.utc(2026, 12, 24, 8),
      reportDate: '2026-12-24',
      finishedAt: DateTime.utc(2026, 12, 24, 8),
    );
    await repo.insertRun(run);
    var loaded = (await repo.getRun('run_1'))!;
    expect(loaded.status, EditorialRunStatus.completed);
    expect(loaded.outputCount, 2);
    expect(loaded.itemTrace, hasLength(2));
    expect(
      EditorialRepository.tracedArticleIds(loaded),
      containsAll(['a1', 'a2', 'a3']),
    );
    expect(EditorialRepository.traceJson(loaded), contains('条目一'));

    await repo.attachReport('run_1', 42);
    loaded = (await repo.getRun('run_1'))!;
    expect(loaded.reportId, 42);

    // 更新状态与拒绝信息
    await repo.updateRun(
      loaded.copyWith(
        status: EditorialRunStatus.rejected,
        error: '模型输出被拒绝',
        rejectedCount: 2,
      ),
    );
    expect((await repo.getRun('run_1'))!.status, EditorialRunStatus.rejected);

    await repo.insertRun(
      run.copyWith(
        status: EditorialRunStatus.failed,
        error: '无可用原始文章',
        finishedAt: DateTime.utc(2026, 12, 25),
      ),
    );
    // copyWith 保留 runId，上面覆盖了同一行；改插一条新 run 验证 list 排序与过滤
    final run2 = EditorialRun(
      runId: 'run_2',
      subscriptionId: 'sub1',
      templateId: EditorialTemplate.customTemplateId,
      status: EditorialRunStatus.failed,
      createdAt: DateTime.utc(2026, 12, 25, 1),
      error: '无可用原始文章',
    );
    await repo.insertRun(run2);
    final list = await repo.listRuns(subscriptionId: 'sub1');
    expect(list.first.runId, 'run_2');
    expect(await repo.listRuns(subscriptionId: 'other'), isEmpty);
  });
}

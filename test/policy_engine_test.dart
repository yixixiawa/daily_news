import 'package:daily_news/models/collection_policy.dart';
import 'package:daily_news/services/collectors/collector_interface.dart';
import 'package:daily_news/services/policies/collection_policy_engine.dart';
import 'package:daily_news/services/policies/content_filter.dart';
import 'package:daily_news/services/policies/natural_language_policy_parser.dart';
import 'package:daily_news/services/repositories/policy_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/migration_test_db.dart';

FilterSubject subject({
  String title = 'Agent 框架发布新版本',
  String content = '本次更新重点增强了 MCP 工具调用能力，并修复若干问题。',
  String url = 'https://dev.example.com/releases/agent-2',
  DateTime? publishedAt,
  String contentType = 'release',
  String? language = 'zh',
}) => FilterSubject(
  title: title,
  content: content,
  summary: '',
  url: url,
  publishedAt: publishedAt ?? DateTime.now().toUtc(),
  fetchedAt: DateTime.now().toUtc(),
  contentType: contentType,
  language: language,
);

CollectedArticle collected({
  String title = 'Agent 框架发布新版本',
  String content = '本次更新重点增强了 MCP 工具调用能力，并修复若干问题。',
  String url = 'https://dev.example.com/releases/agent-2',
  DateTime? publishedAt,
}) => CollectedArticle(
  originalUrl: url,
  canonicalUrl: url,
  title: title,
  content: content,
  summary: '',
  fetchedAt: DateTime.now().toUtc(),
  publishedAt: publishedAt ?? DateTime.now().toUtc(),
  contentType: 'release',
  language: 'zh',
);

void main() {
  setUpAll(initTestFfi);

  test('关键词 AND / OR / NOT、正则与内容类型筛选', () {
    final base = CollectionPolicy(
      subscriptionId: 'sub1',
      includeKeywords: ['Agent', 'MCP'],
      keywordMode: KeywordMode.and,
    );
    expect(ContentFilter.evaluate(subject(), base).allowed, isTrue);
    expect(
      ContentFilter.evaluate(
        subject(
          title: '新版本更新',
          content: '仅提到 MCP，暂无其他内容',
          url: 'https://dev.example.com/releases/v2',
        ),
        base,
      ).allowed,
      isFalse,
    );
    expect(
      ContentFilter.evaluate(
        subject(),
        base.copyWith(keywordMode: KeywordMode.or),
      ).allowed,
      isTrue,
    );
    expect(
      ContentFilter.evaluate(
        subject(),
        base.copyWith(excludeKeywords: ['MCP']),
      ).reason,
      contains('排除关键词'),
    );
    expect(
      ContentFilter.evaluate(
        subject(),
        base.copyWith(excludePatterns: [r'工具调用']),
      ).allowed,
      isFalse,
    );
    expect(
      ContentFilter.evaluate(
        subject(),
        base.copyWith(includePatterns: [r'example\.com']),
      ).allowed,
      isTrue,
    );
    expect(
      ContentFilter.evaluate(
        subject(),
        base.copyWith(contentTypes: ['news']),
      ).allowed,
      isFalse,
    );
    expect(
      ContentFilter.evaluate(subject(), base.copyWith(language: 'en')).allowed,
      isFalse,
    );
    expect(
      ContentFilter.evaluate(
        subject(title: '普通报道', content: '内容'),
        base.copyWith(minRelevance: 0.8),
      ).allowed,
      isFalse,
    );
    expect(
      ContentFilter.classifyContentType('https://a.example/issues/42', 'bug'),
      'issue',
    );
    expect(
      ContentFilter.classifyContentType('https://a.example/docs/x', '文档'),
      'docs',
    );
  });

  test('时间窗口与自定义范围按发布时间生效', () {
    final now = DateTime.utc(2026, 12, 23, 12);
    final recent = subject(publishedAt: now.subtract(const Duration(hours: 3)));
    final old = subject(publishedAt: now.subtract(const Duration(hours: 30)));
    final policy = CollectionPolicy(
      subscriptionId: 'sub1',
      timeWindowHours: 24,
    );
    expect(ContentFilter.evaluate(recent, policy, now: now).allowed, isTrue);
    expect(ContentFilter.evaluate(old, policy, now: now).allowed, isFalse);
    expect(
      ContentFilter.evaluate(
        recent,
        policy.copyWith(
          timeWindowHours: null,
          customSince: DateTime.utc(2026, 12, 24),
        ),
        now: now,
      ).allowed,
      isFalse,
    );
  });

  test('规则引擎按入口 > 来源 > 订阅优先级选择唯一规则', () async {
    final db = await openMigratedTestDb();
    await db.insert('subscription_profiles', {
      'subscription_id': 'sub1',
      'name': '订阅',
      'created_at': '2026-12-23T00:00:00Z',
      'updated_at': '2026-12-23T00:00:00Z',
    });
    await db.insert('source_registry', {
      'source_id': 'src1',
      'name': '来源',
      'base_domain': 'a.example',
      'source_type': 'rss',
      'created_at': '2026-12-23T00:00:00Z',
      'updated_at': '2026-12-23T00:00:00Z',
    });
    await db.insert('source_endpoints', {
      'endpoint_id': 'ep1',
      'source_id': 'src1',
      'endpoint_url': 'https://a.example/feed',
      'endpoint_type': 'rss',
      'parser_type': 'feed',
      'enabled': 1,
    });
    final repo = PolicyRepository(db);
    await repo.create(
      CollectionPolicy(
        subscriptionId: 'sub1',
        excludeKeywords: ['MCP'],
        priority: 10,
      ),
    );
    await repo.create(
      CollectionPolicy(
        subscriptionId: 'sub1',
        sourceId: 'src1',
        includeKeywords: ['MCP'],
      ),
    );
    final engine = CollectionPolicyEngine(repo);
    final resolved = await engine.resolve(
      subscriptionId: 'sub1',
      sourceId: 'src1',
      endpointId: 'ep1',
    );
    expect(resolved?.sourceId, 'src1');
    expect(resolved?.includeKeywords, ['MCP']);

    final result = await engine.filter(
      [collected(), collected(title: '无关内容', content: '没有关键字')],
      subscriptionId: 'sub1',
      sourceId: 'src1',
      endpointId: 'ep1',
    );
    expect(result.accepted, hasLength(1));
    expect(result.rejected, hasLength(1));
    await db.close();
  });

  test('自然语言规则生成草稿，不修改预算且需人工确认', () {
    final draft = NaturalLanguagePolicyParser.parse(
      '获取最近24小时内有关Agent开发的内容。重点关注MCP、工具调用、框架更新。排除营销软文和普通行业宣传。',
      subscriptionId: 'sub1',
    );
    expect(draft.policy.timeWindowHours, 24);
    expect(draft.policy.includeKeywords, containsAll(['MCP', '工具调用', '框架更新']));
    expect(draft.policy.excludeKeywords, containsAll(['营销软文', '普通行业宣传']));
    expect(draft.notes.join(' '), contains('草稿'));
    expect(() => draft.policy.validate(), returnsNormally);

    final invalid = NaturalLanguagePolicyParser.parse(
      '随便看看',
      subscriptionId: 'sub1',
    );
    expect(invalid.policy.includeKeywords, isEmpty);
    expect(invalid.notes.join(' '), contains('未能识别'));
  });

  test('非法正则与时间窗口在保存前被拒绝', () {
    expect(
      () => CollectionPolicy(
        subscriptionId: 'sub1',
        includePatterns: ['[unclosed'],
      ).validate(),
      throwsA(isA<FormatException>()),
    );
    expect(
      () => CollectionPolicy(
        subscriptionId: 'sub1',
        timeWindowHours: 0,
      ).validate(),
      throwsA(isA<FormatException>()),
    );
  });
}

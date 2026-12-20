// 历史保留策略单测：验证「用户自定义保留天数」的清理行为。
//
// 覆盖：按天数清理、收藏豁免、永久保留(0)、自定义天数边界，
// 以及带外键子记录（评分/反馈）的日报能被正常清理而不触发约束错误。
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:daily_news/models/daily_report.dart';
import 'package:daily_news/models/user_feedback.dart';
import 'package:daily_news/services/database_service.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    DatabaseService.useIsolatedDatabase('test_retention_v2.db');
  });

  tearDown(() async {
    await DatabaseService.instance.resetDatabase();
  });

  /// 插入一条 created_at 为 [daysAgo] 天前的日报，返回自增 id
  Future<int> insertReportAgo(
    String date, {
    required int daysAgo,
    bool favorite = false,
  }) async {
    final db = DatabaseService.instance;
    return db.insertReport(DailyReport(
      reportDate: date,
      title: '$date 日报',
      summary: '摘要',
      content: '正文内容',
      keywords: const ['半导体'],
      isFavorite: favorite,
      createdAt: DateTime.now().subtract(Duration(days: daysAgo)),
    ));
  }

  test('按保留天数清理过期日报，保留期内的不受影响', () async {
    final db = DatabaseService.instance;
    await insertReportAgo('2026-06-01', daysAgo: 100); // 过期
    await insertReportAgo('2026-06-02', daysAgo: 40); // 过期
    await insertReportAgo('2026-08-20', daysAgo: 3); // 保留期内

    final purged = await db.purgeExpiredRecords(retentionDays: 30);

    expect(purged, 2, reason: '超出 30 天的两条应被清理');
    expect(await db.countReports(), 1);
    expect((await db.getReportByDate('2026-08-20')), isNotNull);
    expect((await db.getReportByDate('2026-06-01')), isNull);
  });

  test('收藏的日报在任何保留策略下都不会被清理', () async {
    final db = DatabaseService.instance;
    await insertReportAgo('2026-01-01', daysAgo: 800, favorite: true);
    await insertReportAgo('2026-06-01', daysAgo: 100);

    final purged = await db.purgeExpiredRecords(retentionDays: 30);

    expect(purged, 1, reason: '仅未收藏的过期日报被清理');
    final kept = await db.getReportByDate('2026-01-01');
    expect(kept, isNotNull);
    expect(kept!.isFavorite, isTrue);
  });

  test('设为永久保留（0）时不做任何清理', () async {
    final db = DatabaseService.instance;
    await insertReportAgo('2024-01-01', daysAgo: 1500);
    await insertReportAgo('2026-06-01', daysAgo: 100);

    final purged = await db.purgeExpiredRecords(retentionDays: 0);

    expect(purged, 0);
    expect(await db.countReports(), 2);
  });

  test('自定义天数边界：7 天保留只清理 7 天之前的', () async {
    final db = DatabaseService.instance;
    await insertReportAgo('2026-08-25', daysAgo: 10); // 过期
    await insertReportAgo('2026-08-30', daysAgo: 6); // 保留
    await insertReportAgo('2026-08-31', daysAgo: 1); // 保留

    final purged = await db.purgeExpiredRecords(retentionDays: 7);

    expect(purged, 1);
    expect(await db.countReports(), 2);
  });

  test('保留策略同时清理对应日期的生成缓存', () async {
    final db = DatabaseService.instance;
    final today = DateTime.now();
    String fmt(DateTime d) =>
        '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

    // 60 天前的缓存 → 超期；今天的缓存 → 保留
    await db.putCachedReport(
      'old-key',
      DailyReport(
        reportDate: fmt(today.subtract(const Duration(days: 60))),
        title: '过期缓存',
        summary: 's',
        content: 'c',
      ),
      'm',
    );
    await db.putCachedReport(
      'new-key',
      DailyReport(
        reportDate: fmt(today),
        title: '近期缓存',
        summary: 's',
        content: 'c',
      ),
      'm',
    );
    expect(await db.getCacheCount(), 2);

    // 永久保留时不清理缓存
    expect(await db.purgeExpiredCache(retentionDays: 0), 0);
    expect(await db.getCacheCount(), 2);

    // 保留 30 天：仅清掉 60 天前那条
    expect(await db.purgeExpiredCache(retentionDays: 30), 1);
    expect(await db.getCacheCount(), 1);
    expect(await db.getCachedReport('new-key'), isNotNull);
    expect(await db.getCachedReport('old-key'), isNull);
  });

  test('存储统计返回各表条数与估算占用', () async {
    final db = DatabaseService.instance;
    final empty = await db.getStorageStats();
    expect(empty.reports, 0);
    expect(empty.cache, 0);

    final id = await insertReportAgo('2026-09-01', daysAgo: 1);
    await db.insertFeedback(UserFeedback(
      reportId: id,
      keyword: '半导体',
      feedbackType: FeedbackType.more,
    ));

    final stats = await db.getStorageStats();
    expect(stats.reports, 1);
    expect(stats.feedback, 1);
    expect(stats.bytes, greaterThan(0));
    // 占用文案应具备可读性（KB / MB）
    expect(stats.sizeText, anyOf(contains('KB'), contains('MB')));
  });

  /// 回归用例：daily_reports 被 user_feedback / report_ratings 外键引用，
  /// 且 App 开启了 `PRAGMA foreign_keys = ON`。若先删父表再删子表，
  /// SQLite 会抛 FOREIGN KEY constraint failed，导致清理（乃至启动流程）异常。
  test('过期日报带有评分/反馈等外键子记录时，清理不报错且父表被删除', () async {
    final db = DatabaseService.instance;
    final oldId = await insertReportAgo('2026-05-01', daysAgo: 120);

    // 构造子记录：反馈 + 评分
    await db.insertFeedback(UserFeedback(
      reportId: oldId,
      keyword: '半导体',
      feedbackType: FeedbackType.like,
    ));
    await db.insertRating(oldId, 5);
    expect(await db.getRatingForReport(oldId), 5);

    // 关键断言：此处不得抛 FOREIGN KEY constraint failed
    final purged = await db.purgeExpiredRecords(retentionDays: 30);

    expect(purged, 1);
    expect(await db.countReports(), 0);
    // 子记录随父记录一并清理，不残留孤儿数据
    expect(await db.getRatingForReport(oldId), isNull);
  });
}

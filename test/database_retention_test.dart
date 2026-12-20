// 历史保留策略单测：验证自定义保留天数下的过期清理行为。
//
// 覆盖点：
// - 0（永久保留）不清理任何记录
// - 按自定义天数清理：超期删除、未超期保留、收藏豁免
// - 未显式传参时回退到默认 30 天
// - countReports 统计准确
// - 保留天数的归一化与展示文案
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:daily_news/models/daily_report.dart';
import 'package:daily_news/services/database_service.dart';
import 'package:daily_news/services/preferences_service.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    DatabaseService.useIsolatedDatabase('test_db_retention.db');
  });

  tearDown(() async {
    await DatabaseService.instance.resetDatabase();
  });

  DailyReport reportOn(
    String date, {
    required int daysAgo,
    bool favorite = false,
  }) =>
      DailyReport(
        reportDate: date,
        title: '日报 $date',
        summary: '摘要',
        content: '正文',
        isFavorite: favorite,
        createdAt: DateTime.now().subtract(Duration(days: daysAgo)),
      );

  test('设为永久保留（0 天）时不清理任何记录', () async {
    final db = DatabaseService.instance;
    await db.insertReport(reportOn('2026-01-01', daysAgo: 400));
    await db.insertReport(reportOn('2026-08-01', daysAgo: 100));

    expect(await db.countReports(), 2);
    // 0 表示永久保留
    expect(await db.purgeExpiredRecords(retentionDays: 0), 0);
    expect(await db.countReports(), 2);
  });

  test('按自定义天数清理：超期删除、未超期保留、收藏豁免', () async {
    final db = DatabaseService.instance;
    await db.insertReport(reportOn('2026-08-20', daysAgo: 10)); // 超 7 天
    await db.insertReport(reportOn('2026-09-01', daysAgo: 2)); // 未超
    await db.insertReport(
      reportOn('2026-03-01', daysAgo: 150, favorite: true),
    ); // 超期但已收藏

    // 保留 7 天：仅删除第一条（未收藏且超期）
    expect(await db.purgeExpiredRecords(retentionDays: 7), 1);
    expect(await db.countReports(), 2);

    final remain = await db.getReportHistory();
    final dates = remain.map((r) => r.reportDate).toSet();
    expect(dates, contains('2026-09-01'));
    expect(dates, contains('2026-03-01')); // 收藏豁免
    expect(dates, isNot(contains('2026-08-20')));

    // 放大保留期后，原本保留的记录依然不会被误删
    expect(await db.purgeExpiredRecords(retentionDays: 365), 0);
    expect(await db.countReports(), 2);
  });

  test('未传保留天数时回退到默认 30 天', () async {
    final db = DatabaseService.instance;
    await db.insertReport(reportOn('2026-07-01', daysAgo: 31));
    await db.insertReport(reportOn('2026-08-10', daysAgo: 29));

    expect(await db.purgeExpiredRecords(), 1);
    final remain = await db.getReportHistory();
    expect(remain.single.reportDate, '2026-08-10');
  });

  test('countReports 反映真实条数', () async {
    final db = DatabaseService.instance;
    expect(await db.countReports(), 0);
    for (var i = 0; i < 3; i++) {
      await db.insertReport(reportOn('2026-09-0$i', daysAgo: i));
    }
    expect(await db.countReports(), 3);
  });

  test('保留天数归一化：0 保留原义，其余 clamp 到 1~3650', () {
    expect(PreferencesService.normalizeRetentionDays(0), 0);
    expect(PreferencesService.normalizeRetentionDays(30), 30);
    expect(PreferencesService.normalizeRetentionDays(-5), 1);
    expect(PreferencesService.normalizeRetentionDays(99999), 3650);
  });

  test('保留天数展示文案', () {
    expect(formatRetentionDays(0), '永久保留');
    expect(formatRetentionDays(7), '7 天');
    expect(formatRetentionDays(365), '365 天');
  });
}

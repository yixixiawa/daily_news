// 数据库智能缓存单测：验证 report_response_cache 表的写入/命中/未命中/覆盖/清除。
//
// 桌面/CI 环境下通过 sqflite_common_ffi 直接驱动真实 SQLite，
// 可真实验证缓存读写逻辑（与移动端 SQL 一致）。
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:daily_news/services/database_service.dart';
import 'package:daily_news/models/daily_report.dart';

void main() {
  setUpAll(() {
    // 用 FFI 后端替换默认（移动端）实现，可在桌面直接跑真实 SQLite
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    DatabaseService.useIsolatedDatabase('test_cache.db');
  });

  // 每个用例后重置数据库，保证彼此隔离
  tearDown(() async {
    await DatabaseService.instance.resetDatabase();
  });

  test('缓存写入后可命中，不同 key 未命中，清除后为空', () async {
    final db = DatabaseService.instance;
    final report = DailyReport(
      reportDate: '2026-09-10',
      title: '测试日报',
      summary: '摘要',
      content: '正文',
      keywords: ['a', 'b'],
    );

    expect(await db.getCachedReport('k1'), isNull);

    await db.putCachedReport('k1', report, 'deepseek');
    final got = await db.getCachedReport('k1');
    expect(got, isNotNull);
    expect(got!.title, '测试日报');
    expect(got.keywords, ['a', 'b']);
    expect(got.sources, isEmpty);

    expect(await db.getCacheCount(), 1);
    // 不同 key 视为不同输入，未命中
    expect(await db.getCachedReport('other'), isNull);

    await db.clearReportCache();
    expect(await db.getCacheCount(), 0);
    expect(await db.getCachedReport('k1'), isNull);
  });

  test('缓存写覆盖（同一 key 二次写入不新增条目）', () async {
    final db = DatabaseService.instance;
    await db.putCachedReport(
      'k2',
      DailyReport(reportDate: '2026-09-11', title: '旧', summary: 's', content: 'c'),
      'm',
    );
    await db.putCachedReport(
      'k2',
      DailyReport(reportDate: '2026-09-11', title: '新', summary: 's', content: 'c'),
      'm',
    );
    final got = await db.getCachedReport('k2');
    expect(got!.title, '新');
    expect(await db.getCacheCount(), 1); // 覆盖而非新增
  });
}

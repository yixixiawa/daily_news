// 数据库历史搜索单测：验证 FTS5 trigram 全文检索 + LIKE 兜底两条路径。
//
// 桌面/CI 环境下通过 sqflite_common_ffi 直接驱动真实 SQLite，
// 可真实验证 FTS5（trigram 分词，兼容中文子串匹配）是否生效；
// 若当前 SQLite 未编译 FTS5，searchReports 会自动回退 LIKE，断言同样成立。
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:daily_news/services/database_service.dart';
import 'package:daily_news/models/daily_report.dart';

void main() {
  setUpAll(() {
    // 用 FFI 后端替换默认（移动端）实现，可在桌面直接跑真实 SQLite
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    // 各测试文件并发执行，使用独立库文件避免互相干扰
    DatabaseService.useIsolatedDatabase('test_search.db');
  });

  // 每个用例后重置数据库，保证 FTS 索引在干净库上重建，彼此隔离
  tearDown(() async {
    await DatabaseService.instance.resetDatabase();
  });

  test('FTS5 trigram 命中中文子串与关键词字段', () async {
    final db = DatabaseService.instance;
    // 数据库是惰性打开的，而 FTS5 探测在建库时执行，故先显式触发初始化
    await db.database;
    // 本机 FFI 自带 SQLite 应支持 FTS5（trigram），建表即启用
    expect(db.isFtsEnabled, isTrue,
        reason: 'sqflite_common_ffi 自带的 SQLite 应启用 FTS5');

    await db.insertReport(DailyReport(
      reportDate: '2026-09-01',
      title: '芯片行业动态',
      summary: '半导体需求回暖',
      content: 'AI 芯片设计迎来突破，先进制程产能紧张。',
      keywords: ['芯片', '半导体'],
    ));
    await db.insertReport(DailyReport(
      reportDate: '2026-09-02',
      title: '世界杯足球新闻',
      summary: '小组赛精彩纷呈',
      content: '今晚的比赛十分激烈。',
      keywords: ['体育', '足球'],
    ));

    // 标题命中
    final byTitle = await db.searchReports('芯片');
    expect(byTitle.length, 1);
    expect(byTitle.first.title, contains('芯片'));

    // trigram 子串匹配：正文中的 "芯片设计" 片段
    final bySubstr = await db.searchReports('芯片设计');
    expect(bySubstr.length, 1);
    expect(bySubstr.first.title, contains('芯片'));

    // 关键词字段命中
    final byKeyword = await db.searchReports('半导体');
    expect(byKeyword.length, 1);
  });

  test('LIKE 兜底：<3 字符的短查询仍命中', () async {
    final db = DatabaseService.instance;
    await db.insertReport(DailyReport(
      reportDate: '2026-09-03',
      title: '量子计算进展',
      summary: '量子比特数创新高',
      content: '超导量子计算路线获得突破。',
      keywords: ['量子'],
    ));
    // 2 字符查询低于 trigram 最小长度，searchReports 自动走 LIKE
    final r = await db.searchReports('量子');
    expect(r.length, 1);
    expect(r.first.title, contains('量子'));
  });

  test('空查询返回完整历史列表', () async {
    final db = DatabaseService.instance;
    await db.insertReport(DailyReport(
      reportDate: '2026-09-04',
      title: '示例日报',
      summary: '摘要',
      content: '正文内容',
      keywords: ['示例'],
    ));
    final r = await db.searchReports('');
    expect(r, isNotEmpty);
  });
}

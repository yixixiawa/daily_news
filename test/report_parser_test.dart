import 'package:daily_news/models/daily_report.dart';
import 'package:daily_news/services/report_parser.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  DailyReport reportWith(String content, {List<String> keywords = const []}) =>
      DailyReport(
        reportDate: '2026-09-07',
        title: '今日早报',
        content: content,
        summary: '摘要',
        keywords: keywords,
      );

  group('ReportParser 结构化解析', () {
    test('按 ## 小节 + 列表符号切分为新闻条目', () {
      final items = ReportParser.parse(reportWith(
        '## 科技\n'
        '- **OpenAI 发布新模型**：推理速度明显提升。\n'
        '- **芯片出口新规**：相关部门发布通知。\n'
        '\n'
        '## 财经\n'
        '- **A 股震荡上行**：成交额放大。\n',
      ));

      expect(items.length, 3);
      expect(items[0].category, '科技');
      expect(items[1].category, '科技');
      expect(items[2].category, '财经');
      expect(items[0].title, 'OpenAI 发布新模型');
      // 序号连续，供卡片展示「第 n 条」
      expect(items.map((e) => e.index).toList(), [0, 1, 2]);
    });

    test('没有小节标题时统一归入「今日要闻」', () {
      final items = ReportParser.parse(reportWith(
        '- 第一条内容。\n- 第二条内容。\n',
      ));
      expect(items.length, 2);
      expect(items.every((e) => e.category == '今日要闻'), isTrue);
    });

    test('无列表符号时按空行分段', () {
      final items = ReportParser.parse(reportWith(
        '第一段独立成条的内容。\n\n第二段独立成条的内容。\n',
      ));
      expect(items.length, 2);
      expect(items[0].summary, contains('第一段'));
    });

    test('提取加粗标题与来源链接', () {
      final items = ReportParser.parse(reportWith(
        '## 要闻\n'
        '- **某地发生地震**：暂无人员伤亡报告，详见 https://news.example.com/2026/09/07/quake 。\n',
      ));
      expect(items.single.title, '某地发生地震');
      expect(items.single.hasUrl, isTrue);
      expect(items.single.url, startsWith('https://news.example.com'));
    });

    test('命中的关注关键词会挂在条目上', () {
      final items = ReportParser.parse(
        reportWith(
          '## 科技\n- **芯片新规**：芯片行业受影响。\n',
          keywords: ['芯片', '新能源'],
        ),
      );
      expect(items.single.keywords, ['芯片']);
    });

    test('空正文返回空列表（调用方自行兜底）', () {
      expect(ReportParser.parse(reportWith('')), isEmpty);
      expect(ReportParser.parse(reportWith('   \n\n ')), isEmpty);
    });

    test('摘要长度受控，适合精简模式单行展示', () {
      final long = '很长的内容' * 30; // 150 字
      final items = ReportParser.parse(reportWith('## 科技\n- **标题**：$long\n'));
      expect(items.single.summary.length, lessThanOrEqualTo(101));
    });

    test('标题与摘要不重复（修复"内容和标题一字不差"）', () {
      final items = ReportParser.parse(reportWith(
        '## 科技\n'
        '- **国产大模型开源**：该模型在多项中文基准上取得领先，'
        '并已开放权重供研究使用（来源：people.com.cn）。\n',
      ));
      final item = items.single;
      expect(item.title, '国产大模型开源');
      expect(item.summary, isNot(item.title));
      expect(item.hasDistinctSummary, isTrue);
      // 摘要不应再把标题复读一遍
      expect(item.summary, isNot(contains('国产大模型开源')));
      expect(item.summary, contains('中文基准'));
    });

    test('无加粗时标题取短语、摘要取完整内容', () {
      final items = ReportParser.parse(reportWith(
        '## 财经\n- 央行宣布下调存款准备金率，释放长期资金约五千亿元。\n',
      ));
      final item = items.single;
      expect(item.title, '央行宣布下调存款准备金率');
      expect(item.title.endsWith('。'), isFalse);
      expect(item.summary, contains('释放长期资金'));
      expect(item.hasDistinctSummary, isTrue);
    });

    test('条目只有一句话时不会产生重复摘要', () {
      final items = ReportParser.parse(reportWith('## 科技\n- 就是一个短句\n'));
      // 标题与摘要同源，应标记"无独立摘要"，由 UI 决定只展示标题
      expect(items.single.hasDistinctSummary, isFalse);
    });

    test('来源归属：正文显式标注「来源：域名」', () {
      final items = ReportParser.parse(reportWith(
        '## 科技\n- **量子计算突破**：研究团队实现了新的纠错方案（来源：nature.com）。\n',
      ));
      expect(items.single.sourceHost, 'nature.com');
      expect(items.single.hasSource, isTrue);
      expect(items.single.sourceDisplay, 'nature.com');
    });

    test('来源归属：条目自带链接时取链接域名', () {
      final items = ReportParser.parse(reportWith(
        '## 科技\n- **芯片新规**：详见 https://www.reuters.com/tech/chip 。\n',
      ));
      expect(items.single.sourceHost, 'www.reuters.com');
    });

    test('来源归属：正文无标注时按序对应日报 sources', () {
      final r = DailyReport(
        reportDate: '2026-09-07',
        title: '今日早报',
        content: '## 科技\n- **第一条**：内容甲。\n- **第二条**：内容乙。\n',
        summary: '摘要',
        sources: ['https://news.sina.com.cn/a', 'https://news.qq.com/b'],
      );
      final items = ReportParser.parse(r);
      expect(items[0].sourceHost, 'news.sina.com.cn');
      expect(items[1].sourceHost, 'news.qq.com');
    });

    test('来源归属：媒体名出现在条目中时优先匹配', () {
      final r = DailyReport(
        reportDate: '2026-09-07',
        title: '今日早报',
        content: '## 财经\n- **市场观察**：据财新报道，市场情绪回暖。\n',
        summary: '摘要',
        sources: ['https://caixin.com/x', '财新'],
      );
      expect(ReportParser.parse(r).single.sourceLabel, '财新');
    });

    test('id 稳定且可按 id 回查（详情页路由依赖）', () {
      final content = '## 科技\n- **稳定标题**：内容。\n';
      final a = ReportParser.parse(reportWith(content));
      final b = ReportParser.parse(reportWith(content));
      expect(a.single.id, b.single.id);
      expect(ReportParser.findById(a, a.single.id), isNotNull);
      expect(ReportParser.findById(a, 'not-exist'), isNull);
    });
  });

  group('ReportParser.stripMarkdown', () {
    test('去除链接/加粗/引用/列表符号等标记', () {
      expect(
        ReportParser.stripMarkdown(
            '- **加粗** 与 [链接](https://a.com) 和 `code`\n> 引用行'),
        '加粗 与 链接 和 code\n引用行',
      );
    });

    test('去除图片语法', () {
      expect(ReportParser.stripMarkdown('![图](a.png)正文'), '正文');
    });
  });
}

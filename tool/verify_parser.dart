// ignore_for_file: avoid_print
// 临时验证脚本：当 flutter test 的 flutter_tester 在本机无法启动时，
// 用纯 Dart（dart run）直接验证 ReportParser 的解析行为。
// 逻辑与 test/report_parser_test.dart 保持一致。
import 'package:daily_news/models/daily_report.dart';
import 'package:daily_news/services/report_parser.dart';

int _pass = 0;
int _fail = 0;

void check(bool ok, String desc, [String detail = '']) {
  if (ok) {
    _pass++;
    print('  ✔ $desc');
  } else {
    _fail++;
    print('  ✖ $desc ${detail.isEmpty ? '' : '→ $detail'}');
  }
}

DailyReport rep(String content,
        {List<String> keywords = const [], List<String> sources = const []}) =>
    DailyReport(
      reportDate: '2026-09-07',
      title: '今日早报',
      content: content,
      summary: '摘要',
      keywords: keywords,
      sources: sources,
    );

void main() {
  print('== 结构化切分 ==');
  final items = ReportParser.parse(rep(
    '## 科技\n'
    '- **OpenAI 发布新模型**：推理速度明显提升。\n'
    '- **芯片出口新规**：相关部门发布通知。\n'
    '\n'
    '## 财经\n'
    '- **A 股震荡上行**：成交额放大。\n',
  ));
  check(items.length == 3, '切分为 3 条', '实际 ${items.length}');
  check(items[0].category == '科技' && items[2].category == '财经', '分类正确');
  check(items[0].title == 'OpenAI 发布新模型', '加粗标题', items[0].title);
  check(items.map((e) => e.index).toList().toString() == '[0, 1, 2]', '序号连续');

  print('== 标题与摘要不重复 ==');
  final one = ReportParser.parse(rep(
    '## 科技\n- **国产大模型开源**：该模型在多项中文基准上取得领先，'
    '并已开放权重供研究使用（来源：people.com.cn）。\n',
  )).single;
  check(one.title == '国产大模型开源', '标题取自加粗', one.title);
  check(one.hasDistinctSummary, '存在独立摘要');
  check(!one.summary.contains('国产大模型开源'), '摘要不复读标题', one.summary);
  check(one.summary.contains('中文基准'), '摘要含具体内容', one.summary);

  final plain = ReportParser.parse(
      rep('## 财经\n- 央行宣布下调存款准备金率，释放长期资金约五千亿元。\n')).single;
  check(plain.title == '央行宣布下调存款准备金率', '无加粗时标题为短语', plain.title);
  check(!plain.title.endsWith('。'), '标题不带句号', plain.title);
  check(plain.summary.contains('释放长期资金'), '摘要为完整内容', plain.summary);

  final short = ReportParser.parse(rep('## 科技\n- 就是一个短句\n')).single;
  check(!short.hasDistinctSummary, '单句条目标记为无独立摘要',
      '${short.title} / ${short.summary}');

  print('== 来源归属 ==');
  final s1 = ReportParser.parse(rep(
    '## 科技\n- **量子计算突破**：研究团队实现了新的纠错方案（来源：nature.com）。\n',
  )).single;
  check(s1.sourceHost == 'nature.com', '正文标注来源', '${s1.sourceHost}');

  final s2 = ReportParser.parse(rep(
    '## 科技\n- **芯片新规**：详见 https://www.reuters.com/tech/chip 。\n',
  )).single;
  check(s2.sourceHost == 'www.reuters.com', '条目链接域名', '${s2.sourceHost}');

  final s3 = ReportParser.parse(rep(
    '## 科技\n- **第一条**：内容甲。\n- **第二条**：内容乙。\n',
    sources: ['https://news.sina.com.cn/a', 'https://news.qq.com/b'],
  ));
  check(s3[0].sourceHost == 'news.sina.com.cn' && s3[1].sourceHost == 'news.qq.com',
      '按序对应日报 sources', '${s3[0].sourceHost} / ${s3[1].sourceHost}');

  final s4 = ReportParser.parse(rep(
    '## 财经\n- **市场观察**：据财新报道，市场情绪回暖。\n',
    sources: ['https://caixin.com/x', '财新'],
  )).single;
  check(s4.sourceLabel == '财新', '媒体名匹配', '${s4.sourceLabel}');

  print('== 兜底与清洗 ==');
  check(ReportParser.parse(rep('')).isEmpty, '空正文返回空');
  check(
      ReportParser.stripMarkdown(
              '- **加粗** 与 [链接](https://a.com) 和 `code`\n> 引用行') ==
          '加粗 与 链接 和 code\n引用行',
      'stripMarkdown 清洗',
      ReportParser.stripMarkdown('- **加粗** 与 [链接](https://a.com) 和 `code`\n> 引用行'));

  final long = ReportParser.parse(rep('## 科技\n- **标题**：${'很长的内容' * 30}\n')).single;
  check(long.summary.length <= 101, '摘要长度受控', '${long.summary.length}');

  print('');
  print('验证结果：通过 $_pass，失败 $_fail');
  if (_fail > 0) throw StateError('存在失败用例');
}

import 'package:daily_news/services/ai_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('无密钥时立即给出明确错误，不再有逐关键词模拟检索延迟', () async {
    final stopwatch = Stopwatch()..start();
    final steps = await AiService.instance
        .generateDailyReportStream(
          keywords: ['AI', '安全', '开源', '芯片', '航天'],
          forceRefresh: true,
        )
        .toList();
    stopwatch.stop();

    expect(steps.last.isError, isTrue);
    expect(steps.last.errorMessage, contains('第三方 API Key'));
    expect(steps.map((s) => s.stage), isNot(contains('正在检索')));
    // 旧实现按 5 个关键词各等待 280ms（>=1400ms）
    expect(stopwatch.elapsedMilliseconds, lessThan(1000));
  });
}

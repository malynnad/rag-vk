import 'package:rag_kb/rag/models.dart';
import 'package:rag_kb/rag/pricing.dart';
import 'package:test/test.dart';

/// US-25：价格档位、未知模型不编价格、token/费用格式化。
void main() {
  test('按模型名识别 flash / pro 档位', () {
    expect(priceFor('deepseek-flash')?.inputPerM, 1);
    expect(priceFor('deepseek-flash')?.outputPerM, 4);
    expect(priceFor('DeepSeek-V4-Pro')?.inputPerM, 4.5);
    expect(priceFor('DeepSeek-V4-Pro')?.outputPerM, 13.5);
    expect(priceFor('unknown-model'), isNull);
  });

  test('estimateCost 按输入/输出分别计价；未知模型返回 null', () {
    const usage = TokenUsage(promptTokens: 1_000_000, completionTokens: 1_000_000);
    expect(estimateCost('deepseek-flash', usage), closeTo(5.0, 1e-9));
    expect(estimateCost('deepseek-v4-pro', usage), closeTo(18.0, 1e-9));
    expect(estimateCost('mystery', usage), isNull);

    const small = TokenUsage(promptTokens: 120, completionTokens: 30);
    expect(estimateCost('deepseek-flash', small), closeTo(0.00024, 1e-12));
  });

  test('formatTokens：千位缩写', () {
    expect(formatTokens(0), '0');
    expect(formatTokens(999), '999');
    expect(formatTokens(1000), '1.0k');
    expect(formatTokens(1234), '1.2k');
    expect(formatTokens(15000), '15k');
  });

  test('formatCost：小额保留足够精度，空值返回空串', () {
    expect(formatCost(null), '');
    expect(formatCost(0), '¥0');
    expect(formatCost(0.00001), '<¥0.0001');
    expect(formatCost(0.00024), '¥0.0002');
    expect(formatCost(0.1234), '¥0.123');
  });
}

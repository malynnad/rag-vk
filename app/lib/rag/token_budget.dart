import 'models.dart';

/// 上下文容量预算（ADR-0006）：纯函数，可单测。
/// 估算保守按字符数计（上界）：Qwen 分词中文约 1 字/token，
/// 英文实际更省，预算只会高估不会低估，安全。
int estimateTokens(String text) => text.runes.length;

/// 历史轮次（剥离资料后的纯 Q/A）占用。
int historyTokens(List<SessionTurn> history) {
  var n = 0;
  for (final t in history) {
    n += estimateTokens(t.question) + estimateTokens(t.answer);
  }
  return n;
}

/// system 消息（RAG 底线 + 人设）预留。
const int systemReserveTokens = 200;

/// 答案生成预留（流式输出上限的保守估计）。
const int answerHeadroomTokens = 1200;

/// 每张资料卡的预留估计（分块策略 300–500 字/块）。
const int chunkReserveTokens = 500;

/// 安全系数：预计占用超过 contextSize×0.9 即拒绝发起生成。
const double contextSafetyFactor = 0.9;

/// 一轮提问的预计总占用：system + 历史 + 本轮资料 + 问题 + 答案预留。
int projectedUsage({
  required List<SessionTurn> history,
  required String materials,
  required String question,
}) =>
    systemReserveTokens +
    historyTokens(history) +
    estimateTokens(materials) +
    estimateTokens(question) +
    answerHeadroomTokens;

/// 会话预算占用率（UI 指示器用）：历史占用 / 可用历史预算。
/// 0 = 新对话，1 = 历史预算用尽（应开启新对话）。
double sessionUsageEstimate(
  List<SessionTurn> history, {
  int topK = 5,
  int contextSize = 8192,
}) {
  final reserve =
      systemReserveTokens + topK * chunkReserveTokens + answerHeadroomTokens;
  final budget = contextSize * contextSafetyFactor - reserve;
  if (budget <= 0) return 1;
  return (historyTokens(history) / budget).clamp(0.0, 1.0).toDouble();
}
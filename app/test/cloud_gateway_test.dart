import 'package:rag_kb/rag/cloud_gateway.dart';
import 'package:rag_kb/rag/models.dart';
import 'package:test/test.dart';

/// 云端网关的纯函数部分：消息映射、SSE 解析、错误人话（不触网）。
void main() {
  test('消息表映射成 OpenAI 兼容格式', () {
    final api = toApiMessages(const [
      ChatMessage(role: ChatRole.system, content: '你是知识库助手。'),
      ChatMessage(role: ChatRole.user, content: '你好'),
      ChatMessage(role: ChatRole.assistant, content: '你好，请问'),
      ChatMessage(role: ChatRole.user, content: '长城有多长？'),
    ]);
    expect(api.map((m) => m['role']), ['system', 'user', 'assistant', 'user']);
    expect(api.first['content'], '你是知识库助手。');
    expect(api.last['content'], '长城有多长？');
  });

  test('parseSseLine：正常增量、空增量、[DONE]、注释行、坏 JSON', () {
    expect(parseSseLine('data: {"choices":[{"delta":{"content":"你"}}]}'), '你');
    expect(
      parseSseLine('data: {"choices":[{"delta":{"role":"assistant"}}]}'),
      isNull,
      reason: '没有 content 的增量要跳过',
    );
    expect(parseSseLine('data: {"choices":[{"delta":{"content":""}}]}'), isNull);
    expect(parseSseLine('data: [DONE]'), isNull);
    expect(parseSseLine(': keep-alive'), isNull);
    expect(parseSseLine('data: 不是json'), isNull);
    expect(parseSseLine(''), isNull);
  });

  test('parseSseUsage：读取 prompt/completion；全 0 或缺失返回 null', () {
    final usage = parseSseUsage(
      'data: {"choices":[],"usage":{"prompt_tokens":120,"completion_tokens":8}}',
    );
    expect(usage?.promptTokens, 120);
    expect(usage?.completionTokens, 8);
    expect(usage?.totalTokens, 128);
    expect(
      parseSseUsage(
        'data: {"usage":{"prompt_tokens":0,"completion_tokens":0}}',
      ),
      isNull,
    );
    expect(parseSseLine('data: [DONE]'), isNull);
    expect(parseSseUsage('data: [DONE]'), isNull);
    expect(parseSseUsage('data: {"choices":[]}'), isNull);
  });

  test('friendlyCloudError：401/403、402、429 与其它状态截断', () {
    expect(friendlyCloudError(401, '{}'), 'API key 无效或没有权限');
    expect(friendlyCloudError(403, '{}'), 'API key 无效或没有权限');
    expect(friendlyCloudError(402, '{}'), '账户余额不足');
    expect(friendlyCloudError(429, '{}'), '请求太频繁，被限流了');
    final long = 'x' * 500;
    final msg = friendlyCloudError(500, long);
    expect(msg, startsWith('请求失败（HTTP 500）：'));
    expect(msg.length, lessThan(260), reason: '响应体应截断，不透传原始长 JSON');
    expect(msg, endsWith('…'));
  });
}

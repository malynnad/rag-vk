// 云端生成网关（ADR-0009）：OpenAI 兼容 /chat/completions，SSE 流式。
// 只替换生成；嵌入/检索/引用解析仍由本地负责（见 CompositeGateway）。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;

import 'model_gateway.dart';
import 'models.dart';

/// 云端调用失败：message 直接给用户看，不透传原始 JSON。
class CloudApiException implements Exception {
  CloudApiException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 消息表 → OpenAI 兼容格式（纯函数，方便单测）。
List<Map<String, String>> toApiMessages(List<ChatMessage> messages) => [
  for (final m in messages)
    {
      'role': switch (m.role) {
        ChatRole.system => 'system',
        ChatRole.user => 'user',
        ChatRole.assistant => 'assistant',
      },
      'content': m.content,
    },
];

/// 解析一行 SSE：`data: {"choices":[{"delta":{"content":"..."}}]}`。
/// 不是数据行、空增量、`[DONE]`、坏 JSON 都返回 null。
String? parseSseLine(String line) {
  if (!line.startsWith('data:')) return null;
  final payload = line.substring(5).trim();
  if (payload.isEmpty || payload == '[DONE]') return null;
  try {
    final json = jsonDecode(payload) as Map<String, dynamic>;
    final choices = json['choices'] as List<dynamic>?;
    if (choices == null || choices.isEmpty) return null;
    final delta = (choices.first as Map<String, dynamic>)['delta'];
    if (delta is! Map<String, dynamic>) return null;
    final content = delta['content'];
    return content is String && content.isNotEmpty ? content : null;
  } catch (_) {
    return null;
  }
}

/// 解析 SSE 里的 usage（兼容端点通常在最后一个 chunk 带）。
TokenUsage? parseSseUsage(String line) {
  if (!line.startsWith('data:')) return null;
  final payload = line.substring(5).trim();
  if (payload.isEmpty || payload == '[DONE]') return null;
  try {
    final json = jsonDecode(payload) as Map<String, dynamic>;
    final usage = json['usage'];
    if (usage is! Map<String, dynamic>) return null;
    final prompt = (usage['prompt_tokens'] as num?)?.toInt() ?? 0;
    final completion = (usage['completion_tokens'] as num?)?.toInt() ?? 0;
    if (prompt == 0 && completion == 0) return null;
    return TokenUsage(promptTokens: prompt, completionTokens: completion);
  } catch (_) {
    return null;
  }
}

/// HTTP 状态码 → 一句人话（US-27）。其它状态附带截断后的响应体。
String friendlyCloudError(int status, String body) {
  if (status == 401 || status == 403) return 'API key 无效或没有权限';
  if (status == 402) return '账户余额不足';
  if (status == 429) return '请求太频繁，被限流了';
  final trimmed = body.length > 200 ? '${body.substring(0, 200)}…' : body;
  return '请求失败（HTTP $status）：$trimmed';
}

class CloudGateway implements UsageReporting {
  CloudGateway({
    required this.baseUrl,
    required this.apiKey,
    this.model = 'deepseek-flash',
    this.temperature = 0.6,
    this.timeout = const Duration(seconds: 60),
    this.connectTimeout = const Duration(seconds: 20),
    this.pingTimeout = const Duration(seconds: 15),
    HttpClient Function()? clientFactory,
  }) : _clientFactory = clientFactory ?? HttpClient.new;

  final String baseUrl;
  final String apiKey;
  final String model;
  final double temperature;

  /// 生成响应超时（等响应头与流式间隔共用）。
  final Duration timeout;

  /// 建连超时。
  final Duration connectTimeout;

  /// 「测试连接」超时（不发对话、不耗 token）。
  final Duration pingTimeout;
  final HttpClient Function() _clientFactory;

  HttpClient? _client;
  bool _stopped = false;

  /// 最近一次生成的 token 用量（带 include_usage 请求后由服务端返回）。
  @override
  TokenUsage? lastUsage;

  /// 云端模型名，用于费用档位匹配。
  @override
  String get usageModelId => model;

  static String _stripSlash(String base) =>
      base.endsWith('/') ? base.substring(0, base.length - 1) : base;

  Uri get _endpoint => Uri.parse('${_stripSlash(baseUrl)}/chat/completions');

  Stream<String> generate(List<ChatMessage> messages) async* {
    _stopped = false;
    lastUsage = null;
    final client = _client ??= (_clientFactory()
      ..connectionTimeout = connectTimeout);
    try {
      final req = await client.postUrl(_endpoint);
      req.headers.contentType = ContentType.json;
      req.headers.set('Authorization', 'Bearer $apiKey');
      req.headers.set('Accept', 'text/event-stream');
      req.write(
        jsonEncode({
          'model': model,
          'messages': toApiMessages(messages),
          'stream': true,
          // 让服务端在最后一个 chunk 带上 usage（兼容端点支持时）。
          'stream_options': {'include_usage': true},
          'temperature': temperature,
        }),
      );
      final resp = await req.close().timeout(timeout);
      debugPrint('[cloud] model=$model status=${resp.statusCode}');
      if (resp.statusCode != 200) {
        final body = await resp
            .transform(utf8.decoder)
            .join()
            .timeout(const Duration(seconds: 10));
        throw CloudApiException(friendlyCloudError(resp.statusCode, body));
      }

      final lines = resp
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .timeout(timeout);
      await for (final line in lines) {
        if (_stopped) return;
        final usage = parseSseUsage(line);
        if (usage != null) lastUsage = usage;
        final text = parseSseLine(line);
        if (text != null) yield text;
      }
    } on CloudApiException {
      rethrow;
    } on TimeoutException {
      if (!_stopped) {
        throw CloudApiException('连接超时：检查网络，或把 baseURL 换成可用的中转');
      }
    } on SocketException {
      if (!_stopped) throw CloudApiException('连不上服务器：检查网络与 baseURL');
    } on HttpException {
      if (!_stopped) throw CloudApiException('请求中断：换一个 baseURL 再试');
    } finally {
      client.close(force: true);
      _client = null;
    }
  }

  /// 连通性自检：GET /models，不发对话、不消耗 token。
  /// 返回端点声明的模型 id 列表（可能为空）。
  Future<List<String>> ping() async {
    final client = _clientFactory()..connectionTimeout = connectTimeout;
    try {
      final req = await client
          .getUrl(Uri.parse('${_stripSlash(baseUrl)}/models'));
      req.headers.set('Authorization', 'Bearer $apiKey');
      final resp = await req.close().timeout(pingTimeout);
      final body = await resp.transform(utf8.decoder).join().timeout(pingTimeout);
      if (resp.statusCode != 200) {
        throw CloudApiException(friendlyCloudError(resp.statusCode, body));
      }
      final json = jsonDecode(body) as Map<String, dynamic>;
      final data = json['data'] as List<dynamic>? ?? const [];
      return [
        for (final m in data)
          if (m is Map<String, dynamic> && m['id'] is String)
            m['id'] as String,
      ];
    } on CloudApiException {
      rethrow;
    } on TimeoutException {
      throw CloudApiException('连接超时：检查网络，或把 baseURL 换成可用的中转');
    } on SocketException {
      throw CloudApiException('连不上服务器：检查网络与 baseURL');
    } catch (e) {
      throw CloudApiException('返回格式不对：$e');
    } finally {
      client.close(force: true);
    }
  }

  /// 云侧无状态，上下文由客户端消息表决定。
  Future<void> resetSession() async {}

  /// 直接掐 socket：读循环以异常结束，generate 里已按 _stopped 吞掉。
  void stopGeneration() {
    _stopped = true;
    _client?.close(force: true);
    _client = null;
  }

  Future<void> dispose() async {
    stopGeneration();
  }
}

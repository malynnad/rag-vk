import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:rag_kb/rag/cloud_gateway.dart';
import 'package:rag_kb/rag/models.dart';
import 'package:test/test.dart';

/// loopback 假服务器跑真 HTTP/SSE：不出网，验证请求格式、流式、用量、ping、停止。
void main() {
  Future<HttpServer> serve(
    Future<void> Function(HttpRequest req) handler,
  ) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(handler);
    addTearDown(() => server.close(force: true));
    return server;
  }

  test('流式返回按增量吐出，请求带 key/model/stream/include_usage/temperature',
      () async {
    String? seenAuth;
    String? seenPath;
    Map<String, dynamic>? seenBody;
    final server = await serve((req) async {
      seenAuth = req.headers.value('authorization');
      seenPath = req.uri.path;
      final body = await utf8.decoder.bind(req).join();
      seenBody = jsonDecode(body) as Map<String, dynamic>;
      req.response.headers.contentType = ContentType(
        'text',
        'event-stream',
        charset: 'utf-8',
      );
      for (final chunk in ['你', '好']) {
        req.response.add(
          utf8.encode(
            'data: ${jsonEncode({
              'choices': [
                {
                  'delta': {'content': chunk},
                },
              ],
            })}\n\n',
          ),
        );
        await req.response.flush();
      }
      req.response.add(
        utf8.encode(
          'data: ${jsonEncode({
            'choices': [],
            'usage': {'prompt_tokens': 120, 'completion_tokens': 8},
          })}\n\n',
        ),
      );
      req.response.add(utf8.encode('data: [DONE]\n\n'));
      await req.response.close();
    });

    // baseUrl 末尾带斜杠也要拼出单斜杠路径
    final gateway = CloudGateway(
      baseUrl: 'http://127.0.0.1:${server.port}/',
      apiKey: 'test-key',
      model: 'deepseek-flash',
    );
    final tokens = await gateway
        .generate(const [
          ChatMessage(role: ChatRole.system, content: '你是知识库助手。'),
          ChatMessage(role: ChatRole.user, content: '你好'),
        ])
        .toList();

    expect(tokens, ['你', '好']);
    expect(seenPath, '/chat/completions');
    expect(seenAuth, 'Bearer test-key');
    expect(seenBody!['model'], 'deepseek-flash');
    expect(seenBody!['stream'], isTrue);
    expect(seenBody!['temperature'], 0.6);
    final messages = seenBody!['messages'] as List<dynamic>;
    expect((messages.first as Map)['role'], 'system');
    expect(
      (seenBody!['stream_options'] as Map)['include_usage'],
      isTrue,
      reason: '要拿 usage 必须在请求里开 include_usage',
    );
    expect(gateway.lastUsage?.promptTokens, 120);
    expect(gateway.lastUsage?.completionTokens, 8);
    expect(gateway.usageModelId, 'deepseek-flash');
    await gateway.dispose();
  });

  test('401 给出人话错误，不透传原始 JSON', () async {
    final server = await serve((req) async {
      await utf8.decoder.bind(req).join();
      req.response.statusCode = 401;
      req.response.write('{"error":{"message":"bad key"}}');
      await req.response.close();
    });
    final gateway = CloudGateway(
      baseUrl: 'http://127.0.0.1:${server.port}',
      apiKey: 'bad',
    );
    await expectLater(
      gateway.generate(const [
        ChatMessage(role: ChatRole.user, content: 'hi'),
      ]).toList(),
      throwsA(
        isA<CloudApiException>().having(
          (e) => e.message,
          'message',
          'API key 无效或没有权限',
        ),
      ),
    );
    expect(gateway.lastUsage, isNull);
  });

  test('生成中途 stopGeneration 立即结束且不抛错', () async {
    final server = await serve((req) async {
      await utf8.decoder.bind(req).join();
      req.response.headers.contentType = ContentType(
        'text',
        'event-stream',
        charset: 'utf-8',
      );
      try {
        for (var i = 0; i < 50; i++) {
          req.response.add(
            utf8.encode(
              'data: ${jsonEncode({
                'choices': [
                  {
                    'delta': {'content': '$i'},
                  },
                ],
              })}\n\n',
            ),
          );
          await req.response.flush();
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        await req.response.close();
      } catch (_) {
        // 客户端掐断后写失败属预期
      }
    });

    final gateway = CloudGateway(
      baseUrl: 'http://127.0.0.1:${server.port}',
      apiKey: 'k',
    );
    final tokens = <String>[];
    final done = Completer<void>();
    Object? streamError;
    gateway
        .generate(const [
          ChatMessage(role: ChatRole.user, content: 'hi'),
        ])
        .listen(
          (t) {
            tokens.add(t);
            if (tokens.length == 2) gateway.stopGeneration();
          },
          onError: (Object e) => streamError = e,
          onDone: done.complete,
        );
    await done.future.timeout(const Duration(seconds: 5));
    expect(streamError, isNull, reason: '主动停止不应把异常抛给 UI');
    expect(tokens, hasLength(2), reason: '停止后不再吐出后续 token');
  });

  test('ping：GET /models 带鉴权，解析 data[].id；不触发对话', () async {
    String? seenAuth;
    String? seenMethod;
    String? seenPath;
    final server = await serve((req) async {
      seenAuth = req.headers.value('authorization');
      seenMethod = req.method;
      seenPath = req.uri.path;
      req.response.headers.contentType = ContentType.json;
      req.response.write(
        jsonEncode({
          'data': [
            {'id': 'deepseek-flash'},
            {'id': 'deepseek-v4-pro'},
          ],
        }),
      );
      await req.response.close();
    });
    final gateway = CloudGateway(
      baseUrl: 'http://127.0.0.1:${server.port}/',
      apiKey: 'test-key',
    );
    final models = await gateway.ping();
    expect(models, ['deepseek-flash', 'deepseek-v4-pro']);
    expect(seenMethod, 'GET');
    expect(seenPath, '/models');
    expect(seenAuth, 'Bearer test-key');
  });

  test('ping 失败：401 映射人话；非 JSON 返回格式提示', () async {
    final server401 = await serve((req) async {
      req.response.statusCode = 401;
      req.response.write('nope');
      await req.response.close();
    });
    final g1 = CloudGateway(
      baseUrl: 'http://127.0.0.1:${server401.port}',
      apiKey: 'bad',
    );
    await expectLater(
      g1.ping(),
      throwsA(
        isA<CloudApiException>().having(
          (e) => e.message,
          'message',
          'API key 无效或没有权限',
        ),
      ),
    );

    final serverBad = await serve((req) async {
      req.response.write('not-json');
      await req.response.close();
    });
    final g2 = CloudGateway(
      baseUrl: 'http://127.0.0.1:${serverBad.port}',
      apiKey: 'k',
    );
    await expectLater(
      g2.ping(),
      throwsA(
        isA<CloudApiException>().having(
          (e) => e.message,
          'message',
          contains('返回格式不对'),
        ),
      ),
    );
  });

  test('超时映射人话：响应头迟迟不到', () async {
    final server = await serve((req) async {
      await utf8.decoder.bind(req).join();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      try {
        req.response.write('late');
        await req.response.close();
      } catch (_) {}
    });
    final gateway = CloudGateway(
      baseUrl: 'http://127.0.0.1:${server.port}',
      apiKey: 'k',
      timeout: const Duration(milliseconds: 80),
    );
    await expectLater(
      gateway.generate(const [
        ChatMessage(role: ChatRole.user, content: 'hi'),
      ]).toList(),
      throwsA(
        isA<CloudApiException>().having(
          (e) => e.message,
          'message',
          contains('连接超时'),
        ),
      ),
    );
  });

  test('连不上服务器映射人话', () async {
    // 先绑定再关闭拿到一个没人监听的端口
    final tmp = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final port = tmp.port;
    await tmp.close(force: true);
    final gateway = CloudGateway(
      baseUrl: 'http://127.0.0.1:$port',
      apiKey: 'k',
    );
    await expectLater(
      gateway.generate(const [
        ChatMessage(role: ChatRole.user, content: 'hi'),
      ]).toList(),
      throwsA(
        isA<CloudApiException>().having(
          (e) => e.message,
          'message',
          contains('连不上服务器'),
        ),
      ),
    );
  });
}

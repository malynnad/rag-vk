import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:rag_kb/rag/cloud_gateway.dart';
import 'package:rag_kb/rag/composite_gateway.dart';
import 'package:rag_kb/rag/model_gateway.dart';
import 'package:rag_kb/rag/models.dart';
import 'package:test/test.dart';

class _RecordingEmbedGateway implements ModelGateway {
  int embedCalls = 0;
  int embedBatchCalls = 0;
  int resetCalls = 0;
  bool disposed = false;

  @override
  String get embedModelId => 'local-embed-path';

  @override
  Future<Float32List> embed(String text) async {
    embedCalls++;
    return Float32List.fromList([1, 0, 0]);
  }

  @override
  Future<List<Float32List>> embedBatch(List<String> texts) async {
    embedBatchCalls++;
    return [for (final _ in texts) Float32List.fromList([0, 1, 0])];
  }

  @override
  Stream<String> generate(List<ChatMessage> messages) =>
      throw StateError('云端模式不应调用本地生成');

  @override
  Future<void> resetSession() async {
    resetCalls++;
  }

  @override
  void stopGeneration() {}

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

void main() {
  test('嵌入相关全部委托本地，生成与用量走云端', () async {
    final local = _RecordingEmbedGateway();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      await utf8.decoder.bind(req).join();
      req.response.headers.contentType = ContentType(
        'text',
        'event-stream',
        charset: 'utf-8',
      );
      req.response.add(
        utf8.encode(
          'data: ${jsonEncode({
            'choices': [
              {
                'delta': {'content': '云端答案'},
              },
            ],
          })}\n\n',
        ),
      );
      req.response.add(
        utf8.encode(
          'data: ${jsonEncode({
            'choices': [],
            'usage': {'prompt_tokens': 10, 'completion_tokens': 4},
          })}\n\n',
        ),
      );
      req.response.add(utf8.encode('data: [DONE]\n\n'));
      await req.response.close();
    });

    final cloud = CloudGateway(
      baseUrl: 'http://127.0.0.1:${server.port}',
      apiKey: 'k',
      model: 'deepseek-flash',
    );
    final composite = CompositeGateway(embedder: local, cloud: cloud);

    expect(composite.embedModelId, 'local-embed-path');
    final vec = await composite.embed('问题');
    expect(vec, [1, 0, 0]);
    expect(local.embedCalls, 1);
    final batch = await composite.embedBatch(['a', 'b']);
    expect(batch, hasLength(2));
    expect(local.embedBatchCalls, 1);
    await composite.resetSession();
    expect(local.resetCalls, 1);

    final tokens = await composite
        .generate(const [ChatMessage(role: ChatRole.user, content: '问')])
        .toList();
    expect(tokens, ['云端答案']);
    expect(composite.lastUsage?.promptTokens, 10);
    expect(composite.lastUsage?.completionTokens, 4);
    expect(composite.usageModelId, 'deepseek-flash');

    await composite.dispose();
    expect(local.disposed, isTrue);
  });
}

import 'dart:convert';
import 'dart:typed_data';

import 'package:rag_kb/rag/models.dart';
import 'package:rag_kb/rag/rag_service.dart';
import 'package:test/test.dart';

import 'fakes/fake_gateway.dart';
import 'helpers.dart';

/// v2 P2：换嵌入模型保护。0.6B=1024 维、4B=2560 维，旧向量不可混用；
/// 守卫必须明确提示重建，绝不因维度断言崩溃。
void main() {
  Future<(RagService, dynamic)> buildService() async {
    final store = await openTestStore();
    final service =
        RagService(gateway: FakeGateway(), store: store, refusalThreshold: 0.05);
    return (service, store);
  }

  test('ingest 记录索引元数据：模型标识 + 向量维度', () async {
    final (service, store) = await buildService();
    addTearDown(() async {
      await service.dispose();
      await store.close();
    });
    await service.ingest(
      fileName: '长城.txt',
      bytes: Uint8List.fromList(utf8.encode('长城是中国古代的军事防御工程。')),
    );
    expect(await store.getMeta('embed_model_path'), 'fake-embed');
    expect(await store.getMeta('vector_dim'), '${FakeGateway.dims}');
  });

  test('维度不一致：ask 返回 AnswerError 引导重建，不产生任何 token', () async {
    final (service, store) = await buildService();
    addTearDown(() async {
      await service.dispose();
      await store.close();
    });
    await service.ingest(
      fileName: '长城.txt',
      bytes: Uint8List.fromList(utf8.encode('长城是中国古代的军事防御工程。')),
    );
    // 模拟换成 1024 维嵌入模型后旧索引仍在
    await store.setMeta('vector_dim', '1024');

    final events = await service.ask('长城有多长？').toList();

    final err = events.whereType<AnswerError>().single;
    expect(err.message, contains('重建索引'));
    expect(events.whereType<AnswerToken>(), isEmpty);
    expect(events.whereType<AnswerDone>(), isEmpty);
  });

  test('模型标识不一致（同维度）：同样引导重建', () async {
    final (service, store) = await buildService();
    addTearDown(() async {
      await service.dispose();
      await store.close();
    });
    await service.ingest(
      fileName: '长城.txt',
      bytes: Uint8List.fromList(utf8.encode('长城是中国古代的军事防御工程。')),
    );
    await store.setMeta('embed_model_path', '/models/另一个嵌入模型.gguf');

    final events = await service.ask('长城有多长？').toList();

    expect(events.whereType<AnswerError>().single.message, contains('重建索引'));
  });

  test('重建索引刷新元数据后问答恢复', () async {
    final (service, store) = await buildService();
    addTearDown(() async {
      await service.dispose();
      await store.close();
    });
    await service.ingest(
      fileName: '长城.txt',
      bytes: Uint8List.fromList(
          utf8.encode('长城是中国古代的军事防御工程。长城总长度超过两万公里。')),
    );
    await store.setMeta('vector_dim', '1024');
    final broken = await service.ask('长城有多长？').toList();
    expect(broken.whereType<AnswerError>(), isNotEmpty);

    await service.rebuildIndex();

    expect(await store.getMeta('vector_dim'), '${FakeGateway.dims}');
    expect(await store.getMeta('embed_model_path'), 'fake-embed');
    final events = await service.ask('长城有多长？').toList();
    final done = events.whereType<AnswerDone>().single;
    expect(done.refused, isFalse);
    expect(done.citations.first.documentName, '长城.txt');
  });
}
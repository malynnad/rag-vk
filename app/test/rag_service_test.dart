import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:rag_kb/rag/models.dart';
import 'package:rag_kb/rag/rag_service.dart';
import 'package:test/test.dart';

import 'fakes/fake_gateway.dart';
import 'helpers.dart';

/// 示踪弹：规格书 §5 最高接缝 RagService 的端到端主链路。
/// FakeGateway + 真实 Parser/Chunker/Store，无需真机与模型。
void main() {
  test('摄取一份 TXT 文档后提问，得到引用该文档的流式答案', () async {
    final store = await openTestStore();
    // FakeGateway bigram 向量：相关≈0.12、无关≈0；阈值 0.05 仅为测试标定，
    // 生产阈值用真实嵌入另行标定（规格书 §7）。
    final service =
        RagService(gateway: FakeGateway(), store: store, refusalThreshold: 0.05);
    addTearDown(() async {
      await service.dispose();
      await store.close();
    });

    // 独立真相源：手写的文档内容，与实现无关
    const docText = '长城是中国古代的军事防御工程。长城总长度超过两万公里。';
    await service.ingest(
      fileName: '长城.txt',
      bytes: Uint8List.fromList(utf8.encode(docText)),
    );

    final events = await service.ask('长城有多长？').toList();

    final answer =
        events.whereType<AnswerToken>().map((e) => e.text).join();
    final done = events.whereType<AnswerDone>().single;

    expect(answer, isNotEmpty, reason: '答案应流式输出非空文本');
    expect(done.refused, isFalse);
    expect(done.citations, isNotEmpty, reason: '答案必须附带引用（US-5/US-6）');
    expect(done.citations.first.documentName, '长城.txt',
        reason: '引用必须可追溯到来源文档');
    expect(done.citations.first.chunkText, contains('两万公里'),
        reason: '引用段落应是检索到的原文分块');
  });

  test('问题与知识库内容无关时，明确拒答而不编造（US-7）', () async {
    final store = await openTestStore();
    // FakeGateway bigram 向量：相关≈0.12、无关≈0；阈值 0.05 仅为测试标定，
    // 生产阈值用真实嵌入另行标定（规格书 §7）。
    final service =
        RagService(gateway: FakeGateway(), store: store, refusalThreshold: 0.05);
    addTearDown(() async {
      await service.dispose();
      await store.close();
    });

    await service.ingest(
      fileName: '长城.txt',
      bytes: Uint8List.fromList(utf8.encode('长城是中国古代的军事防御工程。')),
    );

    // 与文档无任何语义关联的问题
    final events = await service.ask('量子计算机的纠错原理是什么？').toList();

    final answer =
        events.whereType<AnswerToken>().map((e) => e.text).join();
    final done = events.whereType<AnswerDone>().single;
    expect(answer, '知识库中未找到相关内容');
    expect(done.refused, isTrue);
    expect(done.citations, isEmpty);
  });

  test('知识库为空时提问，同样拒答（US-7 空库行为）', () async {
    final store = await openTestStore();
    // FakeGateway bigram 向量：相关≈0.12、无关≈0；阈值 0.05 仅为测试标定，
    // 生产阈值用真实嵌入另行标定（规格书 §7）。
    final service =
        RagService(gateway: FakeGateway(), store: store, refusalThreshold: 0.05);
    addTearDown(() async {
      await service.dispose();
      await store.close();
    });

    final events = await service.ask('长城有多长？').toList();

    final done = events.whereType<AnswerDone>().single;
    expect(done.refused, isTrue);
    expect(
        events.whereType<AnswerToken>().map((e) => e.text).join(),
        '知识库中未找到相关内容');
  });

  test('多文档答案的引用标记 [1][2] 映射到正确来源（US-6）', () async {
    final store = await openTestStore();
    final service =
        RagService(gateway: FakeGateway(), store: store, refusalThreshold: 0.05);
    addTearDown(() async {
      await service.dispose();
      await store.close();
    });

    await service.ingest(
      fileName: '长城.txt',
      bytes: Uint8List.fromList(utf8.encode('长城是中国古代的军事防御工程。')),
    );
    await service.ingest(
      fileName: '故宫.txt',
      bytes: Uint8List.fromList(utf8.encode('故宫是明清两代的皇家宫殿建筑群。')),
    );

    final events = await service.ask('长城和故宫分别是什么？').toList();
    final done = events.whereType<AnswerDone>().single;

    expect(done.refused, isFalse);
    expect(done.citations.length, 2, reason: '两份资料都应被引用');
    expect(done.citations.map((c) => c.marker), [1, 2]);
    // 每个引用的原文必须来自其标注的文档
    for (final c in done.citations) {
      if (c.documentName == '长城.txt') {
        expect(c.chunkText, contains('军事防御'));
      } else if (c.documentName == '故宫.txt') {
        expect(c.chunkText, contains('皇家宫殿'));
      } else {
        fail('出现未知来源: ${c.documentName}');
      }
    }
    expect(done.citations.map((c) => c.documentName).toSet(),
        {'长城.txt', '故宫.txt'});
  });

  test('删除文档后检索不再命中它（US-4 + 冒烟要求）', () async {
    final store = await openTestStore();
    final service =
        RagService(gateway: FakeGateway(), store: store, refusalThreshold: 0.05);
    addTearDown(() async {
      await service.dispose();
      await store.close();
    });

    final a = await service.ingest(
      fileName: '长城.txt',
      bytes: Uint8List.fromList(utf8.encode('长城是中国古代的军事防御工程。')),
    );
    await service.ingest(
      fileName: '故宫.txt',
      bytes: Uint8List.fromList(utf8.encode('故宫是明清两代的皇家宫殿建筑群。')),
    );

    await service.deleteDocument(a.docId);

    expect((await service.documents()).map((d) => d.name), ['故宫.txt']);
    final events = await service.ask('长城是什么？').toList();
    final done = events.whereType<AnswerDone>().single;
    // 长城文档已删：要么拒答，要么只引用剩余文档——绝不引用已删文档
    for (final c in done.citations) {
      expect(c.documentName, isNot('长城.txt'));
    }
  });

  test('生成可手动停止，答案提前结束（US-9）', () async {
    final store = await openTestStore();
    final service =
        RagService(gateway: FakeGateway(), store: store, refusalThreshold: 0.05);
    addTearDown(() async {
      await service.dispose();
      await store.close();
    });
    await service.ingest(
      fileName: '长城.txt',
      bytes: Uint8List.fromList(
          utf8.encode('长城是中国古代的军事防御工程。长城总长度超过两万公里。')),
    );

    // 基线：不干预时完整答案的 token 数（独立真相）
    final full = await service.ask('长城有多长？').toList();
    final fullLen = full.whereType<AnswerToken>().length;
    expect(fullLen, greaterThan(4), reason: '完整答案须足够长，停止才有意义');

    // 收到 2 个 token 后手动停止
    final stopped = <String>[];
    final done = Completer<void>();
    service.ask('长城有多长？').listen((e) {
      if (e is AnswerToken) {
        stopped.add(e.text);
        if (stopped.length == 2) service.stopGeneration();
      } else if (e is AnswerDone) {
        done.complete();
      }
    });
    await done.future;

    expect(stopped.length, 2, reason: '停止后不应再继续输出');
    expect(stopped.length, lessThan(fullLen));
  });

  test('全量重建索引：分块丢失后从原文恢复（US-4）', () async {
    final store = await openTestStore();
    final service =
        RagService(gateway: FakeGateway(), store: store, refusalThreshold: 0.05);
    addTearDown(() async {
      await service.dispose();
      await store.close();
    });
    final r = await service.ingest(
      fileName: '长城.txt',
      bytes: Uint8List.fromList(
          utf8.encode('长城是中国古代的军事防御工程。长城总长度超过两万公里。')),
    );
    final originalCount = await store.chunkCount();
    expect(originalCount, greaterThan(0));

    // 模拟索引损坏：文档记录与原文还在，分块全部丢失
    await store.clearChunks(r.docId);
    expect(await store.chunkCount(), 0);
    final broken = await service.ask('长城有多长？').toList();
    expect(broken.whereType<AnswerDone>().single.refused, isTrue,
        reason: '索引为空时应拒答');

    await service.rebuildIndex();

    expect(await store.chunkCount(), originalCount,
        reason: '重建应恢复全部分块');
    expect((await service.documents()).single.chunkCount, originalCount);
    final events = await service.ask('长城有多长？').toList();
    final done = events.whereType<AnswerDone>().single;
    expect(done.refused, isFalse);
    expect(done.citations.first.documentName, '长城.txt');
    expect(done.citations.first.chunkText, contains('两万公里'));
  });

  test('云端用量：AnswerDone 带 usage，按模型估算并写入 usage_log', () async {
    final store = await openTestStore();
    final gateway = ReportingFakeGateway();
    final service =
        RagService(gateway: gateway, store: store, refusalThreshold: 0.05);
    addTearDown(() async {
      await service.dispose();
      await store.close();
    });
    await service.ingest(
      fileName: '长城.txt',
      bytes: Uint8List.fromList(utf8.encode('长城是中国古代的军事防御工程。')),
    );

    final events = await service.ask('长城是什么？').toList();
    final done = events.whereType<AnswerDone>().single;
    expect(done.usage?.promptTokens, 120);
    expect(done.usage?.completionTokens, 30);

    final summary = await store.usageSummary();
    expect(summary.calls, 1);
    expect(summary.promptTokens, 120);
    expect(summary.completionTokens, 30);
    expect(summary.estimatedCost, closeTo(0.00024, 1e-12));
    expect(summary.unpricedCalls, 0);
  });

  test('云端端点未返回 usage：AnswerDone.usage 为 null，不落账', () async {
    final store = await openTestStore();
    final gateway = ReportingFakeGateway()..nextUsage = null;
    final service =
        RagService(gateway: gateway, store: store, refusalThreshold: 0.05);
    addTearDown(() async {
      await service.dispose();
      await store.close();
    });
    await service.ingest(
      fileName: '长城.txt',
      bytes: Uint8List.fromList(utf8.encode('长城是中国古代的军事防御工程。')),
    );

    final events = await service.ask('长城是什么？').toList();
    final done = events.whereType<AnswerDone>().single;
    expect(done.usage, isNull);
    expect((await store.usageSummary()).calls, 0);
  });

  test('未知模型名：usage 记录但 cost 为 null（不编价格）', () async {
    final store = await openTestStore();
    final gateway = ReportingFakeGateway(usageModelId: 'mystery-model');
    final service =
        RagService(gateway: gateway, store: store, refusalThreshold: 0.05);
    addTearDown(() async {
      await service.dispose();
      await store.close();
    });
    await service.ingest(
      fileName: '长城.txt',
      bytes: Uint8List.fromList(utf8.encode('长城是中国古代的军事防御工程。')),
    );
    final done = (await service.ask('长城是什么？').toList())
        .whereType<AnswerDone>()
        .single;
    expect(done.usage, isNotNull);
    final summary = await store.usageSummary();
    expect(summary.calls, 1);
    expect(summary.estimatedCost, 0);
    expect(summary.unpricedCalls, 1);
  });

  test('本地网关不记账：FakeGateway 无 UsageReporting，usage 为 null 且无用量行',
      () async {
    final store = await openTestStore();
    final service =
        RagService(gateway: FakeGateway(), store: store, refusalThreshold: 0.05);
    addTearDown(() async {
      await service.dispose();
      await store.close();
    });
    await service.ingest(
      fileName: '长城.txt',
      bytes: Uint8List.fromList(utf8.encode('长城是中国古代的军事防御工程。')),
    );
    final done = (await service.ask('长城是什么？').toList())
        .whereType<AnswerDone>()
        .single;
    expect(done.usage, isNull);
    expect((await store.usageSummary()).calls, 0);
  });

  test('拒答轮不产生用量记录（即使网关实现 UsageReporting）', () async {
    final store = await openTestStore();
    final service = RagService(
      gateway: ReportingFakeGateway(),
      store: store,
      refusalThreshold: 0.05,
    );
    addTearDown(() async {
      await service.dispose();
      await store.close();
    });
    await service.ingest(
      fileName: '长城.txt',
      bytes: Uint8List.fromList(utf8.encode('长城是中国古代的军事防御工程。')),
    );
    final done = (await service.ask('量子计算机的纠错原理是什么？').toList())
        .whereType<AnswerDone>()
        .single;
    expect(done.refused, isTrue);
    expect(done.usage, isNull);
    expect((await store.usageSummary()).calls, 0);
  });

  test('解析+分块经注入的 runner 执行，生产可换后台 isolate（US-3）', () async {
    final store = await openTestStore();
    var runnerCalls = 0;
    // 记录型 runner：证明解析步骤确实走了注入的执行器，而非主 isolate 直跑
    Future<R> recordingRunner<M, R>(FutureOr<R> Function(M) fn, M message) async {
      runnerCalls++;
      return fn(message);
    }

    final service = RagService(
      gateway: FakeGateway(),
      store: store,
      refusalThreshold: 0.05,
      parseRunner: recordingRunner,
    );
    addTearDown(() async {
      await service.dispose();
      await store.close();
    });

    final r = await service.ingest(
      fileName: '长城.txt',
      bytes: Uint8List.fromList(
          utf8.encode('长城是中国古代的军事防御工程。长城总长度超过两万公里。')),
    );

    expect(runnerCalls, 1, reason: 'ingest 的解析+分块必须经 runner');
    expect(r.chunkCount, greaterThan(0));
  });
}
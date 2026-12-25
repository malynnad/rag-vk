import 'dart:convert';
import 'dart:typed_data';

import 'package:rag_kb/rag/models.dart';
import 'package:rag_kb/rag/rag_service.dart';
import 'package:test/test.dart';

import 'fakes/fake_gateway.dart';
import 'helpers.dart';

/// ADR-0006 会话上下文机制：历史剥离、容量预检、追问兜底、context 显示。
void main() {
  const docText = '长城是中国古代的军事防御工程。长城总长度超过两万公里。';

  Future<(RagService, FakeGateway)> buildService({
    int contextSize = 8192,
  }) async {
    final store = await openTestStore();
    final gateway = FakeGateway();
    final service = RagService(
      gateway: gateway,
      store: store,
      refusalThreshold: 0.05,
      contextSize: contextSize,
    );
    addTearDown(() async {
      await service.dispose();
      await store.close();
    });
    await service.ingest(
      fileName: '长城.txt',
      bytes: Uint8List.fromList(utf8.encode(docText)),
    );
    return (service, gateway);
  }

  test('消息表：历史只含纯 Q/A，资料只出现在当前轮（ADR-0006 剥离）', () async {
    final (service, gateway) = await buildService();
    const history = [
      SessionTurn(question: '长城是什么？', answer: '长城是中国古代的军事防御工程。'),
    ];

    await service.ask('长城有多长？', history: history).toList();

    final msgs = gateway.lastMessages!;
    expect(msgs.first.role, ChatRole.system, reason: '首条必须是 system');
    expect(msgs[1].role, ChatRole.user);
    expect(msgs[1].content, '长城是什么？', reason: '历史问题原样保留');
    expect(msgs[2].role, ChatRole.assistant);
    expect(msgs[2].content, '长城是中国古代的军事防御工程。');
    // 历史消息不含资料卡格式——旧资料永不进入下一轮
    expect(msgs[1].content, isNot(contains('（来源：')));
    expect(msgs[2].content, isNot(contains('（来源：')));
    // 当前轮 user 消息含资料与问题
    expect(msgs.last.role, ChatRole.user);
    expect(msgs.last.content, contains('（来源：长城.txt）'));
    expect(msgs.last.content, contains('问题：长城有多长？'));
  });

  test('预计超出上下文预算时不生成，发 AnswerContextFull（ADR-0006 预检）',
      () async {
    // contextSize=500：答案预留 1200 本身就超预算，必然触发
    final (service, gateway) = await buildService(contextSize: 500);

    final events = await service.ask('长城有多长？').toList();

    expect(events.whereType<AnswerContextFull>(), isNotEmpty);
    expect(events.whereType<AnswerToken>(), isEmpty,
        reason: '容量不足时不应发起生成');
    expect(gateway.lastMessages, isNull, reason: '不应调用模型');
    final full = events.whereType<AnswerContextFull>().single;
    expect(full.contextSize, 500);
    expect(full.projectedTokens, greaterThan(500 * 0.9));
  });

  test('追问单独检索低分时，自动拼上一轮问题重试（ADR-0006 兜底）', () async {
    final (service, _) = await buildService();

    // 基线：「它有多长？」与文档无 bigram 重叠 → 单独问拒答
    final alone = await service.ask('它有多长？').toList();
    expect(alone.whereType<AnswerDone>().single.refused, isTrue);

    // 带历史：拼「长城是什么？ 它有多长？」重嵌 → 命中
    final events = await service.ask(
      '它有多长？',
      history: const [
        SessionTurn(question: '长城是什么？', answer: '长城是军事防御工程。'),
      ],
    ).toList();

    final done = events.whereType<AnswerDone>().single;
    expect(done.refused, isFalse, reason: '追问兜底应命中上一轮主题');
    expect(done.citations.first.documentName, '长城.txt');
  });

  test('AnswerDone 携带全部检索命中与分数（v2 context 显示）', () async {
    final (service, _) = await buildService();
    await service.ingest(
      fileName: '故宫.txt',
      bytes: Uint8List.fromList(utf8.encode('故宫是明清两代的皇家宫殿建筑群。')),
    );

    final events = await service.ask('长城有多长？').toList();
    final done = events.whereType<AnswerDone>().single;

    expect(done.hits, isNotEmpty);
    expect(done.hits.first.score, greaterThanOrEqualTo(0.05));
    // 分数降序
    for (var i = 1; i < done.hits.length; i++) {
      expect(done.hits[i - 1].score, greaterThanOrEqualTo(done.hits[i].score));
    }
    // 命中包含未被引用的文档（context ≠ citations）
    expect(done.hits.map((h) => h.documentName), contains('故宫.txt'));
  });

  test('人设风格句追加在 RAG 底线之后，底线不可覆盖（ADR-0007）', () async {
    final (service, _) = await buildService();
    const hit = SearchHit(
      docId: 'd',
      documentName: '长城.txt',
      chunkIndex: 0,
      chunkText: '长城总长度超过两万公里。',
      score: 0.9,
    );

    final msgs = service.buildMessages(
      question: '长城有多长？',
      hits: const [hit],
      persona: '用白话和比喻讲解',
    );

    expect(msgs.first.content, startsWith(RagService.baseSystemPrompt));
    expect(msgs.first.content, contains('回答风格：用白话和比喻讲解'));
    // 空人设不追加风格段
    final plain = service.buildMessages(question: 'q', hits: const [hit]);
    expect(plain.first.content, RagService.baseSystemPrompt);
  });

  test('拒答轮不产生历史负担：refused 时 AnswerDone.hits 为空', () async {
    final (service, _) = await buildService();
    final events = await service.ask('量子计算机的纠错原理是什么？').toList();
    final done = events.whereType<AnswerDone>().single;
    expect(done.refused, isTrue);
    expect(done.hits, isEmpty);
  });
}
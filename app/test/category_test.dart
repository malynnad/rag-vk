import 'dart:convert';
import 'dart:typed_data';

import 'package:rag_kb/rag/models.dart';
import 'package:rag_kb/rag/rag_service.dart';
import 'package:test/test.dart';

import 'fakes/fake_gateway.dart';
import 'helpers.dart';

/// v2 P3：分类是元数据标签——SQL 先过滤再算余弦，改分类不需重新嵌入。
void main() {
  test('按分类过滤：同分向量按标签分流，空分类无结果', () async {
    final store = await openTestStore();
    addTearDown(store.close);
    await store.addCategory('历史');
    await store.addCategory('行政');
    // 独立真相：两份文档用完全相同的向量，唯一区别是分类标签。
    // 过滤正确与否不依赖相似度计算，手算即可验证。
    final vec = Float32List.fromList([1, 0, 0]);
    final now = DateTime.now();
    await store.addDocument(
      DocumentRecord(
          id: 'a', name: '甲.txt', format: DocFormat.txt, chunkCount: 1,
          ingestedAt: now, category: '历史'),
      [const Chunk(text: '甲的内容', index: 0)],
      [vec],
    );
    await store.addDocument(
      DocumentRecord(
          id: 'b', name: '乙.txt', format: DocFormat.txt, chunkCount: 1,
          ingestedAt: now, category: '行政'),
      [const Chunk(text: '乙的内容', index: 0)],
      [vec],
    );

    final q = Float32List.fromList([1, 0, 0]);
    final all = await store.search(q);
    expect(all.map((h) => h.documentName).toSet(), {'甲.txt', '乙.txt'});
    final hist = await store.search(q, category: '历史');
    expect(hist.map((h) => h.documentName), ['甲.txt']);
    final admin = await store.search(q, category: '行政');
    expect(admin.map((h) => h.documentName), ['乙.txt']);
    expect(await store.search(q, category: '不存在的分类'), isEmpty);
  });

  test('ask 透传分类：范围内命中，范围外绝不引用范围外文档', () async {
    final store = await openTestStore();
    final service =
        RagService(gateway: FakeGateway(), store: store, refusalThreshold: 0.05);
    addTearDown(() async {
      await service.dispose();
      await store.close();
    });
    await store.addCategory('历史');
    await store.addCategory('行政');
    await service.ingest(
      fileName: '长城.txt',
      bytes: Uint8List.fromList(utf8.encode('长城是中国古代的军事防御工程。')),
      category: '历史',
    );
    await service.ingest(
      fileName: '故宫.txt',
      bytes: Uint8List.fromList(utf8.encode('故宫是明清两代的皇家宫殿建筑群。')),
      category: '行政',
    );

    final inScope = await service.ask('长城是什么？', category: '历史').toList();
    final doneIn = inScope.whereType<AnswerDone>().single;
    expect(doneIn.refused, isFalse);
    expect(doneIn.citations.first.documentName, '长城.txt');

    // 范围切到行政：长城不可见——要么拒答，要么只引用故宫
    final outScope = await service.ask('长城是什么？', category: '行政').toList();
    final doneOut = outScope.whereType<AnswerDone>().single;
    for (final c in doneOut.citations) {
      expect(c.documentName, isNot('长城.txt'));
    }
  });

  test('移动分类是纯元数据：向量与分块不变，无需重嵌', () async {
    final store = await openTestStore();
    final service =
        RagService(gateway: FakeGateway(), store: store, refusalThreshold: 0.05);
    addTearDown(() async {
      await service.dispose();
      await store.close();
    });
    await store.addCategory('历史');
    final r = await service.ingest(
      fileName: '长城.txt',
      bytes: Uint8List.fromList(utf8.encode('长城是中国古代的军事防御工程。')),
      category: '历史',
    );
    final q = await FakeGateway().embed('长城是什么？');
    final before = await store.search(q);
    final countBefore = await store.chunkCount();

    await store.setDocCategory(r.docId, '未分类');

    final after = await store.search(q);
    expect(after.single.score, before.single.score, reason: '向量未变');
    expect(after.single.chunkText, before.single.chunkText);
    expect(await store.chunkCount(), countBefore);
    expect((await store.documents()).single.category, '未分类');
    // 移动后按新分类可检索
    expect(await store.search(q, category: '未分类'), isNotEmpty);
    expect(await store.search(q, category: '历史'), isEmpty);
  });

  test('重命名分类：其下文档跟随迁移', () async {
    final store = await openTestStore();
    final service =
        RagService(gateway: FakeGateway(), store: store, refusalThreshold: 0.05);
    addTearDown(() async {
      await service.dispose();
      await store.close();
    });
    await store.addCategory('历史');
    await service.ingest(
      fileName: '长城.txt',
      bytes: Uint8List.fromList(utf8.encode('长城是中国古代的军事防御工程。')),
      category: '历史',
    );

    await store.renameCategory('历史', '古代史');

    expect(await store.categories(), ['未分类', '古代史']);
    expect((await store.documents()).single.category, '古代史');
  });

  test('删除分类：文档归未分类不删除；未分类本身不可删', () async {
    final store = await openTestStore();
    final service =
        RagService(gateway: FakeGateway(), store: store, refusalThreshold: 0.05);
    addTearDown(() async {
      await service.dispose();
      await store.close();
    });
    await store.addCategory('历史');
    final r = await service.ingest(
      fileName: '长城.txt',
      bytes: Uint8List.fromList(utf8.encode('长城是中国古代的军事防御工程。')),
      category: '历史',
    );

    await store.deleteCategory('历史');
    expect(await store.categories(), ['未分类']);
    expect((await store.documents()).single.id, r.docId, reason: '文档不删');
    expect((await store.documents()).single.category, '未分类');
    expect(await store.chunkCount(), greaterThan(0), reason: '向量不删');

    await store.deleteCategory('未分类'); // 应被忽略
    expect(await store.categories(), ['未分类']);
  });
}
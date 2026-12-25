import 'dart:typed_data';

import 'package:rag_kb/rag/models.dart';
import 'package:rag_kb/rag/vector_store.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// VectorStore 接缝测试（规格书 §5）：
/// 用假向量测暴力检索正确性——top-k 排序、删除级联、空库行为，不依赖模型。
/// 期望值全部手算（独立真相源）。
void main() {
  DocumentRecord doc(String id, String name) => DocumentRecord(
        id: id,
        name: name,
        format: DocFormat.txt,
        chunkCount: 1,
        ingestedAt: DateTime(2026, 11, 14),
      );

  test('暴力余弦检索：按相似度降序返回 top-k（手算期望）', () async {
    final store = await openTestStore();
    addTearDown(store.close);

    // 三个已知向量：A=[1,0] B=[0.6,0.8] C=[0,1]
    // 查询 q=[1,0]：cos(A)=1.0, cos(B)=0.6, cos(C)=0.0
    final chunks = [
      const Chunk(text: '甲文档内容', index: 0),
      const Chunk(text: '乙文档内容', index: 0),
      const Chunk(text: '丙文档内容', index: 0),
    ];
    final vectors = [
      Float32List.fromList([1, 0]),
      Float32List.fromList([0.6, 0.8]),
      Float32List.fromList([0, 1]),
    ];
    // 三份文档各一块，便于验证来源
    for (var i = 0; i < 3; i++) {
      await store.addDocument(
          doc('d$i', '文档$i'), [chunks[i]], [vectors[i]]);
    }

    final hits =
        await store.search(Float32List.fromList([1, 0]), topK: 2);

    expect(hits.length, 2);
    expect(hits[0].documentName, '文档0');
    expect(hits[0].score, closeTo(1.0, 1e-6));
    expect(hits[1].documentName, '文档1');
    expect(hits[1].score, closeTo(0.6, 1e-6));
  });

  test('删除文档级联删除其分块与向量（US-4）', () async {
    final store = await openTestStore();
    addTearDown(store.close);

    await store.addDocument(doc('a', '保留.txt'),
        [const Chunk(text: '保留内容', index: 0)], [Float32List.fromList([1, 0])]);
    await store.addDocument(doc('b', '删除.txt'),
        [const Chunk(text: '删除内容', index: 0)], [Float32List.fromList([1, 0])]);

    await store.deleteByDoc('b');

    expect(await store.chunkCount(), 1);
    final docs = await store.documents();
    expect(docs.map((d) => d.name), ['保留.txt']);
    final hits = await store.search(Float32List.fromList([1, 0]));
    expect(hits.single.chunkText, '保留内容');
  });

  test('空库检索返回空列表，不抛异常', () async {
    final store = await openTestStore();
    addTearDown(store.close);

    final hits = await store.search(Float32List.fromList([1, 0]));
    expect(hits, isEmpty);
    expect(await store.documents(), isEmpty);
  });

  test('decodeVector 容忍未对齐 BLOB 视图（真机 sqflite offset=278 回归）', () {
    // 真机 sqflite 的 BLOB 是共享缓冲区视图，offsetInBytes 可为任意值。
    // 构造 offset=278（非 4 倍数）的视图，内放已知向量 [0.6, 0.8]。
    final known = Float32List.fromList([0.6, 0.8]);
    final backing = Uint8List(278 + known.lengthInBytes);
    backing.setRange(278, 278 + known.lengthInBytes, known.buffer.asUint8List());
    final misaligned = Uint8List.view(backing.buffer, 278, known.lengthInBytes);
    expect(misaligned.offsetInBytes % 4, isNot(0)); // 确认真的未对齐

    final decoded = VectorStore.decodeVector(misaligned);

    expect(decoded.length, 2);
    expect(decoded[0], closeTo(0.6, 1e-6));
    expect(decoded[1], closeTo(0.8, 1e-6));
  });

  test('clearAll 一键清空文档与分块（US-10）', () async {
    final store = await openTestStore();
    addTearDown(store.close);

    await store.addDocument(doc('a', '甲.txt'),
        [const Chunk(text: '甲内容', index: 0)], [Float32List.fromList([1, 0])]);
    await store.addDocument(doc('b', '乙.txt'),
        [const Chunk(text: '乙内容', index: 0)], [Float32List.fromList([0, 1])]);
    expect(await store.chunkCount(), 2);

    await store.clearAll();

    expect(await store.documents(), isEmpty);
    expect(await store.chunkCount(), 0);
    expect(await store.search(Float32List.fromList([1, 0])), isEmpty);
  });
}
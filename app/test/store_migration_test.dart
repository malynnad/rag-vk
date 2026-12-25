import 'dart:io';
import 'dart:typed_data';

import 'package:rag_kb/rag/vector_store.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// v2 P2：schema v1→v2 迁移。独立真相源——手写 v1 schema 与数据，
/// 不依赖被测代码的建表语句。
void main() {
  setUpAll(() {
    // VectorStore.openFile 走 sqflite 全局工厂；测试指向 ffi
    databaseFactory = databaseFactoryFfi;
  });

  test('v1 旧库升级 v2：数据完好，文档自动归未分类，检索不受影响', () async {
    final dir = await Directory.systemTemp.createTemp('rag_migration');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/rag.db';

    final v1 = await databaseFactoryFfi.openDatabase(path,
        options: OpenDatabaseOptions(
            version: 1,
            onCreate: (db, version) async {
      await db.execute('''
        CREATE TABLE documents(
          id TEXT PRIMARY KEY,
          name TEXT NOT NULL,
          format TEXT NOT NULL,
          chunk_count INTEGER NOT NULL,
          ingested_at INTEGER NOT NULL,
          content BLOB
        )''');
      await db.execute('''
        CREATE TABLE chunks(
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          doc_id TEXT NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
          chunk_index INTEGER NOT NULL,
          text TEXT NOT NULL,
          vector BLOB NOT NULL
        )''');
      await db.execute('CREATE INDEX idx_chunks_doc ON chunks(doc_id)');
    }));
    final vec = Float32List.fromList([1, 0, 0, 0]);
    final content = Uint8List.fromList([10, 20, 30]);
    await v1.insert('documents', {
      'id': 'doc-1',
      'name': '旧文档.txt',
      'format': 'txt',
      'chunk_count': 1,
      'ingested_at': 1700000000000,
      'content': content,
    });
    await v1.insert('chunks', {
      'doc_id': 'doc-1',
      'chunk_index': 0,
      'text': '旧分块内容',
      'vector': vec.buffer.asUint8List(),
    });
    await v1.close();

    final store = await VectorStore.openFile(path);
    addTearDown(store.close);

    final docs = await store.documents();
    expect(docs.single.name, '旧文档.txt');
    expect(docs.single.category, VectorStore.defaultCategory,
        reason: '升级后旧文档自动归未分类');
    expect(docs.single.chunkCount, 1);
    expect(await store.chunkCount(), 1);
    expect(await store.categories(), [VectorStore.defaultCategory]);

    final hits = await store.search(Float32List.fromList([1, 0, 0, 0]));
    expect(hits.single.chunkText, '旧分块内容');
    expect(hits.single.score, closeTo(1.0, 1e-6),
        reason: '旧向量升级后仍可检索');

    final withContent = await store.documentsWithContent();
    expect(withContent.single.bytes, content, reason: '原文保留，可重建');
    expect(await store.getMeta('vector_dim'), isNull,
        reason: 'meta 表已建但旧库无记录');
  });

  test('v3 schema 幂等：重复执行不重复种子、不报错', () async {
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    final store = await VectorStore.fromDatabase(db);
    await VectorStore.fromDatabase(db); // 第二次全量建表路径
    expect(await store.categories(), [VectorStore.defaultCategory]);
    await store.addCategory('历史');
    await VectorStore.fromDatabase(db); // 已有自定义分类时再跑
    expect(await store.categories(), [VectorStore.defaultCategory, '历史']);
    await store.close();
  });

  test('v2 旧库升级 v3：旧文档/分类/元数据完好，新增 usage_log 表', () async {
    final dir = await Directory.systemTemp.createTemp('rag_migration_v3');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/rag.db';

    // 手写 v2 schema（独立真相源）：分类列 + categories + meta
    final v2 = await databaseFactoryFfi.openDatabase(path,
        options: OpenDatabaseOptions(
            version: 2,
            onCreate: (db, version) async {
      await db.execute('''
        CREATE TABLE documents(
          id TEXT PRIMARY KEY,
          name TEXT NOT NULL,
          format TEXT NOT NULL,
          chunk_count INTEGER NOT NULL,
          ingested_at INTEGER NOT NULL,
          content BLOB,
          category TEXT NOT NULL DEFAULT '未分类'
        )''');
      await db.execute('''
        CREATE TABLE chunks(
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          doc_id TEXT NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
          chunk_index INTEGER NOT NULL,
          text TEXT NOT NULL,
          vector BLOB NOT NULL
        )''');
      await db.execute('CREATE INDEX idx_chunks_doc ON chunks(doc_id)');
      await db.execute('''
        CREATE TABLE categories(
          name TEXT PRIMARY KEY,
          created_at INTEGER NOT NULL
        )''');
      await db.execute('''
        CREATE TABLE meta(
          key TEXT PRIMARY KEY,
          value TEXT NOT NULL
        )''');
    }));
    final vec = Float32List.fromList([1, 0, 0, 0]);
    await v2.insert('categories', {'name': '未分类', 'created_at': 0});
    await v2.insert('categories', {'name': '历史', 'created_at': 1});
    await v2.insert('meta', {'key': 'vector_dim', 'value': '4'});
    await v2.insert('documents', {
      'id': 'doc-v2',
      'name': '旧文档.txt',
      'format': 'txt',
      'chunk_count': 1,
      'ingested_at': 1700000000000,
      'content': Uint8List.fromList([1, 2, 3]),
      'category': '历史',
    });
    await v2.insert('chunks', {
      'doc_id': 'doc-v2',
      'chunk_index': 0,
      'text': '旧分块内容',
      'vector': vec.buffer.asUint8List(),
    });
    await v2.close();

    final store = await VectorStore.openFile(path);
    addTearDown(store.close);

    final docs = await store.documents();
    expect(docs.single.name, '旧文档.txt');
    expect(docs.single.category, '历史', reason: '旧分类保持不变');
    expect(await store.categories(), ['未分类', '历史']);
    expect(await store.getMeta('vector_dim'), '4');
    final hits = await store.search(Float32List.fromList([1, 0, 0, 0]));
    expect(hits.single.chunkText, '旧分块内容');

    // 新表可写可读：费用统计从新记录起算
    await store.addUsage(
      model: 'deepseek-flash',
      promptTokens: 100,
      completionTokens: 20,
      cost: 0.0003,
      at: DateTime(2026, 12, 25, 10),
    );
    final summary = await store.usageSummary();
    expect(summary.calls, 1);
    expect(summary.promptTokens, 100);
    expect(summary.completionTokens, 20);
    expect(summary.estimatedCost, closeTo(0.0003, 1e-9));
    expect(summary.unpricedCalls, 0);
  });

  test('usageSummary：今日零点边界、累计与未知价格计数', () async {
    final store = await openTestStore();
    addTearDown(store.close);
    final now = DateTime(2026, 12, 25, 12);
    final todayStart = DateTime(2026, 12, 25);
    await store.addUsage(
      model: 'deepseek-flash',
      promptTokens: 100,
      completionTokens: 10,
      cost: 0.1,
      at: DateTime(2026, 12, 24, 23, 59, 59),
    );
    await store.addUsage(
      model: 'deepseek-flash',
      promptTokens: 200,
      completionTokens: 20,
      cost: 0.2,
      at: now,
    );
    await store.addUsage(
      model: 'mystery-model',
      promptTokens: 300,
      completionTokens: 30,
      cost: null,
      at: now,
    );

    final today = await store.usageSummary(since: todayStart);
    expect(today.calls, 2);
    expect(today.promptTokens, 500);
    expect(today.completionTokens, 50);
    expect(today.estimatedCost, closeTo(0.2, 1e-9),
        reason: '未定价记录不参与金额累计');
    expect(today.unpricedCalls, 1, reason: 'UI 据此只显 token 不显金额');

    final total = await store.usageSummary();
    expect(total.calls, 3);
    expect(total.promptTokens, 600);
    expect(total.estimatedCost, closeTo(0.3, 1e-9));
    expect(total.unpricedCalls, 1);
  });
}
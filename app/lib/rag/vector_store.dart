import 'dart:typed_data';

import 'package:sqflite/sqflite.dart';

import 'models.dart';

/// 用量汇总（US-25）：今日 / 累计费用行展示用。
typedef UsageSummary = ({
  int calls,
  int promptTokens,
  int completionTokens,
  double estimatedCost,
  int unpricedCalls,
});

/// 向量存储接缝：SQLite 封装（upsert/search/deleteByDoc）。
/// 检索为暴力余弦（规格书：2–5 万分块规模不需要 HNSW）。
/// 只依赖 sqflite，不接触 nobodywho。
///
/// v2 schema：documents.category（分类标签）+ categories（分类表）+
/// meta（索引元数据：嵌入模型标识与向量维度，换模型 stale 检测用）。
class VectorStore {
  VectorStore._(this._db);

  final Database _db;

  static const int schemaVersion = 3;
  static const String defaultCategory = '未分类';

  /// 打开（或创建）持久化库。生产用；v1 旧库自动升级。
  static Future<VectorStore> openFile(String path) async {
    final db = await openDatabase(
      path,
      version: schemaVersion,
      onCreate: _createSchema,
      // 全部 IF NOT EXISTS + 幂等列检查，可重入
      onUpgrade: (db, oldVersion, newVersion) => _createSchema(db, newVersion),
    );
    return VectorStore._(db);
  }

  /// 用已打开的 Database 构造（测试注入 ffi 内存库）。
  static Future<VectorStore> fromDatabase(Database db) async {
    await _createSchema(db, schemaVersion);
    return VectorStore._(db);
  }

  static Future<void> _createSchema(Database db, int version) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS documents(
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        format TEXT NOT NULL,
        chunk_count INTEGER NOT NULL,
        ingested_at INTEGER NOT NULL,
        content BLOB
      )''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS chunks(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        doc_id TEXT NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
        chunk_index INTEGER NOT NULL,
        text TEXT NOT NULL,
        vector BLOB NOT NULL
      )''');
    await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_chunks_doc ON chunks(doc_id)');
    await _addV2(db);
    await _addV3(db);
  }

  /// v2 增量（幂等）：分类列 + 分类表 + 元数据表。
  /// 旧库升级时既有文档自动归「未分类」，向量不受影响。
  static Future<void> _addV2(Database db) async {
    final cols = await db.rawQuery('PRAGMA table_info(documents)');
    if (!cols.any((c) => c['name'] == 'category')) {
      await db.execute(
          "ALTER TABLE documents ADD COLUMN category TEXT NOT NULL DEFAULT '$defaultCategory'");
    }
    await db.execute('''
      CREATE TABLE IF NOT EXISTS categories(
        name TEXT PRIMARY KEY,
        created_at INTEGER NOT NULL
      )''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS meta(
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )''');
    await db.insert(
      'categories',
      {'name': defaultCategory, 'created_at': 0},
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  /// v3 增量（幂等，ADR-0009）：云端用量账本，仅加表不动旧数据。
  /// cost 为 NULL 表示未知价格模型（只记 token，不参与金额累计）。
  static Future<void> _addV3(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS usage_log(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        ts INTEGER NOT NULL,
        model TEXT NOT NULL,
        prompt_tokens INTEGER NOT NULL,
        completion_tokens INTEGER NOT NULL,
        cost REAL
      )''');
    await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_usage_ts ON usage_log(ts)');
  }

  /// 原子写入一份文档及其分块向量。[content] 为原始文件字节，供全量重建索引。
  Future<void> addDocument(
    DocumentRecord doc,
    List<Chunk> chunks,
    List<Float32List> vectors, {
    Uint8List? content,
  }) async {
    assert(chunks.length == vectors.length);
    await _db.transaction((txn) async {
      await txn.insert('documents', {
        'id': doc.id,
        'name': doc.name,
        'format': doc.format.name,
        'chunk_count': chunks.length,
        'ingested_at': doc.ingestedAt.millisecondsSinceEpoch,
        'content': content,
        'category': doc.category,
      });
      await _insertChunks(txn, doc.id, chunks, vectors);
    });
  }

  static Future<void> _insertChunks(
    Transaction txn,
    String docId,
    List<Chunk> chunks,
    List<Float32List> vectors,
  ) async {
    for (var i = 0; i < chunks.length; i++) {
      await txn.insert('chunks', {
        'doc_id': docId,
        'chunk_index': chunks[i].index,
        'text': chunks[i].text,
        'vector': vectors[i].buffer.asUint8List(),
      });
    }
  }

  /// 清空某文档的分块（保留文档记录与原文），重建索引用。
  Future<void> clearChunks(String docId) async {
    await _db.transaction((txn) async {
      await txn.delete('chunks', where: 'doc_id = ?', whereArgs: [docId]);
      await txn.update('documents', {'chunk_count': 0},
          where: 'id = ?', whereArgs: [docId]);
    });
  }

  /// 用新分块替换某文档的旧分块（原子），并更新 chunk_count。重建索引用。
  Future<void> replaceChunks(
    String docId,
    List<Chunk> chunks,
    List<Float32List> vectors,
  ) async {
    assert(chunks.length == vectors.length);
    await _db.transaction((txn) async {
      await txn.delete('chunks', where: 'doc_id = ?', whereArgs: [docId]);
      await _insertChunks(txn, docId, chunks, vectors);
      await txn.update('documents', {'chunk_count': chunks.length},
          where: 'id = ?', whereArgs: [docId]);
    });
  }

  /// 读取所有带原文的文档（记录 + 原始字节），供全量重建索引。
  Future<List<({DocumentRecord doc, Uint8List bytes})>>
      documentsWithContent() async {
    final rows = await _db.query('documents',
        where: 'content IS NOT NULL', orderBy: 'ingested_at ASC');
    return [
      for (final r in rows)
        (
          doc: _docFromRow(r),
          bytes: r['content'] as Uint8List,
        ),
    ];
  }

  static DocumentRecord _docFromRow(Map<String, Object?> r) => DocumentRecord(
        id: r['id'] as String,
        name: r['name'] as String,
        format: DocFormat.values.byName(r['format'] as String),
        chunkCount: r['chunk_count'] as int,
        ingestedAt:
            DateTime.fromMillisecondsSinceEpoch(r['ingested_at'] as int),
        category: (r['category'] as String?) ?? defaultCategory,
      );

  /// BLOB → Float32List。真机 sqflite 返回的 Uint8List 是共享缓冲区的视图，
  /// offsetInBytes 任意（实测 278），直接 Float32List.view 会因未对齐抛
  /// RangeError；先拷贝到对齐的新缓冲区再建视图。
  static Float32List decodeVector(Uint8List blob) {
    final aligned = Uint8List.fromList(blob);
    return aligned.buffer.asFloat32List(0, aligned.length ~/ 4);
  }

  /// 暴力余弦检索 top-k，按分数降序。
  /// [category] 非空时先按分类过滤（v2 P3：分类是元数据标签，不经过嵌入模型）。
  Future<List<SearchHit>> search(
    Float32List query, {
    int topK = 5,
    String? category,
  }) async {
    final rows = await _db.rawQuery(
      '''
      SELECT c.doc_id, c.chunk_index, c.text, c.vector, d.name
      FROM chunks c JOIN documents d ON d.id = c.doc_id
      ${category != null ? 'WHERE d.category = ?' : ''}
      ''',
      category != null ? [category] : [],
    );
    final hits = <SearchHit>[];
    for (final row in rows) {
      final blob = row['vector'] as Uint8List;
      final vec = decodeVector(blob);
      final score = cosineSimilarity(query, vec);
      hits.add(SearchHit(
        docId: row['doc_id'] as String,
        documentName: row['name'] as String,
        chunkIndex: row['chunk_index'] as int,
        chunkText: row['text'] as String,
        score: score,
      ));
    }
    hits.sort((a, b) => b.score.compareTo(a.score));
    return hits.take(topK).toList();
  }

  Future<List<DocumentRecord>> documents() async {
    final rows = await _db.query('documents', orderBy: 'ingested_at DESC');
    return [for (final r in rows) _docFromRow(r)];
  }

  /// 删除文档级联删除其分块与向量（US-4）。
  Future<void> deleteByDoc(String docId) async {
    await _db.transaction((txn) async {
      await txn.delete('chunks', where: 'doc_id = ?', whereArgs: [docId]);
      await txn.delete('documents', where: 'id = ?', whereArgs: [docId]);
    });
  }

  Future<int> chunkCount() async {
    final r = await _db.rawQuery('SELECT COUNT(*) AS n FROM chunks');
    return r.first['n'] as int;
  }

  /// 一键清空知识库（US-10）：原子清空分块与文档记录。分类表保留。
  Future<void> clearAll() async {
    await _db.transaction((txn) async {
      await txn.delete('chunks');
      await txn.delete('documents');
    });
  }

  // ---- 分类管理（v2 P3）----

  /// 全部分类名（「未分类」恒在最前，其余按创建时间）。
  Future<List<String>> categories() async {
    final rows = await _db.query('categories', orderBy: 'created_at ASC');
    return [for (final r in rows) r['name'] as String];
  }

  Future<void> addCategory(String name) async {
    await _db.insert(
      'categories',
      {'name': name, 'created_at': DateTime.now().millisecondsSinceEpoch},
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  /// 重命名分类：其下文档跟随迁移（原子）。
  Future<void> renameCategory(String oldName, String newName) async {
    await _db.transaction((txn) async {
      await txn.update('categories', {'name': newName},
          where: 'name = ?', whereArgs: [oldName]);
      await txn.update('documents', {'category': newName},
          where: 'category = ?', whereArgs: [oldName]);
    });
  }

  /// 删除分类：其下文档归「未分类」，不删文档。「未分类」不可删。
  Future<void> deleteCategory(String name) async {
    if (name == defaultCategory) return;
    await _db.transaction((txn) async {
      await txn.update('documents', {'category': defaultCategory},
          where: 'category = ?', whereArgs: [name]);
      await txn.delete('categories', where: 'name = ?', whereArgs: [name]);
    });
  }

  /// 移动文档到分类：纯元数据更新，向量不变，无需重新嵌入。
  Future<void> setDocCategory(String docId, String category) async {
    await _db.update('documents', {'category': category},
        where: 'id = ?', whereArgs: [docId]);
  }

  // ---- 索引元数据（v2 P2：换嵌入模型 stale 检测）----

  Future<String?> getMeta(String key) async {
    final rows =
        await _db.query('meta', where: 'key = ?', whereArgs: [key]);
    return rows.firstOrNull?['value'] as String?;
  }

  Future<void> setMeta(String key, String value) async {
    await _db.insert(
      'meta',
      {'key': key, 'value': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  // ---- 云端用量（v3，ADR-0009）----

  /// 记一条云端用量；未知价格模型 [cost] 传 null。
  Future<void> addUsage({
    required String model,
    required int promptTokens,
    required int completionTokens,
    double? cost,
    DateTime? at,
  }) async {
    await _db.insert('usage_log', {
      'ts': (at ?? DateTime.now()).millisecondsSinceEpoch,
      'model': model,
      'prompt_tokens': promptTokens,
      'completion_tokens': completionTokens,
      'cost': cost,
    });
  }

  /// 用量汇总（US-25）：[since] 非空则只统计 ts >= since（今日=本地零点）；
  /// [unpricedCalls] > 0 说明存在未知价格记录，UI 只显 token 不显金额。
  Future<UsageSummary> usageSummary({DateTime? since}) async {
    final where = since != null ? 'WHERE ts >= ?' : '';
    final args = since != null
        ? <Object>[since.millisecondsSinceEpoch]
        : const <Object>[];
    final rows = await _db.rawQuery(
      'SELECT COUNT(*) AS calls, '
      "COALESCE(SUM(prompt_tokens), 0) AS prompt, "
      "COALESCE(SUM(completion_tokens), 0) AS completion, "
      "COALESCE(SUM(cost), 0) AS cost, "
      'COALESCE(SUM(CASE WHEN cost IS NULL THEN 1 ELSE 0 END), 0) AS unpriced '
      'FROM usage_log $where',
      args,
    );
    final r = rows.first;
    return (
      calls: (r['calls'] as num?)?.toInt() ?? 0,
      promptTokens: (r['prompt'] as num?)?.toInt() ?? 0,
      completionTokens: (r['completion'] as num?)?.toInt() ?? 0,
      estimatedCost: ((r['cost'] as num?) ?? 0).toDouble(),
      unpricedCalls: (r['unpriced'] as num?)?.toInt() ?? 0,
    );
  }

  Future<void> close() => _db.close();
}
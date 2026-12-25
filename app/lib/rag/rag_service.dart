import 'dart:async';
import 'dart:typed_data';

import 'chunker.dart';
import 'document_parser.dart';
import 'model_gateway.dart';
import 'models.dart';
import 'pricing.dart';
import 'token_budget.dart';
import 'vector_store.dart';

/// 解析+分块步骤的执行器：默认同步直跑（纯 Dart 测试）；
/// 生产注入 Flutter compute，把 CPU 密集的解析放后台 isolate（US-3）。
typedef ParseRunner = Future<R> Function<M, R>(
    FutureOr<R> Function(M) fn, M message);

/// 最高接缝（规格书 §5）：ingest / ask / documents。
/// 编排 Parser → Chunker → Gateway → Store，自身不含 native 依赖。
class RagService {
  RagService({
    required this.gateway,
    required this.store,
    this.refusalThreshold = 0.3,
    this.topK = 5,
    this.contextSize = 8192,
    ParseRunner? parseRunner,
  }) : _parseRunner = parseRunner ?? _syncRunner;

  final ModelGateway gateway;
  final VectorStore store;
  final ParseRunner _parseRunner;

  static Future<R> _syncRunner<M, R>(
          FutureOr<R> Function(M) fn, M message) async =>
      fn(message);

  /// 拒答相似度阈值（US-7；生产值实测标定）。
  final double refusalThreshold;
  final int topK;

  /// 模型上下文容量（ADR-0006 预算预检用）。
  final int contextSize;

  /// RAG 底线（ADR-0006/0007）：永远在 system 消息开头，
  /// 人设风格句只能追加在后，不可覆盖底线。
  static const baseSystemPrompt =
      '你是知识库问答助手。仅根据提供的资料回答问题，不要编造资料之外的内容。'
      '引用资料时在答案中使用 [编号] 标记。';

  /// 摄取：解析 → 分块 → 嵌入 → 入库（US-2/US-3）。
  /// [category] 为分类标签（v2 P3），纯元数据，不影响向量。
  Future<IngestResult> ingest({
    required String fileName,
    required Uint8List bytes,
    String category = VectorStore.defaultCategory,
  }) async {
    final format = DocumentParser.formatFromFileName(fileName);
    final chunks = await _parseRunner(
        (_) => Chunker.chunk(DocumentParser.parse(bytes, format), format),
        null);
    if (chunks.isEmpty) {
      throw const FormatException('文档没有可摄取的内容');
    }
    final vectors =
        await gateway.embedBatch([for (final c in chunks) c.text]);
    final doc = DocumentRecord(
      id: _newDocId(fileName),
      name: fileName,
      format: format,
      chunkCount: chunks.length,
      ingestedAt: DateTime.now(),
      category: category,
    );
    await store.addDocument(doc, chunks, vectors, content: bytes);
    await _recordIndexMeta(vectors.first.length);
    return IngestResult(docId: doc.id, chunkCount: chunks.length);
  }

  /// 全量重建索引（US-4）：对每份存了原文的文档重新 解析→分块→嵌入→替换分块。
  /// 用于分块/嵌入策略变更或索引损坏后的恢复。
  Future<void> rebuildIndex() async {
    final docs = await store.documentsWithContent();
    for (final entry in docs) {
      final chunks = await _parseRunner(
          (_) => Chunker.chunk(
              DocumentParser.parse(entry.bytes, entry.doc.format),
              entry.doc.format),
          null);
      final vectors =
          await gateway.embedBatch([for (final c in chunks) c.text]);
      await store.replaceChunks(entry.doc.id, chunks, vectors);
      if (vectors.isNotEmpty) await _recordIndexMeta(vectors.first.length);
    }
  }

  /// 记录索引元数据（v2 P2）：当前嵌入模型标识 + 向量维度。
  /// 换嵌入模型后 stale 检测与维度守卫的依据。
  Future<void> _recordIndexMeta(int dim) async {
    await store.setMeta('embed_model_path', gateway.embedModelId);
    await store.setMeta('vector_dim', '$dim');
  }

  /// 索引与当前嵌入模型不一致时返回提示文案；一致返回 null。
  Future<String?> _indexMismatch(int queryDim) async {
    final dimStr = await store.getMeta('vector_dim');
    final modelId = await store.getMeta('embed_model_path');
    if (dimStr != null && int.tryParse(dimStr) != queryDim) {
      return '嵌入模型已更换（向量维度不一致），请先在文档页重建索引。';
    }
    if (modelId != null && modelId != gateway.embedModelId) {
      return '嵌入模型已更换，请先在文档页重建索引。';
    }
    return null;
  }

  /// 会话问答（US-5/6/7 + ADR-0006）：
  /// 问题嵌入 → 检索（追问低分自动拼上一轮问题兜底）→ 容量预检 →
  /// 组装消息表（历史资料已剥离）→ 流式生成。
  /// [history] 为剥离资料后的纯 Q/A 轮次；[persona] 为回答风格句（ADR-0007）。
  Stream<AnswerEvent> ask(
    String question, {
    List<SessionTurn> history = const [],
    String persona = '',
    String? category,
  }) async* {
    final queryVec = await gateway.embed(question);

    // 维度守卫（v2 P2）：换嵌入模型后旧向量不可混用，明确提示重建而非崩溃。
    final mismatch = await _indexMismatch(queryVec.length);
    if (mismatch != null) {
      yield AnswerError(mismatch);
      return;
    }

    var hits = await store.search(queryVec, topK: topK, category: category);

    // 追问兜底（ADR-0006）：「它有多长？」单独嵌入会低分拒答；
    // 拼上一轮问题重嵌重试一次（一次嵌入，无额外 LLM 调用）。
    if (_belowThreshold(hits) && history.isNotEmpty) {
      final combined = '${history.last.question} $question';
      final retryVec = await gateway.embed(combined);
      final retryHits =
          await store.search(retryVec, topK: topK, category: category);
      if (!_belowThreshold(retryHits)) hits = retryHits;
    }

    if (_belowThreshold(hits)) {
      yield AnswerToken('知识库中未找到相关内容');
      yield AnswerDone(citations: const [], refused: true);
      return;
    }

    // 容量预检（ADR-0006）：预计超 90% 不发起生成，引导开启新对话。
    final projected = projectedUsage(
      history: history,
      materials: _formatMaterials(hits),
      question: question,
    );
    if (projected > contextSize * contextSafetyFactor) {
      yield AnswerContextFull(
          projectedTokens: projected, contextSize: contextSize);
      return;
    }

    final messages = buildMessages(
      question: question,
      hits: hits,
      history: history,
      persona: persona,
    );
    final answerBuf = StringBuffer();
    await for (final token in gateway.generate(messages)) {
      answerBuf.write(token);
      yield AnswerToken(token);
    }
    // ADR-0009/US-25：云端网关上报用量 → 估算费用并落账本；本地不记不显。
    TokenUsage? usage;
    final reporting = gateway is UsageReporting
        ? gateway as UsageReporting
        : null;
    final reported = reporting?.lastUsage;
    if (reporting != null && reported != null) {
      final model = reporting.usageModelId;
      await store.addUsage(
        model: model,
        promptTokens: reported.promptTokens,
        completionTokens: reported.completionTokens,
        cost: estimateCost(model, reported),
      );
      usage = reported;
    }
    yield AnswerDone(
      citations: _parseCitations(answerBuf.toString(), hits),
      hits: hits,
      usage: usage,
    );
  }

  bool _belowThreshold(List<SearchHit> hits) =>
      hits.isEmpty || hits.first.score < refusalThreshold;

  /// 会话预算占用率（UI 指示器用，0=新对话，1=应开启新对话）。
  double contextUsage(List<SessionTurn> history) =>
      sessionUsageEstimate(history, topK: topK, contextSize: contextSize);

  /// 新对话：清空模型侧上下文（ADR-0006）。
  Future<void> resetSession() => gateway.resetSession();

  /// 组装消息表（ADR-0006，公开供测试断言）：
  /// system（底线+人设）→ 历史纯 Q/A → 当前轮「资料+问题」。
  /// 历史轮次不含资料卡——旧资料永不进入下一轮。
  List<ChatMessage> buildMessages({
    required String question,
    required List<SearchHit> hits,
    List<SessionTurn> history = const [],
    String persona = '',
  }) {
    final system = StringBuffer(baseSystemPrompt);
    final style = persona.trim();
    if (style.isNotEmpty) system.write('\n回答风格：$style');
    final messages = [ChatMessage(role: ChatRole.system, content: system.toString())];
    for (final t in history) {
      messages.add(ChatMessage(role: ChatRole.user, content: t.question));
      messages
          .add(ChatMessage(role: ChatRole.assistant, content: t.answer));
    }
    messages.add(ChatMessage(
      role: ChatRole.user,
      content: '${_formatMaterials(hits)}问题：$question\n答案：',
    ));
    return messages;
  }

  Future<List<DocumentRecord>> documents() => store.documents();

  Future<void> deleteDocument(String docId) => store.deleteByDoc(docId);

  /// 手动停止当前生成（US-9）。委托给 Gateway；流会提前收尾并照常发 AnswerDone。
  void stopGeneration() => gateway.stopGeneration();

  Future<void> dispose() => gateway.dispose();

  String _newDocId(String fileName) =>
      '${DateTime.now().microsecondsSinceEpoch}-${fileName.hashCode.toRadixString(16)}';

  /// 资料段格式：[n] （来源：文档名）+ 分块原文。
  /// FakeGateway 的回显正则依赖此格式，改动需同步测试。
  String _formatMaterials(List<SearchHit> hits) {
    final materials = StringBuffer();
    for (var i = 0; i < hits.length; i++) {
      materials.writeln('[${i + 1}] （来源：${hits[i].documentName}）');
      materials.writeln(hits[i].chunkText);
      materials.writeln();
    }
    return '资料：\n$materials';
  }

  /// 从答案文本解析 [n] 标记 → 对应检索分块（US-6）。
  List<Citation> _parseCitations(String answer, List<SearchHit> hits) {
    final seen = <int>{};
    final citations = <Citation>[];
    for (final m in RegExp(r'\[(\d+)\]').allMatches(answer)) {
      final marker = int.parse(m.group(1)!);
      if (marker < 1 || marker > hits.length || !seen.add(marker)) continue;
      final hit = hits[marker - 1];
      citations.add(Citation(
        marker: marker,
        docId: hit.docId,
        documentName: hit.documentName,
        chunkIndex: hit.chunkIndex,
        chunkText: hit.chunkText,
      ));
    }
    return citations;
  }
}
import 'dart:math' as math;
import 'dart:typed_data';

/// 知识源格式（规格书：PDF/DOCX/TXT/MD/CSV，文字层 PDF）
enum DocFormat { txt, md, csv, pdf, docx }

/// 解析产物：文档中的一个结构单元（段落/标题节/CSV 行组）。
/// 纯数据，无行为。
class TextBlock {
  const TextBlock(
    this.text, {
    this.headingPath,
    this.headerContext,
  });

  final String text;

  /// MD：所属标题层级，如 "安装指南 > 环境要求"
  final String? headingPath;

  /// CSV：行组对应的表头，如 "姓名,年龄,城市"
  final String? headerContext;
}

/// 分块：向量化与检索的基本单位（CONTEXT.md 术语）。
class Chunk {
  const Chunk({
    required this.text,
    required this.index,
    this.headingPath,
    this.headerContext,
  });

  final String text;
  final int index;
  final String? headingPath;
  final String? headerContext;
}

/// 检索命中：分块 + 来源 + 相似度分数。
class SearchHit {
  const SearchHit({
    required this.docId,
    required this.documentName,
    required this.chunkIndex,
    required this.chunkText,
    required this.score,
  });

  final String docId;
  final String documentName;
  final int chunkIndex;
  final String chunkText;
  final double score;
}

/// 引用：答案中 [n] 标记对应的来源（US-6 可核查）。
class Citation {
  const Citation({
    required this.marker,
    required this.docId,
    required this.documentName,
    required this.chunkIndex,
    required this.chunkText,
  });

  final int marker;
  final String docId;
  final String documentName;
  final int chunkIndex;
  final String chunkText;
}

/// 聊天消息角色（纯 Dart，与 nobodywho Message 解耦，ADR-0006）。
enum ChatRole { system, user, assistant }

/// 聊天消息：RagService 组装消息表的单元。
class ChatMessage {
  const ChatMessage({required this.role, required this.content});

  final ChatRole role;
  final String content;
}

/// 会话轮次：只存剥离资料后的问题 + 答案（ADR-0006）。
/// 资料卡不进历史，避免上下文被重复资料塞满、旧 [n] 标记错挂。
class SessionTurn {
  const SessionTurn({required this.question, required this.answer});

  final String question;
  final String answer;
}

/// 云端返回的用量（OpenAI 兼容的 usage 字段）。
class TokenUsage {
  const TokenUsage({required this.promptTokens, required this.completionTokens});

  final int promptTokens;
  final int completionTokens;

  int get totalTokens => promptTokens + completionTokens;
}

/// 问答事件流（US-5 流式 + US-6 引用 + US-7 拒答）。
sealed class AnswerEvent {}

class AnswerToken extends AnswerEvent {
  AnswerToken(this.text);
  final String text;
}

class AnswerDone extends AnswerEvent {
  AnswerDone({
    required this.citations,
    this.refused = false,
    this.hits = const [],
    this.usage,
  });
  final List<Citation> citations;
  final bool refused;

  /// 本轮全部检索命中（含分数），供 UI 展示 context（v2 P1）。
  final List<SearchHit> hits;

  /// 云端本轮 token 用量（US-25）；本地模型不产生 → null。
  final TokenUsage? usage;
}

/// 上下文容量将满（ADR-0006）：不发起生成，引导开启新对话。
class AnswerContextFull extends AnswerEvent {
  AnswerContextFull({required this.projectedTokens, required this.contextSize});
  final int projectedTokens;
  final int contextSize;
}

class AnswerError extends AnswerEvent {
  AnswerError(this.message);
  final String message;
}

/// 摄取结果。
class IngestResult {
  const IngestResult({
    required this.docId,
    required this.chunkCount,
  });

  final String docId;
  final int chunkCount;
}

/// 文档管理条目（US-4）。
class DocumentRecord {
  const DocumentRecord({
    required this.id,
    required this.name,
    required this.format,
    required this.chunkCount,
    required this.ingestedAt,
    this.category = '未分类',
  });

  final String id;
  final String name;
  final DocFormat format;
  final int chunkCount;
  final DateTime ingestedAt;

  /// 分类标签（v2 P3）：检索过滤用元数据，改分类不需重新嵌入。
  final String category;
}

/// 余弦相似度（纯函数；VectorStore 与测试共用，不依赖 nobodywho）。
double cosineSimilarity(Float32List a, Float32List b) {
  assert(a.length == b.length, '向量维度必须一致');
  var dot = 0.0, na = 0.0, nb = 0.0;
  for (var i = 0; i < a.length; i++) {
    dot += a[i] * b[i];
    na += a[i] * a[i];
    nb += b[i] * b[i];
  }
  if (na == 0 || nb == 0) return 0;
  return dot / (math.sqrt(na) * math.sqrt(nb));
}
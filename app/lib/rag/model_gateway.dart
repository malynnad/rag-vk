import 'dart:typed_data';

import 'models.dart';

/// 模型接缝（规格书 §5）：全部 native 风险隔离在此接口后。
/// 生产实现 NobodyWhoGateway 是唯一接触 nobodywho 的代码；
/// 测试用 FakeGateway 提供确定性向量与回答。
abstract interface class ModelGateway {
  /// 单文本向量化。
  Future<Float32List> embed(String text);

  /// 批量向量化（摄取管道用），返回顺序与输入一致。
  Future<List<Float32List>> embedBatch(List<String> texts);

  /// 流式生成（US-5；ADR-0006 消息表驱动）。
  /// 消息表为完整会话：system + 历史纯 Q/A + 当前轮资料与问题。
  Stream<String> generate(List<ChatMessage> messages);

  /// 新对话：清空模型侧会话上下文（ADR-0006）。
  Future<void> resetSession();

  /// 当前嵌入模型标识（生产为文件路径），用于索引 stale 检测（v2 P2）。
  String get embedModelId;

  /// 手动停止生成（US-9）。
  void stopGeneration();

  Future<void> dispose();
}

/// 可选用量上报：云端网关实现它，本地网关没有这个概念。
/// RagService 收尾时据此估算费用并写 usage_log（ADR-0009）。
abstract interface class UsageReporting {
  /// 最近一次生成的用量；失败/未返回时为 null。
  TokenUsage? get lastUsage;

  /// 产生该用量的模型名（云端为 settings.cloudModel）。
  String get usageModelId;
}
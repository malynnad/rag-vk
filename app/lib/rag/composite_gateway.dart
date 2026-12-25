import 'dart:typed_data';

import 'cloud_gateway.dart';
import 'model_gateway.dart';
import 'models.dart';

/// 云端生成后端（ADR-0009）：嵌入仍走本地 nobodywho，生成走 CloudGateway。
/// 对 RagService 暴露同一个 ModelGateway 接缝，并转发用量上报。
class CompositeGateway implements ModelGateway, UsageReporting {
  CompositeGateway({
    required this.embedder,
    required this.cloud,
  });

  /// 本地网关（生产为 loadChat: false 的 NobodyWhoGateway，仅加载 encoder）。
  final ModelGateway embedder;
  final CloudGateway cloud;

  @override
  String get embedModelId => embedder.embedModelId;

  @override
  Future<Float32List> embed(String text) => embedder.embed(text);

  @override
  Future<List<Float32List>> embedBatch(List<String> texts) =>
      embedder.embedBatch(texts);

  @override
  Future<void> resetSession() => embedder.resetSession();

  @override
  Stream<String> generate(List<ChatMessage> messages) =>
      cloud.generate(messages);

  @override
  void stopGeneration() => cloud.stopGeneration();

  @override
  TokenUsage? get lastUsage => cloud.lastUsage;

  @override
  String get usageModelId => cloud.usageModelId;

  @override
  Future<void> dispose() async {
    await cloud.dispose();
    await embedder.dispose();
  }
}

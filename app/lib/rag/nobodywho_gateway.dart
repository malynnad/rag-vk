import 'dart:typed_data';

import 'package:nobodywho/nobodywho.dart' as nw;

import 'model_gateway.dart';
import 'models.dart';

/// 生产 Gateway（规格书 §5）：唯一接触 nobodywho 的代码。
/// 加载/OOM/后端差异等 native 不确定性全部关在这个接缝里。
class NobodyWhoGateway implements ModelGateway {
  NobodyWhoGateway({
    required this.chatModelPath,
    required this.embedModelPath,
    this.useGpu = true, // ADR-0005 修订：默认 Vulkan GPU（长提示下比 CPU 快约 2 倍）
    this.contextSize = 8192,
    this.loadChat = true,
    this.onLoadProgress,
  });

  /// system 提示；每轮 complete() 的消息表首条 system 消息会覆盖它
  /// （RagService 组装 RAG 底线 + 人设，ADR-0006/0007）。
  static const systemPrompt = '你是一个知识库问答助手。根据提供的资料回答问题，答案要简洁。';

  final String chatModelPath;
  final String embedModelPath;
  final bool useGpu;
  final int contextSize;

  /// ADR-0009：云端模式下只加载 encoder，不白载 5.23 GB 生成权重。
  final bool loadChat;
  final void Function(String stage)? onLoadProgress;

  nw.Encoder? _encoder;
  nw.Chat? _chat;
  Future<void>? _loading;

  /// 完成加载的判定：loadChat=false 时只要求 encoder。
  bool get loaded => _encoder != null && (!loadChat || _chat != null);

  @override
  String get embedModelId => embedModelPath;

  /// 并发安全的幂等加载；失败后清空缓存的 Future，允许重试。
  Future<void> ensureLoaded() {
    return _loading ??= _load().catchError((Object e) {
      _loading = null;
      throw e;
    });
  }

  Future<void> _load() async {
    onLoadProgress?.call('加载嵌入模型…');
    _encoder =
        await nw.Encoder.fromPath(modelPath: embedModelPath, useGpu: useGpu);
    if (loadChat) {
      onLoadProgress?.call('加载生成模型…');
      _chat = await nw.Chat.fromPath(
        modelPath: chatModelPath,
        contextSize: contextSize,
        useGpu: useGpu,
        // 官方推荐关思考的方式（setAllowThinking 已 deprecated）
        templateVariables: const {'enable_thinking': false},
        systemPrompt: systemPrompt,
        // ADR-0006：上下文满时报错而非静默遗忘旧轮；
        // 容量由 Dart 侧预算预检 + 提示开启新对话管理。
        contextShift: const nw.ContextShiftOptions(enabled: false),
      );
    }
    onLoadProgress?.call('模型就绪');
  }

  @override
  Future<Float32List> embed(String text) async {
    await ensureLoaded();
    return _encoder!.encode(text: text);
  }

  @override
  Future<List<Float32List>> embedBatch(List<String> texts) async {
    await ensureLoaded();
    return _encoder!.encodeBatch(texts: texts);
  }

  @override
  Stream<String> generate(List<ChatMessage> messages) async* {
    // 编程错误：loadChat=false 的网关只负责嵌入，生成应走 CompositeGateway。
    if (!loadChat) {
      throw StateError('loadChat=false 的本地网关不支持生成（云端模式请用 CompositeGateway）');
    }
    await ensureLoaded();
    // ADR-0006：整表替换历史并续写。消息表由 RagService 组装：
    // system（底线+人设）→ 历史纯 Q/A（资料已剥离）→ 当前轮资料+问题。
    final nwMessages = [
      for (final m in messages)
        switch (m.role) {
          ChatRole.system => nw.systemMessage(m.content),
          ChatRole.user => nw.userMessage(m.content),
          ChatRole.assistant => nw.assistantMessage(m.content),
        },
    ];
    // nobodywho 7.0：complete 返回 Future<TokenStream>（先 prefill 再出流）。
    yield* await _chat!.complete(nwMessages);
  }

  @override
  Future<void> resetSession() async {
    await _chat?.resetContext(systemPrompt: systemPrompt, tools: const []);
  }

  @override
  void stopGeneration() => _chat?.stopGeneration();

  @override
  Future<void> dispose() async {
    // Rust 侧由 GC finalizer 回收；置空引用使其可回收
    _chat = null;
    _encoder = null;
    _loading = null;
  }
}
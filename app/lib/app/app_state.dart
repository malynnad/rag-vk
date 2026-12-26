import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:nobodywho/nobodywho.dart' as nw;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../rag/cloud_gateway.dart';
import '../rag/composite_gateway.dart';
import '../rag/model_catalog.dart';
import '../rag/model_downloader.dart';
import '../rag/model_gateway.dart';
import '../rag/models.dart';
import '../rag/nobodywho_gateway.dart';
import '../rag/rag_service.dart';
import '../rag/secret_store.dart';
import '../rag/vector_store.dart';
import 'backend_policy.dart';
import 'settings.dart';

/// 摄取队列任务状态（US-2/US-3：逐文件进度，单文件失败不阻塞队列）。
enum IngestStatus { queued, running, done, failed }

class IngestTask {
  IngestTask(this.fileName);
  final String fileName;
  IngestStatus status = IngestStatus.queued;
  String? message;
  int chunkCount = 0;
}

class ModelFile {
  ModelFile(this.path, this.size);
  final String path;
  final int size;
  String get name => p.basename(path);
}

/// App 控制器：设置、模型准备、摄取队列、文档管理的唯一状态源。
/// UI 经 AppStateScope 监听；RagService 接缝保持可测试。
class AppState extends ChangeNotifier {
  AppSettings settings = AppSettings();
  String modelsDirPath = '';
  final modelFiles = <ModelFile>[];
  final ingestQueue = <IngestTask>[];
  List<DocumentRecord> docs = [];
  bool rebuilding = false;
  String loadStage = '';
  String? loadError;
  double? downloadProgress;
  String? downloadLabel;

  /// 正在下载的候选目录 URL（v2 圆环进度）：供设置页定位"哪一行"显示圆环。
  /// 下载开始即置、结束清空；null 表示当前无下载。
  String? downloadingUrl;

  /// 分类列表（v2 P3）；「未分类」恒在首位。
  List<String> categories = [VectorStore.defaultCategory];

  /// 索引元数据（v2 P2）：建索引时使用的嵌入模型与维度。
  String? indexEmbedModel;
  int? indexDim;

  /// mac 外壳「文件」菜单 → 页面的动作总线（改造阶段 2）。
  /// 页面订阅后执行各自主动作；递增计数即触发一次。
  final newConversationBus = ValueNotifier<int>(0);
  final importDocsBus = ValueNotifier<int>(0);

  String _supportDir = '';
  VectorStore? _store;
  NobodyWhoGateway? _localGateway;
  ModelGateway? _gateway;
  RagService? _service;

  /// 当前已组装服务实际使用的后端（null=未组装）。
  bool? _serviceCloud;

  /// 云端 API Key（内存态；持久化在 SecretStore，绝不进 settings.json）。
  String cloudApiKey = '';

  /// 安全存储读写出错时的人话提示（显式报错，不降级明文落盘）。
  String? cloudKeyError;

  /// SecretStore 键名。
  static const String cloudApiKeyStorageKey = 'cloud_api_key';

  SecretStore? _secretStore;
  SecretStore get secretStore => _secretStore ??= SecureSecretStore();

  /// 用量账本版本号：每轮云端回答落账后递增，设置页据此刷新今日/累计。
  int usageVersion = 0;

  @visibleForTesting
  set debugSecretStore(SecretStore store) => _secretStore = store;

  /// US-1 下载源：魔搭（ModelScope）直链（2026-12-25 复核支持 Range/206，
  /// 替代不稳定的 hf-mirror）；下载走 [ModelDownloader]（Range 续传 + SHA-256）。
  static const chatModelUrl =
      'https://www.modelscope.cn/models/unsloth/Qwen3.5-9B-GGUF/resolve/master/Qwen3.5-9B-Q4_K_M.gguf';
  static const embedModelUrl =
      'https://www.modelscope.cn/models/Qwen/Qwen3-Embedding-0.6B-GGUF/resolve/master/Qwen3-Embedding-0.6B-Q8_0.gguf';

  bool get _embedModelReady =>
      settings.embedModelPath != null &&
      File(settings.embedModelPath!).existsSync();

  bool get _chatModelReady =>
      settings.chatModelPath != null &&
      File(settings.chatModelPath!).existsSync();

  /// 本地双模型文件都在（本地后端就绪条件）。
  bool get modelsReady => _embedModelReady && _chatModelReady;

  /// 云端是否实际生效：选云端且 key 非空；否则运行时按本地执行（US-20）。
  bool get cloudActive =>
      cloudActiveFor(backend: settings.backend, apiKey: cloudApiKey);

  /// 当前后端是否就绪（US-23）：本地需双模型；云端需嵌入模型 + key。
  bool get ready => readyFor(
    backend: settings.backend,
    apiKey: cloudApiKey,
    embedModelReady: _embedModelReady,
    chatModelReady: _chatModelReady,
  );

  /// 首启模型准备页（US-1）；确认后直达主页（选云端时无需本地生成模型）。
  /// 「稍后配置，先进入」（同 RAGchat）：skipModelSetup 为真时无需模型，
  /// 先看界面，之后在设置/模型准备页再补。
  bool get entered =>
      settings.confirmed && (ready || settings.skipModelSetup);

  /// 是否具备问答/导入所需的服务：当前后端就绪，或测试注入了 Fake 服务。
  bool get hasService => ready || debugServiceFactory != null;

  bool get gatewayLoaded => _localGateway?.loaded ?? false;

  Future<void> init() async {
    _supportDir = (await getApplicationSupportDirectory()).path;
    settings = await AppSettings.load(_supportDir);
    try {
      cloudApiKey = (await secretStore.read(cloudApiKeyStorageKey)) ?? '';
      cloudKeyError = null;
    } catch (e) {
      cloudApiKey = '';
      cloudKeyError = '读取 API Key 失败：$e';
    }
    _store = await VectorStore.openFile(p.join(_supportDir, 'rag.db'));
    final ext = await getExternalStorageDirectory();
    modelsDirPath = p.join(ext!.path, 'models');
    await rescanModels();
    if (settings.chatModelPath == null || settings.embedModelPath == null) {
      _autoAssign();
    }
    await refreshDocs();
    await refreshCategories();
    await _refreshIndexMeta();
    notifyListeners();
  }

  /// 索引是否因更换嵌入模型而过期（v2 P2）：需全量重建才能问答。
  bool get indexStale =>
      indexEmbedModel != null && settings.embedModelPath != indexEmbedModel;

  Future<void> _refreshIndexMeta() async {
    indexEmbedModel = await _store!.getMeta('embed_model_path');
    final d = await _store!.getMeta('vector_dim');
    indexDim = d == null ? null : int.tryParse(d);
  }

  Future<void> refreshCategories() async {
    categories = await _store!.categories();
    notifyListeners();
  }

  /// 回答风格（ADR-0007）：预设解析为风格句；default 为空（底线已含简洁要求）。
  String get activePersona {
    switch (settings.personaId) {
      case 'plain':
        return '用通俗易懂的白话讲解，可以打生活中的比喻。';
      case 'rigorous':
        return '用严谨的书面语回答，逐条引用资料，注明依据。';
      case 'custom':
        return settings.customPersona.trim();
      default:
        return '';
    }
  }

  Future<void> updatePersona({String? id, String? custom}) async {
    if (id != null) settings.personaId = id;
    if (custom != null) settings.customPersona = custom;
    await settings.save(_supportDir);
    notifyListeners();
  }

  /// 扫描手动导入目录 + nobodywho 下载缓存（US-1 两条来源）。
  Future<void> rescanModels() async {
    final found = <String, int>{};
    final dir = Directory(modelsDirPath);
    if (dir.existsSync()) {
      for (final f in dir.listSync()) {
        if (f is File && f.path.endsWith('.gguf')) {
          found[f.path] = f.lengthSync();
        }
      }
    }
    // 原生缓存扫描在纯 Dart 测试环境不可用；失败时不阻塞本地目录扫描结果。
    try {
      for (final (path, size) in nw.getCachedModels()) {
        found[path] = size.toInt();
      }
    } catch (_) {
      // 忽略：宿主测试无 nobodywho 原生库。
    }
    modelFiles
      ..clear()
      ..addAll(found.entries.map((e) => ModelFile(e.key, e.value)));
    modelFiles.sort((a, b) => a.name.compareTo(b.name));
    notifyListeners();
  }

  /// 文件名启发式预选角色：含 embed → 嵌入；其余最大文件 → 生成。
  void _autoAssign() {
    settings.embedModelPath ??= modelFiles
        .where((f) => f.name.toLowerCase().contains('embed'))
        .map((f) => f.path)
        .firstOrNull;
    settings.chatModelPath ??= modelFiles
        .where((f) => f.path != settings.embedModelPath)
        .fold<ModelFile?>(
          null,
          (big, f) => big == null || f.size > big.size ? f : big,
        )
        ?.path;
  }

  /// 按角色过滤可选模型（v2 bugfix）：与 [_autoAssign] 同一文件名启发式
  /// （含 embed → 嵌入，其余 → 生成），避免把嵌入模型选成生成模型、反之亦然。
  List<ModelFile> filesForRole({required bool isChat}) {
    return modelFiles.where((f) {
      final isEmbed = f.name.toLowerCase().contains('embed');
      return isChat ? !isEmbed : isEmbed;
    }).toList();
  }

  Future<void> confirmModels() async {
    settings.confirmed = true;
    settings.skipModelSetup = false;
    // 先 notify 再落盘：进入态立即生效，不被磁盘 IO 延迟。
    notifyListeners();
    await settings.save(_supportDir);
  }

  /// 「稍后配置，先进入」：没有模型也先进主界面，模型页从设置里再打开。
  Future<void> skipModelSetup() async {
    settings.confirmed = true;
    settings.skipModelSetup = true;
    notifyListeners();
    await settings.save(_supportDir);
  }

  /// 模型准备页角色指派（US-1）。
  void assignModel({required bool isChat, required String? path}) {
    if (isChat) {
      settings.chatModelPath = path;
    } else {
      settings.embedModelPath = path;
    }
    notifyListeners();
    if (_supportDir.isNotEmpty) unawaited(settings.save(_supportDir));
  }

  /// US-1：模型下载（断点续传 + SHA-256 校验，见 [ModelDownloader]）。
  /// - 未完成内容写入 `<模型目录>/<文件名>.part`；中断 / 重启后重试自动续传；
  /// - 校验通过才改名入库并切换为当前模型；[url] 缺省为默认 9B / 嵌入 0.6B。
  Future<void> downloadModel({required bool isChat, String? url}) async {
    if (downloadProgress != null) {
      throw const ModelDownloadException('已有模型正在下载，请等待完成');
    }
    final target = url ?? (isChat ? chatModelUrl : embedModelUrl);
    final item = _catalogForUrl(target);
    if (item == null) {
      throw ModelDownloadException('未知模型地址（目录里没有校验值），无法下载：$target');
    }
    final dest = p.join(modelsDirPath, p.basename(item.url));
    Directory(modelsDirPath).createSync(recursive: true);
    downloadLabel = isChat ? '下载生成模型…' : '下载嵌入模型…';
    downloadProgress = 0;
    downloadingUrl = target;
    notifyListeners();
    try {
      final downloader = ModelDownloader(
        clientFactory: debugDownloadClientFactory,
        maxAttempts: debugDownloadMaxAttempts ?? 4,
        retryDelay: debugDownloadRetryDelay ?? const Duration(seconds: 1),
      );
      await downloader.download(
        url: item.url,
        destPath: dest,
        expectedSha256: item.sha256,
        expectedSize: item.sizeBytes,
        onProgress: (done, total) {
          final next = total > 0 ? (done / total).clamp(0.0, 1.0) : 0.0;
          final prev = downloadProgress;
          // 节流：变化 ≥0.1% 或到达 100% 才通知 UI；避免 5GB 下载高频重建。
          if (prev == null ||
              (next - prev).abs() >= 0.001 ||
              next >= 1.0) {
            downloadProgress = next;
            notifyListeners();
          }
        },
        onVerifying: () {
          downloadLabel = '校验 SHA-256…';
          downloadProgress = 1;
          notifyListeners();
        },
      );
      if (isChat) {
        settings.chatModelPath = dest;
      } else {
        settings.embedModelPath = dest;
      }
      await settings.save(_supportDir);
      await rescanModels();
      // 已进入知识库时下载即切换：重载模型使新模型生效。
      if (settings.confirmed) await reloadModels();
    } finally {
      downloadProgress = null;
      downloadLabel = null;
      downloadingUrl = null;
      notifyListeners();
    }
  }

  CatalogModel? _catalogForUrl(String url) {
    for (final m in debugDownloadCatalog ?? modelCatalog) {
      if (m.url == url) return m;
    }
    return null;
  }

  /// 断点续传：该候选 URL 的 `.part` 已下字节数（0 = 无断点）；供 UI 提示可续传。
  int partialBytesFor(String url) {
    if (modelsDirPath.isEmpty) return 0;
    final part = File(
      p.join(modelsDirPath, '${p.basename(Uri.parse(url).path)}.part'),
    );
    return part.existsSync() ? part.lengthSync() : 0;
  }

  /// 测试接缝：模型下载器注入（本地 HTTP 服务、假目录、零重试延迟）。
  @visibleForTesting
  HttpClient Function()? debugDownloadClientFactory;

  @visibleForTesting
  int? debugDownloadMaxAttempts;

  @visibleForTesting
  Duration? debugDownloadRetryDelay;

  @visibleForTesting
  List<CatalogModel>? debugDownloadCatalog;

  /// v2 删除已下载模型：删文件 + 重扫（nobodywho 无 delete API，但缓存返回
  /// 绝对路径，删后重扫即消失）。安全闸：活跃生成/嵌入模型与下载中文件禁删。
  /// 返回 null 表示成功；否则返回拒绝原因（供 UI snackbar）。
  Future<String?> deleteModel(String path) async {
    if (path == settings.chatModelPath || path == settings.embedModelPath) {
      return '该模型正在使用，请先切换后再删除';
    }
    if (downloadingUrl != null) {
      return '下载进行中，暂不能删除模型';
    }
    final f = File(path);
    if (!f.existsSync()) return '文件不存在（可能已被移除）';
    await f.delete();
    // 本地移除即可更新选择器/目录✓；下次 rescanModels 会重扫目录+缓存保持一致。
    modelFiles.removeWhere((e) => e.path == path);
    notifyListeners();
    return null;
  }

  /// 设置页切换本地模型（v2 P2）：保存 + 重载。
  /// 换嵌入模型后 indexStale 变真，UI 引导重建索引。
  Future<void> switchModel({required bool isChat, required String path}) async {
    if (isChat) {
      settings.chatModelPath = path;
    } else {
      settings.embedModelPath = path;
    }
    await settings.save(_supportDir);
    await reloadModels();
    notifyListeners();
  }

  /// US-1 手动导入兜底：SAF 选文件 → 流式拷贝进模型目录（带进度）。
  Future<void> importModelFile(PlatformFile file) async {
    Directory(modelsDirPath).createSync(recursive: true);
    final out = File(p.join(modelsDirPath, file.name));
    final sink = out.openWrite();
    final total = file.lengthSync() ?? 0;
    var done = 0;
    downloadLabel = '导入 ${file.name}…';
    downloadProgress = 0;
    notifyListeners();
    try {
      await for (final chunk in file.readAsByteStream()) {
        sink.add(chunk);
        done += chunk.length;
        downloadProgress = total > 0 ? done / total : 0;
        notifyListeners();
      }
      await sink.close();
    } catch (e) {
      await sink.close();
      // 清掉半截文件，避免扫描把残文件当模型候选
      if (out.existsSync()) out.deleteSync();
      rethrow;
    } finally {
      downloadProgress = null;
      downloadLabel = null;
    }
    await rescanModels();
    if (file.name.toLowerCase().contains('embed')) {
      settings.embedModelPath ??= out.path;
    } else {
      settings.chatModelPath ??= out.path;
    }
    notifyListeners();
  }

  /// 测试接缝（主机 widget 测试）：注入 Service 工厂，绕开 native 模型加载。
  /// 生产恒为 null；注入后 stopGeneration/resetSession 照常走 _service。
  @visibleForTesting
  Future<RagService> Function()? debugServiceFactory;

  /// widget 测试注入同 isolate 的 VectorStore（真机走 init() 开文件库）。
  @visibleForTesting
  set debugStore(VectorStore store) => _store = store;

  /// widget 测试注入设置落盘目录（真机走 init() 取应用支持目录）。
  @visibleForTesting
  set debugSupportDir(String dir) => _supportDir = dir;

  /// 懒建 Gateway + Service；解析步骤注入 compute 走后台 isolate（US-3）。
  /// 本地模式：NobodyWhoGateway 加载双模型（context 8192）。
  /// 云端模式：CompositeGateway（本地 encoder 只加载嵌入 + CloudGateway 生成，context 64000）。
  Future<RagService> ensureService() async {
    if (_service != null) return _service!;
    if (debugServiceFactory != null) {
      _service = await debugServiceFactory!();
      return _service!;
    }
    final activeCloud = cloudActive;
    if (!ready) {
      throw StateError(
        activeCloud
            ? '尚未配置嵌入模型：请先在模型准备页或设置里选择嵌入 GGUF 模型'
            : '尚未配置模型：请先在模型准备页或设置里选择 GGUF 模型',
      );
    }
    final local = NobodyWhoGateway(
      chatModelPath: settings.chatModelPath ?? '',
      embedModelPath: settings.embedModelPath!,
      useGpu: settings.useGpu,
      loadChat: !activeCloud,
      onLoadProgress: (stage) {
        loadStage = stage;
        notifyListeners();
      },
    );
    _localGateway = local;
    final ModelGateway gateway;
    if (activeCloud) {
      gateway = CompositeGateway(
        embedder: local,
        cloud: CloudGateway(
          baseUrl: settings.cloudBaseUrl,
          apiKey: cloudApiKey,
          model: settings.cloudModel,
        ),
      );
    } else {
      gateway = local;
    }
    _gateway = gateway;
    _serviceCloud = activeCloud;
    _service = RagService(
      gateway: gateway,
      store: _store!,
      refusalThreshold: settings.refusalThreshold,
      topK: settings.topK,
      contextSize: contextSizeFor(cloudActive: activeCloud),
      parseRunner: compute,
    );
    return _service!;
  }

  /// 进主页时预热模型：本地加载双模型；云端只加载嵌入模型（不驻留生成权重）。
  Future<void> warmUp() async {
    if (gatewayLoaded) return;
    if (!settings.confirmed) return;
    if (!ready) {
      // 「稍后配置」进入或云端无 key 且本地模型不全：不加载、也不挂失败条。
      // 之后补好配置再触发 reloadModels 即可。
      loadStage = '';
      loadError = null;
      notifyListeners();
      return;
    }
    loadError = null;
    notifyListeners();
    try {
      await ensureService();
      await _localGateway!.ensureLoaded();
      loadStage = '';
    } catch (e) {
      loadStage = '';
      loadError = e.toString();
    }
    notifyListeners();
  }

  Future<void> reloadModels() async {
    // 先停生成再释放：避免流式迭代中 Rust 侧模型被回收
    _service?.stopGeneration();
    await _gateway?.dispose();
    _gateway = null;
    _localGateway = null;
    _service = null;
    _serviceCloud = null;
    await warmUp();
  }

  /// US-2/US-3：多选文件入队，逐文件摄取；单文件失败不阻塞队列。
  /// [category] 为导入目标分类（v2 P3）。
  Future<void> ingestFiles(
    List<String> paths, {
    String category = VectorStore.defaultCategory,
  }) async {
    final service = await ensureService();
    final tasks = [for (final path in paths) IngestTask(p.basename(path))];
    ingestQueue.addAll(tasks);
    notifyListeners();
    for (var i = 0; i < paths.length; i++) {
      final task = tasks[i];
      task.status = IngestStatus.running;
      notifyListeners();
      try {
        final bytes = await File(paths[i]).readAsBytes();
        final r = await service.ingest(
          fileName: task.fileName,
          bytes: bytes,
          category: category,
        );
        task.chunkCount = r.chunkCount;
        task.status = IngestStatus.done;
      } catch (e) {
        task.status = IngestStatus.failed;
        task.message = e.toString();
      }
      notifyListeners();
    }
    await refreshDocs();
    await _refreshIndexMeta();
  }

  Future<void> refreshDocs() async {
    docs = await _store!.documents();
    notifyListeners();
  }

  /// US-4：删除级联。
  Future<void> deleteDoc(String docId) async {
    await _store!.deleteByDoc(docId);
    await refreshDocs();
  }

  /// US-4：全量重建索引。
  Future<void> rebuildIndex() async {
    rebuilding = true;
    notifyListeners();
    try {
      final service = await ensureService();
      await service.rebuildIndex();
      await _refreshIndexMeta();
    } finally {
      rebuilding = false;
      notifyListeners();
    }
    await refreshDocs();
  }

  // ---- 分类管理（v2 P3）----

  Future<void> addCategory(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    await _store!.addCategory(trimmed);
    await refreshCategories();
  }

  Future<void> renameCategory(String oldName, String newName) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty || trimmed == oldName) return;
    await _store!.renameCategory(oldName, trimmed);
    if (settings.lastCategory == oldName) {
      settings.lastCategory = trimmed;
      await settings.save(_supportDir);
    }
    await refreshCategories();
    await refreshDocs();
  }

  Future<void> deleteCategory(String name) async {
    await _store!.deleteCategory(name);
    if (settings.lastCategory == name) {
      settings.lastCategory = VectorStore.defaultCategory;
      await settings.save(_supportDir);
    }
    await refreshCategories();
    await refreshDocs();
  }

  /// 移动文档到分类：纯元数据，无需重新嵌入。
  Future<void> moveDoc(String docId, String category) async {
    await _store!.setDocCategory(docId, category);
    await refreshDocs();
  }

  Future<void> updateLastCategory(String category) async {
    settings.lastCategory = category;
    await settings.save(_supportDir);
    notifyListeners();
  }

  /// US-10：一键清空知识库。
  Future<void> clearKnowledge() async {
    await _store!.clearAll();
    ingestQueue.clear();
    await refreshDocs();
  }

  /// US-9：停止生成。
  void stopGeneration() => _service?.stopGeneration();

  /// ADR-0006：新对话清空模型侧会话上下文。
  Future<void> resetSession() async {
    await _service?.resetSession();
  }

  /// 检索参数热更新：复用已加载模型的 Gateway，只换 Service。
  Future<void> updateRetrieval({double? threshold, int? topK}) async {
    if (threshold != null) settings.refusalThreshold = threshold;
    if (topK != null) settings.topK = topK;
    await _saveSettings();
    if (_gateway != null) {
      _service = RagService(
        gateway: _gateway!,
        store: _store!,
        refusalThreshold: settings.refusalThreshold,
        topK: settings.topK,
        contextSize: contextSizeFor(cloudActive: _serviceCloud ?? cloudActive),
        parseRunner: compute,
      );
    }
    notifyListeners();
  }

  /// 后端切换（ADR-0005）：需重新加载模型。
  Future<void> updateUseGpu(bool value) async {
    settings.useGpu = value;
    await settings.save(_supportDir);
    await reloadModels();
  }

  // ---- 生成后端 / 云端 API（ADR-0009）----

  Future<void> _saveSettings() async {
    if (_supportDir.isNotEmpty) await settings.save(_supportDir);
  }

  /// US-18：切换「本地模型 / 云端 API」并持久化；活跃后端变化时重建服务
  /// （本地→云端释放生成权重；切回本地重载双模型）。
  Future<void> setBackend(String backend) async {
    final next = backend == backendCloud ? backendCloud : backendLocal;
    if (settings.backend == next) return;
    settings.backend = next;
    notifyListeners();
    await _saveSettings();
    await _syncBackend();
  }

  /// US-19：保存 API Key 到系统安全存储（不进 settings.json）。
  /// 写失败显式报错（cloudKeyError），不降级明文落盘。
  Future<void> setCloudKey(String key) async {
    final trimmed = key.trim();
    try {
      await secretStore.write(
        cloudApiKeyStorageKey,
        trimmed.isEmpty ? null : trimmed,
      );
    } catch (e) {
      cloudKeyError = '保存 API Key 失败：$e';
      notifyListeners();
      rethrow;
    }
    cloudApiKey = trimmed;
    cloudKeyError = null;
    notifyListeners();
    await _syncBackend();
  }

  /// 保存云端 Base URL / 模型名；云端激活时下一次问答即用新配置。
  Future<void> setCloudEndpoint({String? baseUrl, String? model}) async {
    if (baseUrl != null) {
      final b = baseUrl.trim();
      settings.cloudBaseUrl = b.isEmpty ? AppSettings.defaultCloudBaseUrl : b;
    }
    if (model != null) {
      final m = model.trim();
      settings.cloudModel = m.isEmpty ? AppSettings.defaultCloudModel : m;
    }
    notifyListeners();
    await _saveSettings();
    await _syncBackend();
  }

  /// 一次性保存云端三项（Base URL / 模型名 / API Key），只重建一次。
  Future<void> saveCloudConfig({
    required String baseUrl,
    required String model,
    required String apiKey,
  }) async {
    final b = baseUrl.trim();
    final m = model.trim();
    final k = apiKey.trim();
    settings.cloudBaseUrl = b.isEmpty ? AppSettings.defaultCloudBaseUrl : b;
    settings.cloudModel = m.isEmpty ? AppSettings.defaultCloudModel : m;
    try {
      await secretStore.write(
        cloudApiKeyStorageKey,
        k.isEmpty ? null : k,
      );
    } catch (e) {
      cloudKeyError = '保存 API Key 失败：$e';
      notifyListeners();
      rethrow;
    }
    cloudApiKey = k;
    cloudKeyError = null;
    notifyListeners();
    await _saveSettings();
    await _syncBackend();
  }

  /// 「测试连接」（US-21）：走 GET {baseUrl}/models 自检，不发对话不耗 token。
  /// 可传入尚未保存的字段值；返回端点声明的模型 id 列表。
  Future<List<String>> testCloudConnection({
    String? baseUrl,
    String? apiKey,
    String? model,
  }) async {
    if (debugCloudPing != null) {
      return debugCloudPing!(baseUrl: baseUrl, apiKey: apiKey, model: model);
    }
    final url = (baseUrl ?? settings.cloudBaseUrl).trim();
    final key = (apiKey ?? cloudApiKey).trim();
    if (url.isEmpty) throw CloudApiException('请先填写 Base URL');
    if (key.isEmpty) throw CloudApiException('请先填写 API Key');
    final gateway = CloudGateway(
      baseUrl: url,
      apiKey: key,
      model: (model ?? settings.cloudModel).trim(),
    );
    return gateway.ping();
  }

  /// 测试接缝：widget 测试在 FakeAsync 里不能走真实 socket，注入假连通性检查。
  @visibleForTesting
  Future<List<String>> Function({
    String? baseUrl,
    String? apiKey,
    String? model,
  })?
  debugCloudPing;

  /// 配置变化后同步运行中的服务：
  /// - 活跃后端未变且为云端：只换 CloudGateway（本地 encoder 复用不重载）；
  /// - 本地 ↔ 云端发生切换：整组重建（释放/重载生成模型）。
  Future<void> _syncBackend() async {
    if (_gateway == null) {
      notifyListeners();
      return;
    }
    final active = cloudActive;
    if (_serviceCloud == active) {
      final old = _gateway;
      final local = _localGateway;
      if (active && old is CompositeGateway && local != null) {
        _service?.stopGeneration();
        final composite = CompositeGateway(
          embedder: local,
          cloud: CloudGateway(
            baseUrl: settings.cloudBaseUrl,
            apiKey: cloudApiKey,
            model: settings.cloudModel,
          ),
        );
        _gateway = composite;
        _service = RagService(
          gateway: composite,
          store: _store!,
          refusalThreshold: settings.refusalThreshold,
          topK: settings.topK,
          contextSize: contextSizeFor(cloudActive: true),
          parseRunner: compute,
        );
        // 只释放旧云侧；本地 encoder 继续复用。
        await old.cloud.dispose();
      }
      notifyListeners();
      return;
    }
    await reloadModels();
  }

  /// 今日 / 累计用量汇总（US-25）；库未打开时返回零值。
  Future<UsageSummary> usageSummary({DateTime? since}) async {
    final store = _store;
    if (store == null) {
      return (
        calls: 0,
        promptTokens: 0,
        completionTokens: 0,
        estimatedCost: 0.0,
        unpricedCalls: 0,
      );
    }
    return store.usageSummary(since: since);
  }

  /// 每轮云端回答落账后递增版本并通知，设置页费用行随之刷新。
  void notifyUsageChanged() {
    usageVersion++;
    notifyListeners();
  }

  /// US-10：存储占用（知识库 DB + 模型文件）。
  ({int dbBytes, int modelBytes}) storageStats() {
    final db = File(p.join(_supportDir, 'rag.db'));
    return (
      dbBytes: db.existsSync() ? db.lengthSync() : 0,
      modelBytes: modelFiles.fold(0, (sum, f) => sum + f.size),
    );
  }
}

/// InheritedNotifier 注入：页面经 AppStateScope.of(context) 监听控制器。
class AppStateScope extends InheritedNotifier<AppState> {
  const AppStateScope({
    super.key,
    required AppState state,
    required super.child,
  }) : super(notifier: state);

  static AppState of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppStateScope>()!.notifier!;
}

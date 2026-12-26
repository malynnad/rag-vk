// ignore: deprecated_member_use
import 'package:flutter/cupertino.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'backend_controls.dart';
import 'ios_dialogs.dart';
import 'ios_widgets.dart';
import 'theme.dart';

/// US-1 模型准备页：首启进入。下载（hf-mirror + 进度）或手动导入兜底，
/// 角色指派确认后进入知识库；也可「稍后配置，先进入」（同 RAGchat），
/// 走云端 API 等场景不需要本地生成模型。电子纸皮肤。
class ModelPrepPage extends StatelessWidget {
  const ModelPrepPage({super.key});

  @override
  Widget build(BuildContext context) {
    final state = AppStateScope.of(context);
    final chatPaths = state
        .filesForRole(isChat: true)
        .map((f) => f.path)
        .toList();
    final embedPaths = state
        .filesForRole(isChat: false)
        .map((f) => f.path)
        .toList();
    final canPop = Navigator.of(context).canPop();
    return EinkPageScaffold(
      title: '模型准备',
      code: 'MODEL SETUP',
      scrollable: false,
      leading: canPop
          ? IosNavBarAction(
              icon: CupertinoIcons.chevron_back,
              tooltip: '返回',
              onPressed: () => Navigator.of(context).maybePop(),
            )
          : null,
      body: ListView(
        padding: const EdgeInsets.only(top: 16, bottom: 24),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              '知识库在本机跑两个模型：生成模型（答问）与嵌入模型（向量化）。'
              '准备完成后导入/提问/管理全程离线。暂时不配也可以先进入，'
              '之后在「设置 → 模型」里随时再补。也可在下方切到云端 API：'
              '只需嵌入模型与 API Key，不需要本地生成模型。',
              style: const TextStyle(fontSize: kFontBody, color: kGraphite),
            ),
          ),
          const SizedBox(height: 16),
          IosSection(
            header: '生成后端',
            child: BackendControls(state: state),
          ),
          const SizedBox(height: 16),
          _roleCard(context, state, isChat: true, paths: chatPaths),
          const SizedBox(height: 16),
          _roleCard(context, state, isChat: false, paths: embedPaths),
          if (state.downloadLabel != null) ...[
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    state.downloadLabel!,
                    style: const TextStyle(fontSize: kFontBody, color: kInk),
                  ),
                  const SizedBox(height: 6),
                  LinearProgressIndicator(
                    value: state.downloadProgress,
                    minHeight: 6,
                    color: kInk,
                    backgroundColor: kPanel,
                    borderRadius: BorderRadius.zero,
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 16),
          _UsbDisclosure(modelsDirPath: state.modelsDirPath),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: CupertinoButton(
                onPressed: state.rescanModels,
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(CupertinoIcons.refresh, size: 18),
                    SizedBox(width: 4),
                    Text('重新扫描'),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
      bottomBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: double.infinity,
                child: CupertinoButton.filled(
                  borderRadius: BorderRadius.zero,
                  onPressed: state.ready
                      ? () => _finish(context, state, skip: false)
                      : null,
                  child: const Text(
                    '保存并进入知识库',
                    style: TextStyle(
                      color: kPaper,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 4),
              CupertinoButton(
                key: const ValueKey('skip-model-setup'),
                padding: const EdgeInsets.symmetric(vertical: 8),
                minimumSize: Size.zero,
                onPressed: () => _finish(context, state, skip: true),
                child: const Text(
                  '稍后配置，先进入',
                  style: TextStyle(
                    fontSize: kFontBody,
                    fontWeight: FontWeight.w500,
                    color: kInk,
                  ),
                ),
              ),
              const Text(
                '没有模型也能先看界面；之后在「设置 → 模型」里随时补。',
                style: kMetaStyle,
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 保存并进入 / 稍后配置。首启（根页面）时确认后由 main 切到 HomePage；
  /// 从设置/提示条 push 进来时先 pop 回主界面，再触发一次重载，
  /// 因为主界面已挂载不会重新跑 IosShell.initState 的 warmUp。
  Future<void> _finish(
    BuildContext context,
    AppState state, {
    required bool skip,
  }) async {
    if (skip) {
      await state.skipModelSetup();
    } else {
      await state.confirmModels();
    }
    if (!context.mounted) return;
    final nav = Navigator.of(context);
    if (nav.canPop()) {
      nav.pop();
      if (!skip) await state.reloadModels();
    }
  }

  Widget _roleCard(
    BuildContext context,
    AppState state, {
    required bool isChat,
    required List<String> paths,
  }) {
    final current = isChat
        ? state.settings.chatModelPath
        : state.settings.embedModelPath;
    final file = state.modelFiles
        .where((f) => f.path == current)
        .map((f) => f.size)
        .firstOrNull;
    final busy = state.downloadProgress != null;
    return IosSection(
      header: isChat ? '生成模型' : '嵌入模型',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (isChat && state.cloudActive)
            const Padding(
              padding: EdgeInsets.only(bottom: 8),
              child: Text(
                '云端模式无需生成模型：由 API 模型名决定，不加载本地生成权重。',
                style: TextStyle(
                  fontSize: kFontCaption,
                  color: kInk,
                  height: 1.45,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          Text(
            isChat ? '推荐 Qwen3.5-9B Q4_K_M' : '推荐 Qwen3-Embedding-0.6B',
            style: kMetaStyle,
          ),
          const SizedBox(height: 8),
          _rolePicker(context, state, isChat: isChat, paths: paths),
          if (file != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '${(file / 1e9).toStringAsFixed(2)} GB',
                style: kMonoMetaStyle,
              ),
            ),
          const SizedBox(height: 8),
          Row(
            children: [
              CupertinoButton(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                minimumSize: Size.zero,
                onPressed: busy
                    ? null
                    : () => _download(context, state, isChat),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(CupertinoIcons.cloud_download, size: 18),
                    SizedBox(width: 4),
                    Text('下载', style: TextStyle(fontSize: kFontBody)),
                  ],
                ),
              ),
              CupertinoButton(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                minimumSize: Size.zero,
                onPressed: busy ? null : () => _import(context, state),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(CupertinoIcons.folder_open, size: 18),
                    SizedBox(width: 4),
                    Text('导入本地文件', style: TextStyle(fontSize: kFontBody)),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _rolePicker(
    BuildContext context,
    AppState state, {
    required bool isChat,
    required List<String> paths,
  }) {
    final current = isChat
        ? state.settings.chatModelPath
        : state.settings.embedModelPath;
    return CupertinoButton(
      padding: const EdgeInsets.symmetric(vertical: 6),
      onPressed: () async {
        if (paths.isEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                isChat ? '未找到可用的生成模型，请先下载或导入' : '未找到可用的嵌入模型，请先下载或导入',
              ),
            ),
          );
          return;
        }
        final v = await showIosActionSheet<String>(
          context: context,
          title: isChat ? '选择生成模型' : '选择嵌入模型',
          actions: [
            for (final path in paths) IosAction(path.split('/').last, path),
          ],
        );
        if (v != null) state.assignModel(isChat: isChat, path: v);
      },
      child: Row(
        children: [
          Expanded(
            child: Text(
              current == null ? '选择 GGUF 文件' : current.split('/').last,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: kFontBody, color: kInk),
            ),
          ),
          const Icon(CupertinoIcons.chevron_right, size: 18, color: kGraphite),
        ],
      ),
    );
  }

  Future<void> _download(
    BuildContext context,
    AppState state,
    bool isChat,
  ) async {
    try {
      await state.downloadModel(isChat: isChat);
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('下载失败（重试会从断点续传，也可手动导入）: $e')),
        );
      }
    }
  }

  Future<void> _import(BuildContext context, AppState state) async {
    try {
      final files = await FilePicker.pickFiles(type: FileType.any);
      final file = files.firstOrNull;
      if (file == null) return;
      await state.importModelFile(file);
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('导入失败: $e')));
      }
    }
  }
}

/// USB 手动导入说明（可折叠）。
class _UsbDisclosure extends StatefulWidget {
  const _UsbDisclosure({required this.modelsDirPath});

  final String modelsDirPath;

  @override
  State<_UsbDisclosure> createState() => _UsbDisclosureState();
}

class _UsbDisclosureState extends State<_UsbDisclosure> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    return IosSection(
      contentPadding: EdgeInsets.zero,
      child: Column(
        children: [
          CupertinoButton(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            onPressed: () => setState(() => _expanded = !_expanded),
            child: Row(
              children: [
                Expanded(
                  child: const Text(
                    'USB 手动导入说明（国内网络兜底）',
                    style: TextStyle(fontSize: kFontBody, color: kInk),
                  ),
                ),
                Icon(
                  _expanded
                      ? CupertinoIcons.chevron_up
                      : CupertinoIcons.chevron_down,
                  size: 18,
                  color: kGraphite,
                ),
              ],
            ),
          ),
          if (_expanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: SelectableText(
                '电脑 adb push GGUF 到以下目录，或在上方用「导入本地文件」'
                '从手机存储选择：\n${widget.modelsDirPath}\n\n'
                '示例：\nadb push Qwen3.5-9B-Q4_K_M.gguf ${widget.modelsDirPath}/\n'
                'push 完成后回到本页点「重新扫描」。',
                style: kMetaStyle,
              ),
            ),
        ],
      ),
    );
  }
}

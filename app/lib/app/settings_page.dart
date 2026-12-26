// ignore: deprecated_member_use
import 'package:flutter/cupertino.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../rag/model_catalog.dart';
import '../rag/pricing.dart';
import '../rag/vector_store.dart';
import '../verify_page.dart';
import 'app_state.dart';
import 'backend_controls.dart';
import 'format.dart';
import 'ios_dialogs.dart';
import 'ios_widgets.dart';
import 'model_prep_page.dart';
import 'theme.dart';

/// US-10 + v2：模型切换/候选下载、索引 stale 横幅、检索参数、
/// 回答风格（ADR-0007）、后端开关、存储占用、一键清空（二次确认）。iOS 风格。
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final state = AppStateScope.of(context);
    final stats = state.storageStats();
    return EinkPageScaffold(
      title: '设置',
      code: '03 / CONFIG',
      body: Column(
        children: [
          _backendSection(context, state),
          const SizedBox(height: 28),
          _modelSection(context, state),
          if (state.indexStale) ...[
            const SizedBox(height: 20),
            _staleBanner(context, state),
          ],
          const SizedBox(height: 28),
          _CatalogSection(state: state),
          const SizedBox(height: 28),
          const _PersonaSection(),
          const SizedBox(height: 28),
          _retrievalSection(context, state),
          const SizedBox(height: 28),
          _gpuSection(context, state),
          const SizedBox(height: 28),
          _storageSection(context, state, stats),
          const SizedBox(height: 28),
          _verifySection(context),
        ],
      ),
    );
  }

  /// ADR-0009：生成后端选择（本地模型 / 云端 API）+ 云端配置 + 费用行。
  Widget _backendSection(BuildContext context, AppState state) {
    return IosSection(
      header: '生成后端',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          BackendControls(state: state),
          if (state.cloudActive) ...[
            const SizedBox(height: 12),
            Container(height: 1, color: kRule),
            const SizedBox(height: 10),
            _UsageSummary(state: state),
          ],
        ],
      ),
    );
  }

  /// v2 P2：角色选择（动作表切换本地 GGUF）+ 重新扫描/重载。
  Widget _modelSection(BuildContext context, AppState state) {
    final s = state.settings;
    final chatPaths = state
        .filesForRole(isChat: true)
        .map((f) => f.path)
        .toList();
    final embedPaths = state
        .filesForRole(isChat: false)
        .map((f) => f.path)
        .toList();
    final busy = state.downloadProgress != null;
    return IosSection(
      header: '01 / MODEL',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _rolePicker(
            context,
            state,
            isChat: true,
            paths: chatPaths,
            enabled: !busy && !state.cloudActive,
          ),
          if (state.cloudActive)
            const Padding(
              padding: EdgeInsets.only(top: 4),
              child: Text('云端模式由 API 模型名决定，不加载本地生成模型。', style: kMetaStyle),
            ),
          const Divider(height: 16),
          _rolePicker(
            context,
            state,
            isChat: false,
            paths: embedPaths,
            enabled: !busy,
          ),
          const SizedBox(height: 8),
          Text(
            state.gatewayLoaded
                ? '已加载（${s.useGpu ? "Vulkan GPU" : "CPU"} 后端）'
                : '未加载',
            style: kMetaStyle,
          ),
          const SizedBox(height: 8),
          // 动作行对齐 RAGchat：左「重新扫描 / 准备页」，右「重新加载」。
          Row(
            children: [
              CupertinoButton(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                minimumSize: Size.zero,
                onPressed: busy ? null : state.rescanModels,
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(CupertinoIcons.refresh, size: 18, color: kInk),
                    SizedBox(width: 4),
                    Text('重新扫描', style: TextStyle(fontSize: kFontBody)),
                  ],
                ),
              ),
              CupertinoButton(
                key: const ValueKey('open-model-prep-from-settings'),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                minimumSize: Size.zero,
                onPressed: () => Navigator.of(context).push(
                  CupertinoPageRoute(builder: (_) => const ModelPrepPage()),
                ),
                child: const Text('准备页', style: TextStyle(fontSize: kFontBody)),
              ),
              const Spacer(),
              CupertinoButton(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                minimumSize: Size.zero,
                onPressed: busy ? null : state.reloadModels,
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(CupertinoIcons.play_circle, size: 18, color: kInk),
                    SizedBox(width: 4),
                    Text('重新加载', style: TextStyle(fontSize: kFontBody)),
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
    required bool enabled,
  }) {
    final current = isChat
        ? state.settings.chatModelPath
        : state.settings.embedModelPath;
    return CupertinoButton(
      padding: const EdgeInsets.symmetric(vertical: 6),
      onPressed: enabled
          ? () => _pickModel(context, state, isChat, paths)
          : null,
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(isChat ? '生成模型（答问）' : '嵌入模型（向量化）', style: kMetaStyle),
                const SizedBox(height: 2),
                Text(
                  current == null ? '未选择' : p.basename(current),
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: kFontBody, color: kInk),
                ),
              ],
            ),
          ),
          const Icon(CupertinoIcons.chevron_right, size: 18, color: kGraphite),
        ],
      ),
    );
  }

  Future<void> _pickModel(
    BuildContext context,
    AppState state,
    bool isChat,
    List<String> paths,
  ) async {
    if (paths.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(isChat ? '未找到可用的生成模型，请先下载或导入' : '未找到可用的嵌入模型，请先下载或导入'),
        ),
      );
      return;
    }
    final current = isChat
        ? state.settings.chatModelPath
        : state.settings.embedModelPath;
    final v = await showIosActionSheet<String>(
      context: context,
      title: isChat ? '选择生成模型' : '选择嵌入模型',
      actions: [for (final path in paths) IosAction(p.basename(path), path)],
    );
    if (v != null && v != current && context.mounted) {
      await _confirmSwitch(context, state, isChat: isChat, path: v);
    }
  }

  Future<void> _confirmSwitch(
    BuildContext context,
    AppState state, {
    required bool isChat,
    required String path,
  }) async {
    final ok = await showIosConfirm(
      context: context,
      title: isChat ? '切换生成模型' : '切换嵌入模型',
      message: isChat
          ? '将重新加载模型（数十秒），之后问答使用新模型。'
          : '嵌入模型更换后，旧向量与新模型不兼容：\n'
                '必须全量重建索引才能继续问答。\n\n继续切换？',
      confirmLabel: '切换',
    );
    if (ok) {
      await state.switchModel(isChat: isChat, path: path);
    }
  }

  /// v2 P2：换嵌入模型后的醒目引导。
  Widget _staleBanner(BuildContext context, AppState state) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: kPageMargin),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: const BoxDecoration(
          color: kPanel,
          border: Border(
            top: BorderSide(color: kRule, width: 1),
            right: BorderSide(color: kRule, width: 1),
            bottom: BorderSide(color: kRule, width: 1),
            left: BorderSide(color: kInk, width: 3),
          ),
        ),
        child: Row(
          children: [
            const Icon(CupertinoIcons.exclamationmark_triangle, color: kInk),
            const SizedBox(width: 12),
            const Expanded(
              child: Text(
                '嵌入模型已更换，索引待重建。重建前问答会提示错误。',
                style: TextStyle(fontSize: kFontBody, color: kInk, height: 1.5),
              ),
            ),
            const SizedBox(width: 8),
            state.rebuilding
                ? const CupertinoActivityIndicator(radius: 10, color: kInk)
                : CupertinoButton.filled(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    minimumSize: Size.zero,
                    borderRadius: BorderRadius.zero,
                    onPressed: () => state.rebuildIndex(),
                    child: const Text(
                      '重建索引',
                      style: TextStyle(
                        fontSize: kFontBody,
                        color: kPaper,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
          ],
        ),
      ),
    );
  }

  Widget _retrievalSection(BuildContext context, AppState state) {
    final s = state.settings;
    return IosSection(
      header: '04 / RETRIEVAL',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '拒答阈值 ${s.refusalThreshold.toStringAsFixed(2)}'
            '（低于此相似度明确拒答）',
            style: const TextStyle(fontSize: kFontBody, color: kInk),
          ),
          SizedBox(
            width: double.infinity,
            child: CupertinoSlider(
              value: s.refusalThreshold,
              min: 0.05,
              max: 0.9,
              divisions: 17,
              activeColor: kInk,
              onChanged: (v) => state.updateRetrieval(threshold: v),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Top-K ${s.topK}（引用段落数上限）',
            style: const TextStyle(fontSize: kFontBody, color: kInk),
          ),
          SizedBox(
            width: double.infinity,
            child: CupertinoSlider(
              value: s.topK.toDouble(),
              min: 1,
              max: 10,
              divisions: 9,
              activeColor: kInk,
              onChanged: (v) => state.updateRetrieval(topK: v.round()),
            ),
          ),
        ],
      ),
    );
  }

  Widget _gpuSection(BuildContext context, AppState state) {
    final s = state.settings;
    return IosSection(
      header: '05 / BACKEND',
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Vulkan GPU 加速',
                  style: TextStyle(fontSize: kFontBody, color: kInk),
                ),
                const SizedBox(height: 2),
                Text(
                  state.cloudActive
                      ? '云端模式不加载本地生成模型，无需此开关；切回本地后生效'
                      : '本机实测：长提示下 Vulkan 比 CPU 快约 2 倍且更省内存（ADR-0005 修订）；切换需重新加载模型',
                  style: kMetaStyle,
                ),
              ],
            ),
          ),
          CupertinoSwitch(
            value: s.useGpu,
            activeTrackColor: kInk,
            inactiveTrackColor: kPanel,
            trackOutlineColor: const WidgetStatePropertyAll<Color>(kRule),
            onChanged: state.cloudActive
                ? null
                : (v) => _confirmGpu(context, state, v),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmGpu(
    BuildContext context,
    AppState state,
    bool value,
  ) async {
    final ok = await showIosConfirm(
      context: context,
      title: '切换推理后端',
      message:
          '将重新加载两个模型（数十秒）。'
          '本机实测：RAG 长提示下 Vulkan 比 CPU 快约 2 倍，内存占用也更低（ADR-0005 修订）。',
      confirmLabel: '切换',
    );
    if (ok) await state.updateUseGpu(value);
  }

  Widget _storageSection(
    BuildContext context,
    AppState state,
    ({int dbBytes, int modelBytes}) stats,
  ) {
    Widget row(String k, String v) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              k,
              style: const TextStyle(fontSize: kFontBody, color: kInk),
            ),
          ),
          Text(
            v,
            style: const TextStyle(
              fontSize: kFontBody,
              color: kGraphite,
              fontFamily: 'monospace',
            ),
          ),
        ],
      ),
    );
    return IosSection(
      header: '06 / STORAGE',
      contentPadding: EdgeInsets.zero,
      child: Column(
        children: [
          row('知识库 DB', formatBytes(stats.dbBytes)),
          const Divider(height: 1),
          row('模型文件', formatBytes(stats.modelBytes)),
          const Divider(height: 1),
          CupertinoButton(
            padding: const EdgeInsets.symmetric(vertical: 12),
            minimumSize: Size.zero,
            onPressed: () => _confirmClear(context, state),
            child: const Text(
              '清空知识库（二次确认）',
              style: TextStyle(
                fontSize: kFontBody,
                color: kInk,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// US-10：二次确认后才清空。
  Future<void> _confirmClear(BuildContext context, AppState state) async {
    final first = await showIosConfirm(
      context: context,
      title: '清空知识库',
      message: '将删除全部文档记录、分块与向量。模型文件保留。',
      confirmLabel: '继续',
    );
    if (!first || !context.mounted) return;
    final second = await showIosConfirm(
      context: context,
      title: '再次确认',
      message: '此操作不可恢复。确定清空整个知识库？',
      confirmLabel: '清空',
      destructive: true,
    );
    if (second) {
      try {
        await state.clearKnowledge();
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('清空失败: $e')));
        }
      }
    }
  }

  Widget _verifySection(BuildContext context) {
    return IosSection(
      header: '07 / DIAGNOSTICS',
      contentPadding: EdgeInsets.zero,
      child: CupertinoButton(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        onPressed: () =>
            Navigator.of(context)
                .push(CupertinoPageRoute(builder: (_) => const VerifyPage())),
        child: Row(
          children: [
            const Icon(CupertinoIcons.ant, size: 20, color: kGraphite),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '真机诊断',
                    style: TextStyle(fontSize: kFontBody, color: kInk),
                  ),
                  const SizedBox(height: 2),
                  const Text('nobodywho 加载 / 测速 / 内存验证页', style: kMetaStyle),
                ],
              ),
            ),
            const Icon(
              CupertinoIcons.chevron_right,
              size: 18,
              color: kGraphite,
            ),
          ],
        ),
      ),
    );
  }
}

/// v2 P2：候选模型目录下载（hf-mirror，HEAD 已验证）。可折叠分组。
class _CatalogSection extends StatefulWidget {
  const _CatalogSection({required this.state});

  final AppState state;

  @override
  State<_CatalogSection> createState() => _CatalogSectionState();
}

class _CatalogSectionState extends State<_CatalogSection> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final busy = state.downloadProgress != null;
    // v2 bugfix：候选先按类型（生成→嵌入）再按体积升序。
    final sorted = sortedCatalog();
    // 目录外本地文件（旧目录下载的 Qwen3-4B 等）：文件名对不上任何候选行，
    // 原本既没有「已下载」标记也没有删除入口，这里补一行可删。
    final knownNames = {
      for (final m in sorted) p.basename(m.url).toLowerCase(),
    };
    final orphans = state.modelFiles
        .where((f) => !knownNames.contains(f.name.toLowerCase()))
        .toList();
    return IosSection(
      header: '02 / CANDIDATES',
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
                    '魔搭直链；下载即切换，支持断点续传 + SHA-256 校验',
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
          if (_expanded) ...[
            // v2 圆环进度：进度改为"正在下载那一行"的行内圆环（见 _catalogRow），
            // 移除原顶部全局线性条（离屏导致用户看不到下载已开始）。
            for (final m in sorted) _catalogRow(context, state, m, busy: busy),
            if (orphans.isNotEmpty)
              for (final f in orphans)
                _orphanModelRow(context, state, f, busy: busy),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
              child: const Text(
                '默认 9B；4B 仅作低配退路（速度档，综合题与引用稳定性下降）。'
                '换嵌入模型后必须重建索引。',
                style: kMetaStyle,
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// v2 bugfix：候选行。已下载（URL 文件名忽略大小写匹配本机模型列表，
  /// 含 nobodywho 缓存；本机文件名为小写）显示 ✓「已下载」灰态；
  /// 未下载显示云朵下载按钮。
  Widget _catalogRow(
    BuildContext context,
    AppState state,
    CatalogModel m, {
    required bool busy,
  }) {
    final urlName = p.basename(m.url).toLowerCase();
    final downloaded = state.modelFiles.any(
      (f) => f.name.toLowerCase() == urlName,
    );
    // 断点续传：中断后保留了 .part 时在该行提示已下体积，点云朵继续。
    final partial = downloaded || state.downloadingUrl == m.url
        ? 0
        : state.partialBytesFor(m.url);
    return Container(
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: kRule, width: 1)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  m.label,
                  style: const TextStyle(
                    fontSize: kFontBody,
                    fontWeight: FontWeight.w600,
                    color: kInk,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${formatBytes(m.sizeBytes)} · ${m.note}',
                  style: kMetaStyle.copyWith(fontFamily: 'monospace'),
                ),
                if (partial > 0) ...[
                  const SizedBox(height: 2),
                  Text(
                    '已下 ${formatBytes(partial)}，点云朵从断点续传',
                    style: kMetaStyle.copyWith(fontWeight: FontWeight.w600),
                  ),
                ],
              ],
            ),
          ),
          if (state.downloadingUrl == m.url)
            // v2 圆环进度：正在下载的这一行，云朵位置换圆环+百分比，
            // 点按瞬间即现 0% 圆环，用户立刻知道"已开始、下的是哪个"。
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                      value: state.downloadProgress ?? 0,
                      strokeWidth: 2.5,
                      color: kInk,
                      backgroundColor: kPanel,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '${((state.downloadProgress ?? 0) * 100).round()}%',
                    style: kMonoMetaStyle,
                  ),
                ],
              ),
            )
          else if (downloaded)
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    CupertinoIcons.check_mark_circled_solid,
                    size: 20,
                    color: kInk,
                  ),
                  const SizedBox(width: 4),
                  const Text('已下载', style: kMetaStyle),
                  CupertinoButton(
                    padding: const EdgeInsets.only(left: 8),
                    minimumSize: Size.zero,
                    onPressed: busy
                        ? null
                        : () => _confirmDelete(context, state, m),
                    child: const Icon(
                      CupertinoIcons.trash,
                      size: 20,
                      color: kInk,
                    ),
                  ),
                ],
              ),
            )
          else
            CupertinoButton(
              padding: const EdgeInsets.only(left: 8),
              minimumSize: Size.zero,
              onPressed: busy
                  ? null
                  : () async {
                      try {
                        await state.downloadModel(isChat: m.isChat, url: m.url);
                      } catch (e) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('下载失败（重试会从断点续传，也可手动导入）: $e')),
                          );
                        }
                      }
                    },
              child: const Icon(
                CupertinoIcons.cloud_download,
                size: 22,
                color: kInk,
              ),
            ),
        ],
      ),
    );
  }

  /// v2 删除已下载模型：iOS 确认弹层 → deleteModel（带活跃/下载中安全闸）。
  Future<void> _confirmDelete(
    BuildContext context,
    AppState state,
    CatalogModel m,
  ) async {
    final urlName = p.basename(m.url).toLowerCase();
    final matches = state.modelFiles.where(
      (f) => f.name.toLowerCase() == urlName,
    );
    if (matches.isEmpty) return;
    final path = matches.first.path;
    final ok = await showIosConfirm(
      context: context,
      title: '删除模型',
      message: '删除 ${m.label} 的本机文件？删除后需重新下载。',
      confirmLabel: '删除',
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    final err = await state.deleteModel(path);
    if (err != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
    }
  }

  /// 目录外本地模型行：名称 + 体积 + 删除入口（旧命名文件也能清理）。
  Widget _orphanModelRow(
    BuildContext context,
    AppState state,
    ModelFile f, {
    required bool busy,
  }) {
    return Container(
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: kRule, width: 1)),
      ),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  f.name,
                  style: const TextStyle(
                    fontSize: kFontBody,
                    fontWeight: FontWeight.w600,
                    color: kInk,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${formatBytes(f.size)} · 本地文件',
                  style: kMetaStyle.copyWith(fontFamily: 'monospace'),
                ),
              ],
            ),
          ),
          CupertinoButton(
            padding: const EdgeInsets.only(left: 8),
            minimumSize: Size.zero,
            onPressed: busy
                ? null
                : () => _confirmDeleteFile(
                    context,
                    state,
                    path: f.path,
                    label: f.name,
                  ),
            child: const Icon(
              CupertinoIcons.trash,
              size: 20,
              color: kInk,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmDeleteFile(
    BuildContext context,
    AppState state, {
    required String path,
    required String label,
  }) async {
    final ok = await showIosConfirm(
      context: context,
      title: '删除模型',
      message: '删除 $label 的本机文件？删除后需重新下载。',
      confirmLabel: '删除',
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    final err = await state.deleteModel(path);
    if (err != null && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
    }
  }
}

/// ADR-0007：回答风格预设 + 自定义。保存即生效（下一问带入 system 消息），
/// 无需重载模型。RAG 底线由 RagService 固定在前，风格句只追加。
class _PersonaSection extends StatefulWidget {
  const _PersonaSection();

  @override
  State<_PersonaSection> createState() => _PersonaSectionState();
}

class _PersonaSectionState extends State<_PersonaSection> {
  late final TextEditingController _custom;
  bool _customInited = false;

  static const _presets = [
    ('default', '默认'),
    ('plain', '通俗'),
    ('rigorous', '严谨'),
    ('custom', '自定义'),
  ];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_customInited) {
      _custom = TextEditingController(
        text: AppStateScope.of(context).settings.customPersona,
      );
      _customInited = true;
    }
  }

  @override
  void dispose() {
    _custom.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = AppStateScope.of(context);
    final s = state.settings;
    return IosSection(
      header: '03 / PERSONA',
      footer: '只调整表达风格，不改变「仅按资料回答、不编造」的底线。下一问即生效。',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 电子纸方角分段：外框 1px 细线，选中格墨色实心 + 纸色字。
          Container(
            decoration: BoxDecoration(
              border: Border.all(color: kRule, width: 1),
            ),
            child: Row(
              children: [
                for (var i = 0; i < _presets.length; i++)
                  Expanded(
                    child: Semantics(
                      button: true,
                      selected: s.personaId == _presets[i].$1,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => state.updatePersona(id: _presets[i].$1),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: s.personaId == _presets[i].$1
                                ? kInk
                                : kPaper,
                            border: i == 0
                                ? null
                                : const Border(
                                    left: BorderSide(color: kRule, width: 1),
                                  ),
                          ),
                          child: Text(
                            _presets[i].$2,
                            style: TextStyle(
                              fontSize: kFontBody,
                              color: s.personaId == _presets[i].$1
                                  ? kPaper
                                  : kInk,
                              fontWeight: s.personaId == _presets[i].$1
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (s.personaId == 'custom') ...[
            const SizedBox(height: 12),
            CupertinoTextField(
              controller: _custom,
              maxLines: 3,
              placeholder: '例如：面向小学生，多用比喻，答案不超过一百字',
              placeholderStyle: const TextStyle(
                fontSize: kFontBody,
                color: kGraphite,
              ),
              cursorColor: kInk,
              style: const TextStyle(fontSize: kFontBody, color: kInk),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: kPaper,
                borderRadius: BorderRadius.zero,
                border: Border.all(color: kRule, width: 1),
              ),
              onChanged: (v) => state.updatePersona(custom: v),
            ),
          ],
          if (s.personaId != 'custom') ...[
            const SizedBox(height: 8),
            Text(
              s.personaId == 'plain'
                  ? '用通俗易懂的白话讲解，可以打生活中的比喻。'
                  : s.personaId == 'rigorous'
                  ? '用严谨的书面语回答，逐条引用资料，注明依据。'
                  : '简洁准确地按资料回答。',
              style: kMetaStyle,
            ),
          ],
        ],
      ),
    );
  }
}

/// US-25：云端用量费用行（今日 / 累计）。按 usageVersion 惰性刷新：
/// 同一版本复用 Future，避免父级重建导致闪烁；每轮云端回答落账后递增版本。
class _UsageSummary extends StatefulWidget {
  const _UsageSummary({required this.state});

  final AppState state;

  @override
  State<_UsageSummary> createState() => _UsageSummaryState();
}

class _UsageSummaryState extends State<_UsageSummary> {
  int? _version;
  Future<({UsageSummary today, UsageSummary total})>? _future;

  Future<({UsageSummary today, UsageSummary total})> _load() async {
    final now = DateTime.now();
    final todayStart = DateTime(now.year, now.month, now.day);
    final today = await widget.state.usageSummary(since: todayStart);
    final total = await widget.state.usageSummary();
    return (today: today, total: total);
  }

  String _line(String label, UsageSummary u) {
    if (u.calls == 0) return '$label：还没有记录';
    final tokens =
        '输入 ${formatTokens(u.promptTokens)} / 输出 ${formatTokens(u.completionTokens)} tokens';
    // 存在未知价格模型时不显示金额（不编价格）。
    final cost =
        u.unpricedCalls > 0 ? '' : ' · ≈${formatCost(u.estimatedCost)}';
    return '$label：${u.calls} 次 · $tokens$cost';
  }

  @override
  Widget build(BuildContext context) {
    final version = widget.state.usageVersion;
    if (_future == null || _version != version) {
      _version = version;
      _future = _load();
    }
    return FutureBuilder<({UsageSummary today, UsageSummary total})>(
      future: _future,
      builder: (context, snap) {
        if (!snap.hasData) {
          return const Text('云端用量加载中…', style: kMetaStyle);
        }
        final data = snap.data!;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _line('今日', data.today),
              key: const ValueKey('usage-today'),
              style: const TextStyle(
                fontSize: kFontCaption,
                color: kInk,
                height: 1.5,
                fontFamily: 'monospace',
              ),
            ),
            const SizedBox(height: 2),
            Text(
              _line('累计', data.total),
              key: const ValueKey('usage-total'),
              style: const TextStyle(
                fontSize: kFontCaption,
                color: kGraphite,
                height: 1.5,
                fontFamily: 'monospace',
              ),
            ),
          ],
        );
      },
    );
  }
}

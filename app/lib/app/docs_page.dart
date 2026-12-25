// ignore: deprecated_member_use
import 'package:flutter/cupertino.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../rag/models.dart';
import '../rag/vector_store.dart';
import 'app_state.dart';
import 'ios_dialogs.dart';
import 'ios_widgets.dart';
import 'theme.dart';

/// US-2/3/4 + v2 P3：多选导入（选分类）+ 摄取队列 + 分类过滤 +
/// 文档移动分类 + 分类管理（删除级联、全量重建保留）。iOS 风格。
class DocsPage extends StatefulWidget {
  const DocsPage({super.key});

  @override
  State<DocsPage> createState() => _DocsPageState();
}

class _DocsPageState extends State<DocsPage> {
  /// 分类过滤：null = 全部。
  String? _filter;

  /// 「导入文档」动作总线订阅（保留接缝，供外部触发）。
  AppState? _busState;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final state = AppStateScope.of(context);
    if (!identical(state, _busState)) {
      _busState?.importDocsBus.removeListener(_onImportDocsBus);
      _busState = state;
      state.importDocsBus.addListener(_onImportDocsBus);
    }
  }

  void _onImportDocsBus() {
    if (mounted) _pick(context, AppStateScope.of(context));
  }

  @override
  void dispose() {
    _busState?.importDocsBus.removeListener(_onImportDocsBus);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = AppStateScope.of(context);
    final docs = _filter == null
        ? state.docs
        : state.docs.where((d) => d.category == _filter).toList();
    // 过滤的分类被删除时回退全部
    if (_filter != null && !state.categories.contains(_filter)) {
      _filter = null;
    }
    return EinkPageScaffold(
      title: '文档管理',
      code: '02 / DOCUMENTS',
      scrollable: false,
      actions: [
        IosNavBarAction(
          icon: CupertinoIcons.tag,
          tooltip: '管理分类',
          onPressed: () => _manageCategories(context, state),
        ),
        IosNavBarAction(
          icon: CupertinoIcons.refresh,
          tooltip: '全量重建索引',
          onPressed: state.rebuilding
              ? null
              : () => _confirmRebuild(context, state),
        ),
        IosNavBarAction(
          icon: CupertinoIcons.add,
          tooltip: '导入文档',
          onPressed: () => _pick(context, state),
        ),
      ],
      body: ListView(
        padding: const EdgeInsets.fromLTRB(0, 12, 0, kPageBottomReserve),
        children: [
          IosPillBar(
            labels: state.categories,
            selected: _filter,
            onSelected: (v) => setState(() => _filter = v),
          ),
          const SizedBox(height: 8),
          if (state.ingestQueue.isNotEmpty) ...[
            IosSection(
              header: '摄取队列',
              contentPadding: const EdgeInsets.symmetric(vertical: 4),
              child: Column(
                children: [
                  for (final t in state.ingestQueue) _ingestRow(context, t),
                ],
              ),
            ),
            const SizedBox(height: 24),
          ],
          if (docs.isEmpty && state.ingestQueue.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(
                vertical: 32,
                horizontal: kPageMargin,
              ),
              child: Text(
                _filter == null
                    ? '还没有文档。\n点右上角「+」多选导入 PDF/DOCX/TXT/MD/CSV。'
                    : '「$_filter」分类下还没有文档。',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: kFontBody, color: kGraphite),
              ),
            ),
          if (docs.isNotEmpty)
            IosSection(
              header: '文档（${docs.length}）',
              contentPadding: EdgeInsets.zero,
              child: Column(
                children: [
                  for (var i = 0; i < docs.length; i++)
                    _docRow(context, state, docs[i], first: i == 0),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _ingestRow(BuildContext context, IngestTask t) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          _statusIcon(context, t),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  t.fileName,
                  style: const TextStyle(fontSize: kFontBody, color: kInk),
                ),
                if (t.status == IngestStatus.failed)
                  Text(
                    t.message ?? '失败',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: kFontCaption,
                      color: kInk,
                      fontWeight: FontWeight.w600,
                    ),
                  )
                else if (t.status == IngestStatus.done)
                  Text('${t.chunkCount} 个分块', style: kMonoMetaStyle),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _docRow(
    BuildContext context,
    AppState state,
    DocumentRecord d, {
    required bool first,
  }) {
    return Container(
      decoration: BoxDecoration(
        border: first
            ? null
            : const Border(top: BorderSide(color: kRule, width: 1)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  d.name,
                  style: const TextStyle(
                    fontSize: kFontBody,
                    fontWeight: FontWeight.w600,
                    color: kInk,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${d.category} · ${d.format.name.toUpperCase()} · ${d.chunkCount} 分块 · ${_fmt(d.ingestedAt)}',
                  style: kMetaStyle,
                ),
              ],
            ),
          ),
          CupertinoButton(
            padding: const EdgeInsets.only(left: 8),
            minimumSize: Size.zero,
            onPressed: () => _docActions(context, state, d),
            child: const Icon(
              CupertinoIcons.ellipsis_circle,
              size: 22,
              color: kInk,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _docActions(
    BuildContext context,
    AppState state,
    DocumentRecord d,
  ) async {
    final v = await showIosActionSheet<String>(
      context: context,
      title: d.name,
      actions: [
        for (final c in state.categories)
          if (c != d.category) IosAction('移动到「$c」', 'move:$c'),
        const IosAction('删除文档', 'delete', destructive: true),
      ],
    );
    if (v == null || !context.mounted) return;
    if (v == 'delete') {
      await _confirmDelete(context, state, d);
    } else if (v.startsWith('move:')) {
      await state.moveDoc(d.id, v.substring(5));
    }
  }

  /// 电子纸状态标记：图形 + 文字（上方消息行）共同表意，不靠颜色。
  Widget _statusIcon(BuildContext context, IngestTask t) {
    switch (t.status) {
      case IngestStatus.queued:
        return const Icon(CupertinoIcons.clock, size: 20, color: kGraphite);
      case IngestStatus.running:
        return const CupertinoActivityIndicator(radius: 9, color: kInk);
      case IngestStatus.done:
        return const Icon(
          CupertinoIcons.check_mark_circled_solid,
          size: 20,
          color: kInk,
        );
      case IngestStatus.failed:
        return const Icon(
          CupertinoIcons.exclamationmark_triangle,
          size: 20,
          color: kInk,
        );
    }
  }

  String _fmt(DateTime dt) =>
      '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')} '
      '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';

  /// US-2：SAF 多选五种格式；v2 P3：导入前选择目标分类。
  Future<void> _pick(BuildContext context, AppState state) async {
    if (!state.hasService) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('导入文档需要嵌入模型：请先在设置 → 模型准备页配置')),
      );
      return;
    }
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['pdf', 'docx', 'txt', 'md', 'csv'],
      );
      final paths = [
        for (final f in files)
          if (f.path != null) f.path!,
      ];
      if (paths.isEmpty || !context.mounted) return;
      final category = await _pickCategory(context, state);
      if (category == null || !context.mounted) return;
      await state.updateLastCategory(category);
      await state.ingestFiles(paths, category: category);
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('导入失败: $e')));
      }
    }
  }

  /// 导入目标分类选择（动作表）。
  Future<String?> _pickCategory(BuildContext context, AppState state) {
    return showIosActionSheet<String>(
      context: context,
      title: '导入到分类',
      actions: [for (final c in state.categories) IosAction(c, c)],
    );
  }

  /// 分类管理：新增 / 重命名 / 删除（删除不删文档，归「未分类」）。
  /// 以 iOS 底部弹层呈现；面板自持 TextEditingController（State.dispose 释放）。
  Future<void> _manageCategories(BuildContext context, AppState state) {
    return showIosSheet<void>(
      context: context,
      builder: (ctx) => _ManageCategoriesSheet(state: state),
    );
  }

  Future<void> _confirmRebuild(BuildContext context, AppState state) async {
    final ok = await showIosConfirm(
      context: context,
      title: '全量重建索引',
      message:
          '将对所有文档从原文重新解析、分块、嵌入。'
          '文档多时可能耗时数分钟，期间可继续浏览。',
      confirmLabel: '重建',
    );
    if (ok) {
      try {
        await state.rebuildIndex();
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('重建失败: $e')));
        }
      }
    }
  }

  Future<void> _confirmDelete(
    BuildContext context,
    AppState state,
    DocumentRecord d,
  ) async {
    final ok = await showIosConfirm(
      context: context,
      title: '删除文档',
      message: '将删除「${d.name}」及其全部分块与向量，不可恢复。',
      confirmLabel: '删除',
      destructive: true,
    );
    if (ok) {
      try {
        await state.deleteDoc(d.id);
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('删除失败: $e')));
        }
      }
    }
  }
}

/// 分类管理弹层：自持 TextEditingController，State.dispose（退出动画
/// 结束、元素卸载后）才释放，避免退出期间重建用到已 dispose 的控制器。
/// 列表用 AnimatedBuilder 监听 AppState，增删改后即时刷新。
class _ManageCategoriesSheet extends StatefulWidget {
  const _ManageCategoriesSheet({required this.state});

  final AppState state;

  @override
  State<_ManageCategoriesSheet> createState() => _ManageCategoriesSheetState();
}

class _ManageCategoriesSheetState extends State<_ManageCategoriesSheet> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    return AnimatedBuilder(
      animation: state,
      builder: (context, _) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '管理分类',
              style: TextStyle(
                fontSize: kFontTitle,
                fontWeight: FontWeight.w600,
                color: kInk,
              ),
            ),
            const SizedBox(height: 12),
            Flexible(
              child: SingleChildScrollView(
                controller: IosSheetScrollScope.maybeOf(context),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final c in state.categories) _categoryRow(context, c),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: CupertinoTextField(
                    controller: _controller,
                    placeholder: '新分类名称',
                    placeholderStyle: const TextStyle(
                      fontSize: kFontBody,
                      color: kGraphite,
                    ),
                    cursorColor: kInk,
                    style: const TextStyle(fontSize: kFontBody, color: kInk),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: kPaper,
                      borderRadius: BorderRadius.zero,
                      border: Border.all(color: kRule, width: 1),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                CupertinoButton.filled(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                  borderRadius: BorderRadius.zero,
                  onPressed: () async {
                    await state.addCategory(_controller.text);
                    _controller.clear();
                  },
                  child: const Text(
                    '添加',
                    style: TextStyle(
                      color: kPaper,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            const Text('删除分类不删除文档：其下文档自动归「未分类」。', style: kMetaStyle),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: CupertinoButton(
                color: kInk,
                borderRadius: BorderRadius.zero,
                onPressed: () => Navigator.pop(context),
                child: const Text(
                  '关闭',
                  style: TextStyle(color: kPaper, fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _categoryRow(BuildContext context, String c) {
    final state = widget.state;
    return Container(
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: kRule, width: 1)),
      ),
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              c,
              style: const TextStyle(fontSize: kFontBody, color: kInk),
            ),
          ),
          if (c != VectorStore.defaultCategory) ...[
            Tooltip(
              message: '重命名',
              child: CupertinoButton(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                minimumSize: Size.zero,
                onPressed: () async {
                  final name = await showIosTextPrompt(
                    context: context,
                    title: '重命名分类',
                    initialValue: c,
                    confirmLabel: '保存',
                  );
                  if (name != null && name.isNotEmpty) {
                    await state.renameCategory(c, name);
                  }
                },
                child: const Icon(
                  CupertinoIcons.pencil,
                  size: 20,
                  color: kGraphite,
                ),
              ),
            ),
            Tooltip(
              message: '删除',
              child: CupertinoButton(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                minimumSize: Size.zero,
                onPressed: () => state.deleteCategory(c),
                child: const Icon(CupertinoIcons.trash, size: 20, color: kInk),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

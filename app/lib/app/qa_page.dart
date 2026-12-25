import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../rag/models.dart';
import '../rag/pricing.dart';
import '../rag/token_budget.dart';
import 'app_state.dart';
import 'backend_policy.dart';
import 'ios_dialogs.dart';
import 'ios_widgets.dart';
import 'markdown_answer.dart';
import 'theme.dart';

/// v2 P1：聊天式问答 + 会话上下文（ADR-0006）+ context 显示。
/// 每轮独立检索；历史只存剥离资料后的纯 Q/A；容量将满提示开启新对话。
/// 输入框发送后自动清空（v2 bug 修复），支持多行输入。iOS 风格外壳。
class QaPage extends StatefulWidget {
  const QaPage({super.key});

  @override
  State<QaPage> createState() => _QaPageState();
}

class _UserEntry {
  _UserEntry(this.text);
  final String text;
}

class _AssistantEntry {
  String answer = '';
  List<Citation> citations = const [];
  List<SearchHit> hits = const [];
  bool busy = true;
  bool refused = false;
  bool contextFull = false;
  bool sourcesExpanded = false;
  String? error;
  String? usageLine;
  DateTime? startedAt;
  Duration? elapsed;
  final recognizers = <int, TapGestureRecognizer>{};

  void dispose() {
    for (final r in recognizers.values) {
      r.dispose();
    }
  }
}

class _QaPageState extends State<QaPage> {
  final _controller = TextEditingController();
  final _scroll = ScrollController();
  final _entries = <Object>[]; // _UserEntry | _AssistantEntry
  final _history = <SessionTurn>[];
  bool _busy = false;
  StreamSubscription<AnswerEvent>? _sub;

  /// 检索范围（v2 P3）：null = 全部分类。
  String? _scope;

  /// 「新对话」动作总线订阅（保留接缝，供外部触发）。
  AppState? _busState;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final state = AppStateScope.of(context);
    if (!identical(state, _busState)) {
      _busState?.newConversationBus.removeListener(_onNewConversationBus);
      _busState = state;
      state.newConversationBus.addListener(_onNewConversationBus);
    }
  }

  void _onNewConversationBus() {
    if (mounted) _newConversation();
  }

  @override
  void dispose() {
    _busState?.newConversationBus.removeListener(_onNewConversationBus);
    _sub?.cancel();
    for (final e in _entries) {
      if (e is _AssistantEntry) e.dispose();
    }
    _controller.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _ask() async {
    final q = _controller.text.trim();
    if (q.isEmpty || _busy) return;
    final state = AppStateScope.of(context);
    // 还没配本地模型（走了「稍后配置」或从设置里删了文件）：给说明，
    // 不让 ensureService 抛错。云端 API 后端接入后此处按后端判定。
    if (!state.hasService) {
      await showIosAlert(
        context: context,
        title: '还没有可用模型',
        message: '先在「设置 → 模型」或模型准备页下载/选择生成模型与嵌入模型，再回来提问。',
      );
      return;
    }
    // 容量预检（ADR-0006 + US-24）：按当前后端容量（本地 8192 / 云端 64000）计算，
    // 满了不发起请求，直接引导新对话。
    final contextSize = contextSizeFor(cloudActive: state.cloudActive);
    if (sessionUsageEstimate(
          _history,
          topK: state.settings.topK,
          contextSize: contextSize,
        ) >=
        1) {
      _showContextFullDialog();
      return;
    }
    setState(() {
      _busy = true;
      _entries.addAll([_UserEntry(q), _AssistantEntry()]);
      _controller.clear(); // v2 修复：发送后清空输入框
    });
    _scrollToBottom();
    final assistant = _entries.last as _AssistantEntry;
    assistant.startedAt = DateTime.now();
    try {
      final service = await state.ensureService();
      _sub = service
          .ask(
            q,
            history: List.of(_history),
            persona: state.activePersona,
            category: _scope,
          )
          .listen(
            (e) {
              if (!mounted) return;
              setState(() {
                if (e is AnswerToken) assistant.answer += e.text;
                if (e is AnswerDone) {
                  assistant.citations = e.citations;
                  assistant.hits = e.hits;
                  assistant.refused = e.refused;
                  assistant.busy = false;
                  // US-25：云端回答显示本轮 token 与估算费用（未知模型只显 token）。
                  if (e.usage != null) {
                    final cost =
                        estimateCost(state.settings.cloudModel, e.usage!);
                    assistant.usageLine =
                        '本轮 ${formatTokens(e.usage!.totalTokens)} tokens'
                        '${cost != null ? ' · ≈${formatCost(cost)}' : ''}';
                  }
                  assistant.elapsed = assistant.startedAt == null
                      ? null
                      : DateTime.now().difference(assistant.startedAt!);
                  _busy = false;
                  // 拒答轮不进历史：拒答文案不占预算，也不污染追问兜底。
                  if (!e.refused && assistant.answer.isNotEmpty) {
                    _history.add(
                      SessionTurn(question: q, answer: assistant.answer),
                    );
                  }
                  if (e.usage != null) state.notifyUsageChanged();
                }
                if (e is AnswerContextFull) {
                  assistant.contextFull = true;
                  assistant.busy = false;
                  _busy = false;
                }
                if (e is AnswerError) {
                  assistant.error = e.message;
                  assistant.busy = false;
                  _busy = false;
                }
              });
              _scrollToBottom();
              if (e is AnswerContextFull) _showContextFullDialog();
            },
            onError: (Object e) {
              if (!mounted) return;
              setState(() {
                assistant.error = e.toString();
                assistant.busy = false;
                _busy = false;
              });
            },
          );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        assistant.error = e.toString();
        assistant.busy = false;
        _busy = false;
      });
    }
  }

  /// ADR-0006：新对话清空屏幕记录、会话历史与模型侧上下文。
  Future<void> _newConversation({bool skipConfirm = false}) async {
    if (_busy) return;
    final state = AppStateScope.of(context);
    if (!skipConfirm && _entries.isNotEmpty) {
      final ok = await showIosConfirm(
        context: context,
        title: '开启新对话',
        message: '将清空当前屏幕上的问答记录与模型上下文，不可恢复。',
        confirmLabel: '新对话',
        destructive: true,
      );
      if (!ok || !mounted) return;
    }
    await state.resetSession();
    if (!mounted) return;
    setState(() {
      for (final e in _entries) {
        if (e is _AssistantEntry) e.dispose();
      }
      _entries.clear();
      _history.clear();
    });
  }

  Future<void> _showContextFullDialog() async {
    final ok = await showIosConfirm(
      context: context,
      title: '上下文将满',
      message:
          '当前会话已接近模型上下文容量上限。'
          '开启新对话后可继续提问（屏幕上的问答记录会清空）。',
      confirmLabel: '开启新对话',
      cancelLabel: '稍后',
    );
    if (ok && mounted) _newConversation(skipConfirm: true);
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  /// US-6：点引用标记 → 来源文档名 + 分块原文。
  void _tapMarker(_AssistantEntry entry, int marker) {
    final c = entry.citations.where((c) => c.marker == marker).firstOrNull;
    if (c == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('答案完成后可展开引用来源')));
      return;
    }
    _showSourceSheet(
      title: '来源 [${c.marker}]',
      subtitle: '${c.documentName} · 分块 #${c.chunkIndex + 1}',
      text: c.chunkText,
    );
  }

  /// v2 P1：context 面板点命中 → 分块原文 + 相似度。
  void _showHitSheet(SearchHit hit) {
    _showSourceSheet(
      title: hit.documentName,
      subtitle:
          '相似度 ${hit.score.toStringAsFixed(3)} · 分块 #${hit.chunkIndex + 1}',
      text: hit.chunkText,
    );
  }

  void _showSourceSheet({
    required String title,
    required String subtitle,
    required String text,
  }) {
    showIosSheet<void>(
      context: context,
      builder: (ctx) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: TextStyle(
                        fontSize: kFontTitle,
                        fontWeight: FontWeight.w600,
                        color: kInk,
                      ),
                    ),
                  ),
                  CupertinoButton(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: Size.zero,
                    onPressed: () => Navigator.pop(ctx),
                    child: const Icon(
                      CupertinoIcons.xmark,
                      size: 22,
                      color: kGraphite,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(subtitle, style: kMetaStyle),
              const SizedBox(height: 12),
              Flexible(
                // 普通 Text 而非 SelectableText：后者的选择手势含 Pan
                // 识别器，会抢走垂直拖拽 → 滚动/到顶下滑关闭全部失效。
                child: SingleChildScrollView(
                  controller: IosSheetScrollScope.maybeOf(ctx),
                  child: Text(
                    text,
                    style: TextStyle(
                      fontSize: kFontBody,
                      color: kInk,
                      height: 1.6,
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = AppStateScope.of(context);
    // US-24：页头占用百分比跟当前后端容量（切换后端即重算）。
    final usage = sessionUsageEstimate(
      _history,
      topK: state.settings.topK,
      contextSize: contextSizeFor(cloudActive: state.cloudActive),
    );
    // 电子纸靠字重与墨色深浅表达用量档位，不靠红/橙。
    final usageStyle = TextStyle(
      fontSize: kFontCaption,
      fontFamily: 'monospace',
      color: usage >= 0.75 ? kInk : kGraphite,
      fontWeight: usage >= 1 ? FontWeight.w600 : FontWeight.w400,
    );
    return EinkPageScaffold(
      title: '知识库问答',
      code: '01 / CONVERSATION',
      scrollable: false,
      // 左边新建对话、右边上下文用量：标题居中不受两侧宽度影响（对齐 RAGchat）。
      leading: IosNavBarAction(
        icon: CupertinoIcons.add_circled,
        tooltip: '新对话',
        onPressed: _busy ? null : () => _newConversation(),
      ),
      actions: [
        Tooltip(
          message: '会话上下文占用：历史问答 / 可用预算\n满后需开启新对话',
          child: Padding(
            padding: const EdgeInsets.only(right: 4),
            child: Text('${(usage * 100).round()}%', style: usageStyle),
          ),
        ),
      ],
      body: Column(
        children: [
          if (state.categories.length > 1)
            IosPillBar(
              labels: state.categories,
              selected: _scope,
              onSelected: (v) => setState(() => _scope = v),
            ),
          Expanded(
            child: ListView(
              controller: _scroll,
              padding: const EdgeInsets.fromLTRB(
                kPageMargin,
                8,
                kPageMargin,
                24,
              ),
              children: [
                if (_entries.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 32),
                    child: Text(
                      '导入文档后输入问题。\n答案附 [n] 引用标记，点击可核查来源段落；'
                      '知识库没有相关内容时会明确拒答。\n追问会自动联系上一轮问题；'
                      '上下文将满时请开启新对话。',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: kFontBody,
                        color: kGraphite,
                      ),
                    ),
                  ),
                for (final e in _entries) _entryWidget(e),
              ],
            ),
          ),
          _inputBar(context),
        ],
      ),
    );
  }

  Widget _inputBar(BuildContext context) {
    // 键盘收起时给悬浮 dock 让位；键盘弹起时 dock 已滑走，只需常规留白。
    final keyboardOpen = KeyboardDockScope.of(context);
    // 系统底部 inset 用 viewPadding 取常量（不受键盘影响），避免收起瞬间跳一下。
    final navInset = MediaQuery.viewPaddingOf(context).bottom;
    return AnimatedPadding(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      padding: EdgeInsets.fromLTRB(
        kPageMargin,
        8,
        kPageMargin,
        keyboardOpen ? 8 : kDockReserve + navInset,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: CupertinoTextField(
              controller: _controller,
              minLines: 1,
              maxLines: 4,
              textInputAction: TextInputAction.newline,
              placeholder: '输入中文问题…',
              placeholderStyle: const TextStyle(
                fontSize: kFontBody,
                color: kGraphite,
              ),
              cursorColor: kInk,
              style: const TextStyle(fontSize: kFontBody, color: kInk),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: kPaper,
                borderRadius: BorderRadius.zero,
                border: Border.all(color: kRule, width: 1),
              ),
            ),
          ),
          const SizedBox(width: 8),
          _busy
              ? CupertinoButton(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                  color: kGraphite,
                  borderRadius: BorderRadius.zero,
                  onPressed: () => AppStateScope.of(context).stopGeneration(),
                  child: const Text(
                    '停止',
                    style: TextStyle(
                      color: kPaper,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                )
              : CupertinoButton.filled(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                  borderRadius: BorderRadius.zero,
                  onPressed: _ask,
                  child: const Icon(
                    CupertinoIcons.arrow_up,
                    size: 20,
                    color: kPaper,
                  ),
                ),
        ],
      ),
    );
  }

  Widget _entryWidget(Object e) {
    if (e is _UserEntry) {
      return Align(
        alignment: Alignment.centerRight,
        child: Container(
          margin: const EdgeInsets.only(bottom: 12, left: 48),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: const BoxDecoration(color: kInk),
          child: Text(
            e.text,
            style: const TextStyle(
              fontSize: kFontBody,
              color: kPaper,
              height: 1.55,
            ),
          ),
        ),
      );
    }
    final a = e as _AssistantEntry;
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 12, right: 24),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: kPanel,
          border: Border.all(color: kRule, width: 1),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (a.contextFull)
              _noticeRow(
                icon: CupertinoIcons.hourglass,
                emphasis: true,
                text: '上下文将满，本轮未生成。请开启新对话。',
              ),
            if (a.error != null)
              _noticeRow(
                icon: CupertinoIcons.exclamationmark_circle,
                emphasis: true,
                text: '生成失败: ${a.error}',
              ),
            if (a.refused)
              _noticeRow(
                icon: CupertinoIcons.info_circle,
                text: '知识库中未找到相关内容：检索相似度低于阈值，不编造答案。',
              ),
            if (!a.busy &&
                a.answer.isEmpty &&
                !a.refused &&
                a.error == null &&
                !a.contextFull)
              _noticeRow(
                icon: CupertinoIcons.stop_circle,
                text: '本轮未生成答案文本（可能已停止）。',
              ),
            if (a.answer.isNotEmpty && !a.refused)
              MarkdownAnswer(
                text: a.answer,
                recognizers: a.recognizers,
                onCitationTap: (m) => _tapMarker(a, m),
              ),
            if (!a.busy && a.usageLine != null && !a.refused)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  a.usageLine!,
                  key: const ValueKey('answer-usage'),
                  style: kMonoMetaStyle.copyWith(color: kInk),
                ),
              ),
            if (a.busy)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: SizedBox(
                  width: 14,
                  height: 14,
                  child: CupertinoActivityIndicator(radius: 7, color: kInk),
                ),
              ),
            if (!a.busy && a.hits.isNotEmpty) _sourcesPanel(a),
            if (!a.busy && a.answer.isNotEmpty) _answerFooter(a),
          ],
        ),
      ),
    );
  }

  /// v2：答案耗时 + 复制按钮（说明字号）。
  Widget _answerFooter(_AssistantEntry a) {
    const secondary = kGraphite;
    final secs = a.elapsed == null
        ? null
        : (a.elapsed!.inMilliseconds / 1000).toStringAsFixed(1);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          if (secs != null) Text('耗时 ${secs}s', style: kMonoMetaStyle),
          const Spacer(),
          CupertinoButton(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            minimumSize: Size.zero,
            onPressed: () => _copyAnswer(a),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(CupertinoIcons.doc_on_doc, size: 14, color: secondary),
                const SizedBox(width: 4),
                Text(
                  '复制',
                  style: TextStyle(fontSize: kFontCaption, color: secondary),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _copyAnswer(_AssistantEntry a) async {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('已复制答案')));
    await Clipboard.setData(ClipboardData(text: a.answer));
  }

  /// 电子纸提示行：纸底 + 左侧粗线 + 图标形状 + 文字本身表意（不靠颜色）。
  /// [emphasis] 用于失败/容量将满等需更强提醒的状态（墨色粗线 + 墨色图标）。
  Widget _noticeRow({
    required IconData icon,
    required String text,
    bool emphasis = false,
  }) {
    final bar = emphasis ? kInk : kGraphite;
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: kPaper,
        border: Border(left: BorderSide(color: bar, width: 3)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: bar),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                fontSize: kFontBody,
                color: kInk,
                height: 1.5,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// v2 P1：本轮检索 context 展示——全部命中 + 相似度，点开看原文。
  Widget _sourcesPanel(_AssistantEntry a) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(
            onTap: () => setState(() => a.sourcesExpanded = !a.sourcesExpanded),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  a.sourcesExpanded
                      ? CupertinoIcons.chevron_up
                      : CupertinoIcons.chevron_down,
                  size: 16,
                  color: kInk,
                ),
                const SizedBox(width: 4),
                Text(
                  '参考来源 (${a.hits.length})',
                  style: const TextStyle(
                    color: kInk,
                    fontSize: kFontCaption,
                    fontWeight: FontWeight.w600,
                    decoration: TextDecoration.underline,
                    decorationColor: kInk,
                  ),
                ),
              ],
            ),
          ),
          if (a.sourcesExpanded)
            for (final h in a.hits)
              GestureDetector(
                onTap: () => _showHitSheet(h),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  decoration: const BoxDecoration(
                    border: Border(top: BorderSide(color: kRule, width: 1)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        h.documentName,
                        style: TextStyle(
                          fontSize: kFontCaption,
                          fontWeight: FontWeight.w600,
                          color: kInk,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '相似度 ${h.score.toStringAsFixed(2)} · 分块 #${h.chunkIndex + 1} · '
                        '${h.chunkText.replaceAll(RegExp(r'\s+'), ' ')}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: kMetaStyle,
                      ),
                    ],
                  ),
                ),
              ),
        ],
      ),
    );
  }
}

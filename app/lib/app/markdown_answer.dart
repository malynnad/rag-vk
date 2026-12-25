// 对话答案的 Markdown 渲染（电子纸样式）。
//
// 解析交给 dart-lang 的 markdown 包（纯 Dart，只取 AST），样式与引用标记由本文件自绘：
// - 固定浅色、零圆角、无彩色：标题与加粗靠字重，代码块/表头靠 kPanel 底色 + 1px kRule 细线；
// - [n] 引用标记仍可点：复用消息级持有的 TapGestureRecognizer，流式逐 token 重建不泄漏；
// - 行内代码里的 [n] 不当引用（代码是原文，不可点）。
// ignore: deprecated_member_use
import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// 块级元素之间的留白。
const double _kBlockGap = 8;

/// 列表项/引用内的紧凑留白。
const double _kTightGap = 4;

/// 普通段落样式（正文 13 / 行高 1.6 / 墨色，对齐 RAGchat 答案行高）。
const TextStyle kAnswerBaseStyle = TextStyle(
  fontSize: kFontBody,
  height: 1.6,
  color: kInk,
);

/// 把模型输出的 Markdown 答案渲染成电子纸样式。
///
/// 流式期间 [text] 每个 token 都会变一次：无状态解析 + 复用同一批
/// [recognizers]，避免手势识别器随重建累积。
class MarkdownAnswer extends StatelessWidget {
  const MarkdownAnswer({
    super.key,
    required this.text,
    required this.recognizers,
    required this.onCitationTap,
    this.style = kAnswerBaseStyle,
  });

  final String text;

  /// 消息级手势识别器缓存：同一编号复用同一个识别器。
  final Map<int, TapGestureRecognizer> recognizers;

  /// 点中 [n] 引用标记时回调编号。
  final void Function(int marker) onCitationTap;

  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    if (text.trim().isEmpty) return const SizedBox.shrink();
    // 每次 build 新建 Document：解析器持有引用表等可变状态，不能共享实例。
    final nodes = md.Document(
      extensionSet: md.ExtensionSet.gitHubFlavored,
    ).parse(text);
    final children = _Renderer(recognizers, onCitationTap, style).blocks(nodes);
    if (children.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: children,
    );
  }
}

/// 可渲染为独立块的标签：列表项、引用等容器里混合内联与块级子节点时据此切分。
const _blockTags = <String>{
  'p',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'ul',
  'ol',
  'pre',
  'blockquote',
  'hr',
  'table',
  'div',
};

class _Renderer {
  _Renderer(this.recognizers, this.onTap, this.base);

  final Map<int, TapGestureRecognizer> recognizers;
  final void Function(int) onTap;
  final TextStyle base;

  /// 渲染一组块级节点，块间留白 [gap]。
  List<Widget> blocks(List<md.Node> nodes, {TextStyle? style, double gap = _kBlockGap}) {
    final s = style ?? base;
    final out = <Widget>[];
    for (final n in nodes) {
      final w = block(n, s);
      if (w == null) continue;
      if (out.isNotEmpty) out.add(SizedBox(height: gap));
      out.add(w);
    }
    return out;
  }

  Widget? block(md.Node node, TextStyle s) {
    if (node is md.Text) {
      final w = paragraph([node], s);
      return w;
    }
    if (node is! md.Element) return null;
    switch (node.tag) {
      case 'p':
        return paragraph(node.children ?? const [], s);
      case 'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6':
        return heading(node, s);
      case 'ul':
        return list(node, s, ordered: false);
      case 'ol':
        return list(node, s, ordered: true);
      case 'pre':
        return codeBlock(node, s);
      case 'blockquote':
        return quote(node, s);
      case 'hr':
        return Container(height: 1, width: double.infinity, color: kRule);
      case 'table':
        return table(node, s);
      default:
        final children = node.children ?? const <md.Node>[];
        if (children.any(_isBlock)) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: blocks(children, style: s),
          );
        }
        return paragraph(children, s);
    }
  }

  static bool _isBlock(md.Node n) =>
      n is md.Element && _blockTags.contains(n.tag);

  /// 段落：纯内联节点走富文本；混合块级（如 li 里嵌列表）按块拆开。
  Widget? paragraph(List<md.Node> children, TextStyle s) {
    final inline = _InlineBuilder(recognizers, onTap, s).build(children);
    if (inline.isEmpty) return null;
    return Text.rich(TextSpan(style: s, children: inline));
  }

  Widget heading(md.Element node, TextStyle s) {
    final level = int.tryParse(node.tag.substring(1)) ?? 3;
    // 只用三档字号：h1 用标题档，h2 及以下回正文档，层级靠字重区分。
    final hs = s.copyWith(
      fontSize: level == 1 ? kFontTitle : kFontBody,
      fontWeight: level <= 2 ? FontWeight.w700 : FontWeight.w600,
      height: 1.4,
      color: kInk,
    );
    final inline =
        _InlineBuilder(recognizers, onTap, hs).build(node.children ?? const []);
    return Text.rich(TextSpan(style: hs, children: inline));
  }

  Widget list(md.Element node, TextStyle s, {required bool ordered}) {
    final start = int.tryParse(node.attributes['start'] ?? '') ?? 1;
    final rows = <Widget>[];
    var index = start;
    for (final child in node.children ?? const <md.Node>[]) {
      if (child is! md.Element || child.tag != 'li') continue;
      final marker = ordered ? '$index.' : '•';
      index++;
      final row = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 26,
            child: Text(
              marker,
              style: s.copyWith(color: kGraphite, fontWeight: FontWeight.w600),
            ),
          ),
          Expanded(child: _listItem(child, s)),
        ],
      );
      if (rows.isNotEmpty) rows.add(const SizedBox(height: _kTightGap));
      rows.add(row);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: rows,
    );
  }

  /// 列表项内容：紧列表是内联节点直排，松列表会包 p，还可能带嵌套列表/代码块。
  Widget _listItem(md.Element li, TextStyle s) {
    final children = li.children ?? const <md.Node>[];
    if (!children.any(_isBlock)) {
      final inline = _InlineBuilder(recognizers, onTap, s).build(children);
      return Text.rich(TextSpan(style: s, children: inline));
    }
    // 混合场景（文本 + 嵌套列表）：把连续内联节点攒成段落再切块。
    final parts = <Widget>[];
    var pending = <md.Node>[];
    void flush() {
      if (pending.isEmpty) return;
      final w = paragraph(pending, s);
      if (w != null) {
        if (parts.isNotEmpty) parts.add(const SizedBox(height: _kTightGap));
        parts.add(w);
      }
      pending = <md.Node>[];
    }

    for (final n in children) {
      if (_isBlock(n)) {
        flush();
        final w = block(n, s);
        if (w != null) {
          if (parts.isNotEmpty) parts.add(const SizedBox(height: _kTightGap));
          parts.add(w);
        }
      } else {
        pending.add(n);
      }
    }
    flush();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: parts,
    );
  }

  Widget codeBlock(md.Element node, TextStyle s) {
    final codeEl =
        (node.children ?? const <md.Node>[]).whereType<md.Element>().firstOrNull;
    final raw = codeEl?.textContent ?? node.textContent;
    // 围栏代码块尾随换行只是语法，不是内容。
    final code = raw.endsWith('\n') ? raw.substring(0, raw.length - 1) : raw;
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: kPanel,
        border: Border.all(color: kRule, width: 1),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.all(10),
        child: Text(
          code,
          style: const TextStyle(
            fontFamily: 'monospace',
            fontSize: kFontCaption,
            height: 1.5,
            color: kInk,
          ),
        ),
      ),
    );
  }

  Widget quote(md.Element node, TextStyle s) {
    final qs = s.copyWith(color: kGraphite);
    return Container(
      padding: const EdgeInsets.only(left: 10),
      decoration: const BoxDecoration(
        border: Border(left: BorderSide(color: kRule, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: blocks(node.children ?? const [], style: qs, gap: _kTightGap),
      ),
    );
  }

  Widget table(md.Element node, TextStyle s) {
    final rows = <TableRow>[];
    for (final section in node.children ?? const <md.Node>[]) {
      if (section is! md.Element) continue;
      if (section.tag == 'thead' || section.tag == 'tbody') {
        for (final tr in section.children ?? const <md.Node>[]) {
          if (tr is md.Element && tr.tag == 'tr') {
            rows.add(_tableRow(tr, s, header: section.tag == 'thead'));
          }
        }
      } else if (section.tag == 'tr') {
        rows.add(_tableRow(section, s, header: false));
      }
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    final columns = rows.first.children.length;
    return Table(
      defaultVerticalAlignment: TableCellVerticalAlignment.top,
      border: TableBorder.all(color: kRule, width: 1, borderRadius: BorderRadius.zero),
      columnWidths: {
        for (var i = 0; i < columns; i++) i: const FlexColumnWidth(),
      },
      children: rows,
    );
  }

  TableRow _tableRow(md.Element tr, TextStyle s, {required bool header}) {
    final cells = <Widget>[];
    for (final cell in tr.children ?? const <md.Node>[]) {
      if (cell is! md.Element || (cell.tag != 'th' && cell.tag != 'td')) continue;
      final cs = s.copyWith(
        fontSize: kFontCaption,
        height: 1.5,
        color: kInk,
        fontWeight: header ? FontWeight.w700 : FontWeight.w400,
      );
      final align = switch (cell.attributes['align']) {
        'center' => TextAlign.center,
        'right' => TextAlign.right,
        _ => TextAlign.left,
      };
      final inline = _InlineBuilder(recognizers, onTap, cs)
          .build(cell.children ?? const []);
      cells.add(
        Container(
          color: header ? kPanel : null,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Text.rich(
            TextSpan(style: cs, children: inline),
            textAlign: align,
          ),
        ),
      );
    }
    return TableRow(children: cells);
  }
}

/// 内联节点 → TextSpan：
/// - 软换行（段落内单换行）按中英文决定折叠成空或空格（与 HTML 渲染一致）；
///   硬换行（行尾两空格 / `<br>`）保留换行；
/// - 文本节点里的 [n] 拆成可点引用；行内代码不参与引用解析。
class _InlineBuilder {
  _InlineBuilder(this.recognizers, this.onTap, this.base);

  final Map<int, TapGestureRecognizer> recognizers;
  final void Function(int) onTap;
  final TextStyle base;

  final List<InlineSpan> _out = [];

  /// 行尾的软换行要等下一个字符到了才知道折不折成空格。
  bool _pendingSoft = false;
  String? _lastChar;

  List<InlineSpan> build(List<md.Node> nodes) {
    for (final n in nodes) {
      _add(n, base);
    }
    return _out;
  }

  void _add(md.Node node, TextStyle style) {
    if (node is md.Text) {
      _addMarkdownText(node.text, style);
      return;
    }
    if (node is! md.Element) return;
    switch (node.tag) {
      case 'strong':
        _addChildren(node, style.merge(const TextStyle(fontWeight: FontWeight.w700)));
      case 'em':
        _addChildren(node, style.merge(const TextStyle(fontStyle: FontStyle.italic)));
      case 'del':
        _addChildren(
          node,
          style.merge(const TextStyle(decoration: TextDecoration.lineThrough)),
        );
      case 'code':
        // 行内代码：等宽 + Reading Surface 底，原文渲染，不进引用解析。
        _pushPlain(
          node.textContent,
          style.merge(
            const TextStyle(
              fontFamily: 'monospace',
              backgroundColor: kPanel,
            ),
          ),
        );
      case 'a':
        _addChildren(
          node,
          style.merge(
            const TextStyle(
              color: kInk,
              decoration: TextDecoration.underline,
              decorationColor: kInk,
              decorationThickness: 1,
            ),
          ),
        );
      case 'br':
        _pendingSoft = false;
        _pushRaw('\n', style);
      case 'img':
        final alt = node.attributes['alt'] ?? '';
        if (alt.isNotEmpty) {
          _pushPlain('[图: $alt]', style.copyWith(color: kGraphite));
        }
      case 'input':
        // GFM 任务列表：☑ / ☐ 用几何字符表意，不依赖彩色。
        _pushPlain(node.attributes['checked'] == 'true' ? '☑ ' : '☐ ', style);
      default:
        _addChildren(node, style);
    }
  }

  void _addChildren(md.Element node, TextStyle style) {
    for (final c in node.children ?? const <md.Node>[]) {
      _add(c, style);
    }
  }

  /// 文本节点：按换行切成段，段内解析 [n] 引用。
  void _addMarkdownText(String text, TextStyle style) {
    var start = 0;
    while (start < text.length) {
      final nl = text.indexOf('\n', start);
      if (nl == -1) {
        _pushCitationText(text.substring(start), style);
        return;
      }
      if (nl > start) _pushCitationText(text.substring(start, nl), style);
      _pendingSoft = true;
      start = nl + 1;
    }
  }

  void _pushCitationText(String segment, TextStyle style) {
    if (segment.isEmpty) return;
    _resolveBreak(segment, style);
    var last = 0;
    for (final m in _citationPattern.allMatches(segment)) {
      if (m.start > last) _append(segment.substring(last, m.start), style);
      _appendCitation(m.group(0)!, int.parse(m.group(1)!), style);
      last = m.end;
    }
    if (last < segment.length) _append(segment.substring(last), style);
  }

  void _pushPlain(String text, TextStyle style) {
    if (text.isEmpty) return;
    var start = 0;
    while (start < text.length) {
      final nl = text.indexOf('\n', start);
      if (nl == -1) {
        _resolveBreak(text.substring(start), style);
        _append(text.substring(start), style);
        return;
      }
      if (nl > start) {
        _resolveBreak(text.substring(start, nl), style);
        _append(text.substring(start, nl), style);
      }
      _pendingSoft = false;
      _append('\n', style);
      start = nl + 1;
    }
  }

  static final _citationPattern = RegExp(r'\[(\d+)\]');

  /// 处理挂起的软换行：前一个字符与下一个字符都不是中日韩字符时折成一个空格。
  void _resolveBreak(String nextText, TextStyle style) {
    if (!_pendingSoft) return;
    _pendingSoft = false;
    final prev = _lastChar;
    if (prev != null && !_isCjk(prev) && !_isCjk(nextText[0])) {
      _append(' ', style);
    }
  }

  void _appendCitation(String marker, int index, TextStyle style) {
    final recognizer = recognizers.putIfAbsent(
      index,
      () => TapGestureRecognizer()..onTap = () => onTap(index),
    );
    final span = TextSpan(
      text: marker,
      style: style.copyWith(
        color: kInk,
        fontWeight: FontWeight.w600,
        decoration: TextDecoration.underline,
        decorationColor: kInk,
        decorationThickness: 1,
      ),
      recognizer: recognizer,
    );
    _out.add(span);
    _lastChar = ']';
  }

  void _pushRaw(String s, TextStyle style) {
    if (s.isEmpty) return;
    _out.add(TextSpan(text: s, style: style));
    _lastChar = _lastRune(s);
  }

  void _append(String s, TextStyle style) {
    if (s.isEmpty) return;
    _out.add(TextSpan(text: s, style: style));
    _lastChar = _lastRune(s);
  }

  static String _lastRune(String s) => String.fromCharCode(s.runes.last);

  /// 中日韩统一表意文字与全角标点：中文之间不因软换行插入空格。
  static bool _isCjk(String ch) {
    final c = ch.codeUnitAt(0);
    return (c >= 0x2E80 && c <= 0x9FFF) ||
        (c >= 0xF900 && c <= 0xFAFF) ||
        (c >= 0xFF00 && c <= 0xFFEF);
  }
}

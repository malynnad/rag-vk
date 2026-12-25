// 对话答案 Markdown 渲染：格式生效、原始标记不泄漏、[n] 引用仍可点。
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rag_kb/app/markdown_answer.dart';
import 'package:rag_kb/app/theme.dart';

void main() {
  Future<
      (
        List<int>,
        Map<int, TapGestureRecognizer>,
      )> pump(
    WidgetTester tester,
    String text, {
    Map<int, TapGestureRecognizer>? recognizers,
  }) async {
    final rec = recognizers ?? <int, TapGestureRecognizer>{};
    final taps = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: MarkdownAnswer(
                text: text,
                recognizers: rec,
                onCitationTap: taps.add,
              ),
            ),
          ),
        ),
      ),
    );
    addTearDown(() {
      for (final r in rec.values) {
        r.dispose();
      }
    });
    return (taps, rec);
  }

  /// 页面上所有 RichText 的纯文本（Text.rich 底层也是 RichText）。
  List<String> plainTexts(WidgetTester tester) => tester
      .widgetList<RichText>(find.byType(RichText))
      .map((r) => r.text.toPlainText())
      .toList();

  /// 深度优先遍历某段 RichText 的所有 TextSpan。
  Iterable<TextSpan> spansOf(RichText rich) sync* {
    Iterable<TextSpan> walk(InlineSpan span) sync* {
      if (span is TextSpan) {
        yield span;
        for (final c in span.children ?? const <InlineSpan>[]) {
          yield* walk(c);
        }
      }
    }

    yield* walk(rich.text);
  }

  TextSpan spanWith(RichText rich, String text) =>
      spansOf(rich).firstWhere((s) => s.text == text);

  RichText richWith(WidgetTester tester, String containing) => tester
      .widgetList<RichText>(find.byType(RichText))
      .firstWhere((r) => r.text.toPlainText().contains(containing));

  testWidgets('**加粗** 渲染为字重而非原始星号，[1] 引用可点', (tester) async {
    final (taps, rec) = await pump(tester, '这是**加粗**内容和[1]引用');

    final all = plainTexts(tester).join('\n');
    expect(all.contains('**'), isFalse, reason: '原始 ** 标记不得出现在界面');
    expect(all, contains('这是加粗内容和[1]引用'));

    final rich = richWith(tester, '这是加粗');
    final bold = spanWith(rich, '加粗');
    expect(bold.style?.fontWeight, FontWeight.w700);

    final cite = spanWith(rich, '[1]');
    expect(cite.recognizer, isA<TapGestureRecognizer>());
    expect(rec.keys, contains(1));
    (cite.recognizer! as TapGestureRecognizer).onTap!();
    expect(taps, [1]);
  });

  testWidgets('同一引用编号在多次重建中复用同一识别器', (tester) async {
    final rec = <int, TapGestureRecognizer>{};
    await pump(tester, '第一版[1]', recognizers: rec);
    final first = rec[1];
    await pump(tester, '第二版内容更长了[1]', recognizers: rec);
    expect(identical(rec[1], first), isTrue, reason: '流式重建不得新建识别器');
  });

  testWidgets('标题、无序/有序列表、嵌套列表去标记并按块排版', (tester) async {
    await pump(
      tester,
      '# 补贴标准\n\n'
      '- 第一条[1]\n'
      '- 第二条\n\n'
      '1. 学历\n'
      '2. 年龄\n'
      '   - 子项甲\n'
      '   - 子项乙',
    );

    final all = plainTexts(tester).join('\n');
    expect(all.contains('##'), isFalse, reason: '标题 # 标记不得原样显示');
    expect(all, contains('补贴标准'));
    expect(all, contains('第一条[1]'));
    expect(all, contains('学历'));
    expect(all, contains('子项甲'));
    expect(find.text('•'), findsNWidgets(4), reason: '无序项与嵌套项都用圆点标记');
    expect(find.text('1.'), findsOneWidget);
    expect(find.text('2.'), findsOneWidget);

    final heading = spanWith(richWith(tester, '补贴标准'), '补贴标准');
    expect(heading.style?.fontWeight, FontWeight.w700);
    expect(heading.style?.fontSize, kFontTitle, reason: 'h1 用标题档 18');
    expect(kAnswerBaseStyle.fontSize, kFontBody, reason: '正文档 13');
  });

  testWidgets('GFM 表格渲染为无竖线的表格，单元格引用可点', (tester) async {
    final (taps, _) = await pump(
      tester,
      '| 项目 | 金额 |\n'
      '| --- | ---: |\n'
      '| 补贴 | 5000元[1] |',
    );

    final all = plainTexts(tester).join('\n');
    expect(all.contains('|'), isFalse, reason: '竖线不得原样显示');
    expect(all.contains('---'), isFalse, reason: '分隔行不得原样显示');
    expect(all, contains('项目'));
    expect(all, contains('金额'));
    expect(all, contains('补贴'));
    expect(all, contains('5000元[1]'));
    expect(find.byType(Table), findsOneWidget);

    final cite = spanWith(richWith(tester, '5000元'), '[1]');
    (cite.recognizer! as TapGestureRecognizer).onTap!();
    expect(taps, [1]);
  });

  testWidgets('围栏代码块保留原文与缩进，内部 [2] 不当引用', (tester) async {
    final (_, rec) = await pump(
      tester,
      '示例：\n\n'
      '```dart\n'
      'final x = [2] + 1;\n'
      '  print(x);\n'
      '```\n\n'
      '正文[1]',
    );

    expect(
      find.textContaining('final x = [2] + 1;'),
      findsOneWidget,
      reason: '代码块内容原样显示',
    );
    expect(rec.containsKey(2), isFalse, reason: '代码里的 [2] 不是引用');
    expect(rec.containsKey(1), isTrue);
  });

  testWidgets('行内代码保留星号原文，不参与加粗与引用解析', (tester) async {
    final (_, rec) = await pump(tester, '见 `a**b**` 与 `[3]`，正文[2]');

    final all = plainTexts(tester).join('\n');
    expect(all, contains('a**b**'), reason: '行内代码里的 ** 是原文');
    expect(all, contains('与 [3]'));
    expect(rec.keys, [2], reason: '只有正文里的 [2] 是引用');
    final code = spanWith(richWith(tester, 'a**b**'), 'a**b**');
    expect(code.style?.fontFamily, 'monospace');
  });

  testWidgets('软换行：中文之间不留空格，英文之间折成空格；硬换行保留', (tester) async {
    await pump(tester, '中文第一行\n中文续行\n\nEnglish line\nnext line\n\n第一行  \n第二行');

    final all = plainTexts(tester).join('\n');
    expect(all, contains('中文第一行中文续行'));
    expect(all, contains('English line next line'));
    expect(all, contains('第一行\n第二行'));
  });

  testWidgets('引用段落与分隔线可渲染，空文本不抛错', (tester) async {
    await pump(tester, '> 注意：以资料为准\n\n---\n\n正文');

    final all = plainTexts(tester).join('\n');
    expect(all, contains('注意：以资料为准'));
    expect(all.contains('>'), isFalse);
    expect(all.contains('---'), isFalse);

    await pump(tester, '   ');
    expect(find.byType(RichText), findsNothing);
  });
}

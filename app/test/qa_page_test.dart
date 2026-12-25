import 'dart:convert';
import 'dart:typed_data';

// ignore: deprecated_member_use
import 'package:flutter/cupertino.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rag_kb/app/app_state.dart';
import 'package:rag_kb/app/ios_dialogs.dart';
import 'package:rag_kb/app/qa_page.dart';
import 'package:rag_kb/app/settings.dart';
import 'package:rag_kb/app/theme.dart';
import 'package:rag_kb/rag/models.dart';
import 'package:rag_kb/rag/rag_service.dart';

import 'fakes/fake_gateway.dart';
import 'helpers.dart';

/// US-11 主机 widget 验证（iOS 化）：输入框发送后清空、问答同页气泡、
/// 新对话清空。经 debugServiceFactory 注入 FakeGateway 服务，绕开 native 加载。
void main() {
  Future<(AppState, RagService)> buildState({FakeGateway? gateway}) async {
    // widget 测试在 fake-async 沙箱：必须用同 isolate 的 ffi 工厂，否则挂起。
    final store = await openTestStore(inIsolate: false);
    final service = RagService(
      gateway: gateway ?? FakeGateway(),
      store: store,
      refusalThreshold: 0.05,
    );
    addTearDown(() async {
      await service.dispose();
      await store.close();
    });
    final state = AppState();
    state.settings = AppSettings(confirmed: true);
    state.debugServiceFactory = () async => service;
    return (state, service);
  }

  Widget wrap(AppState state) => MaterialApp(
        theme: buildLightTheme(),
        localizationsDelegates: const [DefaultCupertinoLocalizations.delegate],
        builder: (c, child) =>
            iosAppBuilder(c, child, theme: buildCupertinoLightTheme()),
        home: AppStateScope(state: state, child: const QaPage()),
      );

  /// 流式生成期间转圈动画不停，不能 pumpAndSettle；有界轮询等它结束。
  Future<void> pumpUntilIdle(WidgetTester tester) async {
    for (var i = 0; i < 200; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      if (find.byType(CupertinoActivityIndicator).evaluate().isEmpty) return;
    }
    fail('生成未在预期帧数内结束');
  }

  Future<void> ingestDoc(RagService service) => service.ingest(
        fileName: '长城.txt',
        bytes: Uint8List.fromList(
            utf8.encode('长城是中国古代的军事防御工程。长城总长度超过两万公里。')),
      );

  testWidgets('发送后输入框自动清空，问题与答案同页显示（US-11）', (tester) async {
    final (state, service) = await buildState();
    await ingestDoc(service);
    await tester.pumpWidget(wrap(state));

    await tester.enterText(find.byType(CupertinoTextField), '长城有多长？');
    await tester.tap(find.byIcon(CupertinoIcons.arrow_up));
    await tester.pump();

    final field = tester.widget<CupertinoTextField>(find.byType(CupertinoTextField));
    expect(field.controller!.text, isEmpty, reason: '发送后输入框必须清空');
    expect(field.maxLines, 4, reason: '长问题应可多行显示');
    expect(find.text('长城有多长？'), findsOneWidget, reason: '问题气泡留在页面');

    await pumpUntilIdle(tester);

    // 答案经 Markdown 渲染（[n] 可点），用 RichText 纯文本断言内容
    final rich = tester.widgetList<RichText>(find.byType(RichText));
    expect(rich.any((r) => r.text.toPlainText().contains('根据资料')), isTrue,
        reason: '答案应在同页流式显示');
    expect(find.textContaining('参考来源'), findsOneWidget,
        reason: '每条答案带 context 面板入口');
    expect(find.byKey(const ValueKey('answer-usage')), findsNothing,
        reason: '本地回答不显示用量与费用');
  });

  testWidgets('云端回答气泡下显示本轮 token 与估算费用（US-25）', (tester) async {
    final (state, service) = await buildState(gateway: ReportingFakeGateway());
    await ingestDoc(service);
    await tester.pumpWidget(wrap(state));

    await tester.enterText(find.byType(CupertinoTextField), '长城有多长？');
    await tester.tap(find.byIcon(CupertinoIcons.arrow_up));
    await tester.pump();
    await pumpUntilIdle(tester);

    expect(find.byKey(const ValueKey('answer-usage')), findsOneWidget);
    final usage = tester
        .widget<Text>(find.byKey(const ValueKey('answer-usage')))
        .data!;
    expect(usage, contains('本轮 150 tokens'));
    expect(usage, contains('≈¥0.0002'));
  });

  testWidgets('未知价格模型只显示 token，不编造金额（US-25）', (tester) async {
    final (state, service) = await buildState(
      gateway: ReportingFakeGateway(usageModelId: 'mystery-model'),
    );
    state.settings.cloudModel = 'mystery-model';
    await ingestDoc(service);
    await tester.pumpWidget(wrap(state));

    await tester.enterText(find.byType(CupertinoTextField), '长城有多长？');
    await tester.tap(find.byIcon(CupertinoIcons.arrow_up));
    await tester.pump();
    await pumpUntilIdle(tester);

    final usage = tester
        .widget<Text>(find.byKey(const ValueKey('answer-usage')))
        .data!;
    expect(usage, contains('本轮 150 tokens'));
    expect(usage, isNot(contains('¥')));
  });

  testWidgets('新对话确认后清空问答记录（ADR-0006）', (tester) async {
    final (state, service) = await buildState();
    await ingestDoc(service);
    await tester.pumpWidget(wrap(state));

    await tester.enterText(find.byType(CupertinoTextField), '长城有多长？');
    await tester.tap(find.byIcon(CupertinoIcons.arrow_up));
    await tester.pump();
    await pumpUntilIdle(tester);
    expect(find.text('长城有多长？'), findsOneWidget);

    await tester.tap(find.byIcon(CupertinoIcons.add_circled));
    await tester.pumpAndSettle();
    await tester.tap(find.text('新对话'));
    await tester.pumpAndSettle();

    expect(find.text('长城有多长？'), findsNothing);
    expect(find.textContaining('导入文档后输入问题'), findsOneWidget,
        reason: '清空后回到空态提示');
  });

  testWidgets('无关问题显示拒答卡片，输入框同样清空（US-7 + US-11）',
      (tester) async {
    final (state, service) = await buildState();
    await ingestDoc(service);
    await tester.pumpWidget(wrap(state));

    await tester.enterText(find.byType(CupertinoTextField), '量子计算机的纠错原理是什么？');
    await tester.tap(find.byIcon(CupertinoIcons.arrow_up));
    await tester.pump();
    await pumpUntilIdle(tester);

    expect(find.textContaining('不编造答案'), findsOneWidget);
    final field = tester.widget<CupertinoTextField>(find.byType(CupertinoTextField));
    expect(field.controller!.text, isEmpty);
  });

  testWidgets('答案完成后显示耗时与复制按钮，复制提示已复制（v2 批改）',
      (tester) async {
    final (state, service) = await buildState();
    await ingestDoc(service);
    await tester.pumpWidget(wrap(state));

    await tester.enterText(find.byType(CupertinoTextField), '长城有多长？');
    await tester.tap(find.byIcon(CupertinoIcons.arrow_up));
    await tester.pump();
    await pumpUntilIdle(tester);

    expect(find.textContaining('耗时'), findsOneWidget, reason: '答案脚注显示耗时');
    expect(find.text('复制'), findsOneWidget, reason: '答案脚注带复制按钮');

    await tester.tap(find.text('复制'));
    await tester.pump();
    expect(find.text('已复制答案'), findsOneWidget, reason: '复制后 snackbar 提示');
  });

  testWidgets('答案按 Markdown 渲染：** 转为字重、列表去标记、[n] 仍可点', (tester) async {
    final (state, service) = await buildState(gateway: _MarkdownGateway());
    await ingestDoc(service);
    await tester.pumpWidget(wrap(state));

    await tester.enterText(find.byType(CupertinoTextField), '长城有多长？');
    await tester.tap(find.byIcon(CupertinoIcons.arrow_up));
    await tester.pump();
    await pumpUntilIdle(tester);

    final all = tester
        .widgetList<RichText>(find.byType(RichText))
        .map((r) => r.text.toPlainText())
        .join('\n');
    expect(all.contains('**'), isFalse, reason: '原始 ** 标记不得出现在气泡里');
    expect(all, contains('要点[1]'));
    expect(all, contains('第一点'));
    expect(all, contains('第二点'));
    expect(find.text('•'), findsNWidgets(2));
  });
}

/// 返回 Markdown 答案的假网关：加粗 + 引用 + 无序列表，逐字流式。
class _MarkdownGateway extends FakeGateway {
  static const _answer = '**要点[1]**：长城总长度超过两万公里。\n\n- 第一点\n- 第二点';

  @override
  Stream<String> generate(List<ChatMessage> messages) async* {
    for (final ch in _answer.split('')) {
      yield ch;
    }
  }
}

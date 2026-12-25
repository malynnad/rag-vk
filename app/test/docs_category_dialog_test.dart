import 'dart:convert';
import 'dart:typed_data';

// ignore: deprecated_member_use
import 'package:flutter/cupertino.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rag_kb/app/app_state.dart';
import 'package:rag_kb/app/home_page.dart';
import 'package:rag_kb/app/ios_dialogs.dart';
import 'package:rag_kb/app/settings.dart';
import 'package:rag_kb/app/theme.dart';
import 'package:rag_kb/rag/rag_service.dart';

import 'fakes/fake_gateway.dart';
import 'helpers.dart';

/// 真机红屏回归（iOS 化）：会话气泡存在时，管理分类弹层的 CupertinoTextField
/// 聚焦状态下 pop 不应抛异常。面板自持控制器（State.dispose 释放）。
/// 覆盖按钮关闭 / 屏障关闭 / 重命名三条路径。
void main() {
  Future<(AppState, RagService)> buildState() async {
    final store = await openTestStore(inIsolate: false);
    final service = RagService(
      gateway: FakeGateway(),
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
    state.debugStore = store;
    state.modelsDirPath = '/tmp/models';
    await state.refreshCategories();
    return (state, service);
  }

  Widget wrap(AppState state) => MaterialApp(
    theme: buildLightTheme(),
    localizationsDelegates: const [DefaultCupertinoLocalizations.delegate],
    builder: (c, child) =>
        iosAppBuilder(c, child, theme: buildCupertinoLightTheme()),
    home: AppStateScope(state: state, child: const HomePage()),
  );

  Future<void> seedSession(WidgetTester tester, RagService service) async {
    await service.ingest(
      fileName: '故宫.md',
      bytes: Uint8List.fromList(utf8.encode('故宫是明清两代的皇家宫殿。故宫占地七十二万平方米。')),
    );
    await tester.pump(); // postFrame warmUp
    await tester.enterText(find.byType(CupertinoTextField), '故宫');
    await tester.tap(find.byIcon(CupertinoIcons.arrow_up));
    await tester.pump();
    for (var i = 0; i < 200; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      if (find.byType(CupertinoActivityIndicator).evaluate().isEmpty) break;
    }
    // iOS 外壳：底部标签栏点「文档」切页。
    await tester.tap(find.text('文档'));
    await tester.pumpAndSettle();
  }

  // 管理弹层的新增输入框（弹层打开时仅此一个 onstage CupertinoTextField）。
  Finder sheetField() => find.byType(CupertinoTextField);
  // 重命名对话框叠在弹层之上，取电子纸对话框（kEinkDialogKey）内的输入框。
  Finder promptField() => find.descendant(
    of: find.byKey(kEinkDialogKey),
    matching: find.byType(CupertinoTextField),
  );

  testWidgets('添加分类后按钮关闭：聚焦 TextField pop 不红屏', (tester) async {
    final (state, service) = await buildState();
    await tester.pumpWidget(wrap(state));
    await seedSession(tester, service);

    await tester.tap(find.byTooltip('管理分类'));
    await tester.pumpAndSettle();
    await tester.enterText(sheetField(), '历史');
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();
    expect(state.categories, contains('历史'));
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull, reason: '控制器持有权应规避红屏');
    expect(find.text('历史'), findsOneWidget, reason: '胶囊标签应含新分类');
  });

  testWidgets('屏障点按关闭：聚焦 TextField pop 不红屏', (tester) async {
    final (state, service) = await buildState();
    await tester.pumpWidget(wrap(state));
    await seedSession(tester, service);

    await tester.tap(find.byTooltip('管理分类'));
    await tester.pumpAndSettle();
    await tester.enterText(sheetField(), '历史');
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(20, 20)); // 屏障
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });

  testWidgets('重命名对话框（autofocus）保存不红屏', (tester) async {
    final (state, service) = await buildState();
    await tester.pumpWidget(wrap(state));
    await seedSession(tester, service);

    await tester.tap(find.byTooltip('管理分类'));
    await tester.pumpAndSettle();
    await tester.enterText(sheetField(), '历史');
    await tester.tap(find.text('添加'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('重命名'));
    await tester.pumpAndSettle();
    await tester.enterText(promptField(), '历史类');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(state.categories, contains('历史类'));
  });
}

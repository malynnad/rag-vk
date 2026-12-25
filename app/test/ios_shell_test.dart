// ignore: deprecated_member_use
import 'package:flutter/cupertino.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rag_kb/app/app_state.dart';
import 'package:rag_kb/app/home_page.dart';
import 'package:rag_kb/app/ios_dialogs.dart';
import 'package:rag_kb/app/ios_widgets.dart';
import 'package:rag_kb/app/settings.dart';
import 'package:rag_kb/app/theme.dart';
import 'package:rag_kb/rag/rag_service.dart';

import 'fakes/fake_gateway.dart';
import 'helpers.dart';

/// iOS 外壳主机验证：底部常驻标签栏渲染、点按即切页（根治「无法切换标签页」）、
/// IndexedStack 保留各页状态（切走再切回输入不丢）。
void main() {
  Future<AppState> buildState() async {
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
    return state;
  }

  Widget wrap(AppState state) => MaterialApp(
    theme: buildLightTheme(),
    localizationsDelegates: const [DefaultCupertinoLocalizations.delegate],
    builder: (c, child) =>
        iosAppBuilder(c, child, theme: buildCupertinoLightTheme()),
    home: AppStateScope(state: state, child: const HomePage()),
  );

  testWidgets('底部标签栏渲染三个标签，默认问答页', (tester) async {
    final state = await buildState();
    await tester.pumpWidget(wrap(state));
    await tester.pumpAndSettle();
    expect(find.byType(EinkDock), findsOneWidget);
    expect(find.text('问答'), findsOneWidget);
    expect(find.text('文档'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);
    expect(find.text('知识库问答'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('缺模型时顶栏提示缺配置但不阻塞主页', (tester) async {
    final state = await buildState();
    expect(state.modelsReady, isFalse);
    await tester.pumpWidget(wrap(state));
    await tester.pumpAndSettle();
    expect(find.text('去配置'), findsOneWidget);
    expect(find.byKey(const ValueKey('open-model-setup')), findsOneWidget);
    expect(find.text('知识库问答'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点「文档」标签切到文档管理页', (tester) async {
    final state = await buildState();
    await tester.pumpWidget(wrap(state));
    await tester.pumpAndSettle();
    await tester.tap(find.text('文档'));
    await tester.pumpAndSettle();
    expect(find.text('文档管理'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点「设置」标签切到设置页', (tester) async {
    final state = await buildState();
    await tester.pumpWidget(wrap(state));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    // 设置页是懒加载 ListView：断言首屏可见的「01 / MODEL」分区头（设置页独有），
    // 深层分区（回答风格等）在视口外尚未构建，不能直接 find。
    expect(find.text('01 / MODEL'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('切页保留状态：问答输入切走再切回不丢', (tester) async {
    final state = await buildState();
    await tester.pumpWidget(wrap(state));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(CupertinoTextField), '保留测试');
    await tester.tap(find.text('文档'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('问答'));
    await tester.pumpAndSettle();
    final field = tester.widget<CupertinoTextField>(
      find.byType(CupertinoTextField),
    );
    expect(field.controller!.text, '保留测试');
    expect(tester.takeException(), isNull);
  });
}

import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/cupertino.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rag_kb/app/app_state.dart';
import 'package:rag_kb/app/ios_dialogs.dart';
import 'package:rag_kb/app/settings.dart';
import 'package:rag_kb/app/settings_page.dart';
import 'package:rag_kb/app/theme.dart';
import 'package:rag_kb/rag/rag_service.dart';

import 'fakes/fake_gateway.dart';
import 'helpers.dart';

/// v2 六项 UI 批改的主机验证：滑条满宽 / 弹层键盘上移 / 到顶下滑关闭。
void main() {
  Future<AppState> buildState(Directory dir) async {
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
    state.debugSupportDir = dir.path;
    state.modelsDirPath = '/tmp/models';
    await state.refreshCategories();
    return state;
  }

  Widget wrapSettings(AppState state) => AppStateScope(
    state: state,
    child: AnimatedBuilder(
      animation: state,
      builder: (_, _) => MaterialApp(
        theme: buildLightTheme(),
        localizationsDelegates: const [DefaultCupertinoLocalizations.delegate],
        builder: (c, child) =>
            iosAppBuilder(c, child, theme: buildCupertinoLightTheme()),
        home: const SettingsPage(),
      ),
    ),
  );

  testWidgets('检索滑条撑满整行（不再只有一半宽）', (tester) async {
    final dir = Directory.systemTemp.createTempSync('ui_slider');
    addTearDown(() => dir.deleteSync(recursive: true));
    final state = await buildState(dir);
    await tester.pumpWidget(wrapSettings(state));
    await tester.pumpAndSettle();

    final sliders = find.byType(CupertinoSlider);
    expect(sliders, findsNWidgets(2));
    final screenW =
        tester.view.physicalSize.width / tester.view.devicePixelRatio;
    for (var i = 0; i < 2; i++) {
      final w = tester.getSize(sliders.at(i)).width;
      // 分组卡片左右各 24 页边距 + 1px 细线边框×2 + 16 内边距
      // → 内容宽 = screenW-82（对齐 RAGchat 24 页边距，电子纸卡片 1px 描边）。
      expect(w, greaterThan(screenW - 82 - 1), reason: '滑条应撑满内容宽');
    }
  });

  testWidgets('键盘弹出时底部弹层上移到键盘之上（输入框不被挡）', (tester) async {
    const keyboard = 300.0;
    // viewInsets 以物理像素计，测试 view dpr=3 → 乘 dpr 换逻辑 300。
    tester.view.viewInsets = FakeViewPadding(
      bottom: keyboard * tester.view.devicePixelRatio,
    );
    addTearDown(() => tester.view.resetViewInsets());

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [DefaultCupertinoLocalizations.delegate],
        builder: (c, child) =>
            iosAppBuilder(c, child, theme: buildCupertinoLightTheme()),
        home: Builder(
          builder: (context) => CupertinoButton(
            onPressed: () => showIosSheet<void>(
              context: context,
              builder: (_) => const Padding(
                padding: EdgeInsets.all(16),
                child: CupertinoTextField(autofocus: true, placeholder: '名称'),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    final screenH =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    final fieldBottom = tester
        .getBottomRight(find.byType(CupertinoTextField))
        .dy;
    expect(
      fieldBottom,
      lessThanOrEqualTo(screenH - keyboard + 1),
      reason: '弹层内容应整体位于键盘之上',
    );
  });
}

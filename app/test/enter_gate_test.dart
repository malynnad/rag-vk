import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/cupertino.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rag_kb/app/app_state.dart';
import 'package:rag_kb/app/ios_dialogs.dart';
import 'package:rag_kb/app/model_prep_page.dart';
import 'package:rag_kb/app/settings.dart';
import 'package:rag_kb/app/theme.dart';

/// 进入门控（同 RAGchat）：没有本地模型时可用「稍后配置，先进入」，
/// 不卡在模型准备页；entered 由 confirmed && (modelsReady || skipModelSetup) 决定。
void main() {
  test('skipModelSetup 默认 false，JSON 往返保真', () async {
    final dir = await Directory.systemTemp.createTemp('rag_skip_settings');
    addTearDown(() => dir.deleteSync(recursive: true));
    final s = AppSettings(confirmed: true, skipModelSetup: true);
    await s.save(dir.path);
    final loaded = await AppSettings.load(dir.path);
    expect(loaded.confirmed, isTrue);
    expect(loaded.skipModelSetup, isTrue);
  });

  test('无模型 + 未确认 → 不进主页；稍后配置后 entered 为真', () async {
    final dir = await Directory.systemTemp.createTemp('rag_skip_state');
    addTearDown(() => dir.deleteSync(recursive: true));
    final state = AppState();
    state.debugSupportDir = dir.path;
    state.settings = AppSettings();
    expect(state.modelsReady, isFalse);
    expect(state.entered, isFalse);
    expect(state.hasService, isFalse);

    await state.skipModelSetup();
    expect(state.settings.confirmed, isTrue);
    expect(state.settings.skipModelSetup, isTrue);
    expect(state.entered, isTrue);

    final loaded = await AppSettings.load(dir.path);
    expect(loaded.confirmed, isTrue);
    expect(loaded.skipModelSetup, isTrue);
  });

  test('confirmModels 清掉 skipModelSetup 并保持无模型时进入为假', () async {
    final dir = await Directory.systemTemp.createTemp('rag_confirm_models');
    addTearDown(() => dir.deleteSync(recursive: true));
    final state = AppState();
    state.debugSupportDir = dir.path;
    state.settings = AppSettings(confirmed: true, skipModelSetup: true);
    expect(state.entered, isTrue);

    await state.confirmModels();
    expect(state.settings.skipModelSetup, isFalse);
    expect(state.modelsReady, isFalse);
    expect(state.entered, isFalse);
  });

  testWidgets('模型准备页：无模型可点「稍后配置，先进入」，不再卡住', (tester) async {
    // testWidgets 跑在 FakeAsync 里，真实异步 IO（await createTemp）会永不完成
    // 导致用例静默卡满 10 分钟；这里用同步创建临时目录，只验证内存态切换，
    // 落盘往返由上面的纯 test 用例覆盖。
    final dir = Directory.systemTemp.createTempSync('rag_skip_widget');
    addTearDown(() => dir.deleteSync(recursive: true));
    final state = AppState();
    state.debugSupportDir = dir.path;
    state.settings = AppSettings();
    state.modelsDirPath = dir.path;

    await tester.pumpWidget(
      MaterialApp(
        theme: buildLightTheme(),
        localizationsDelegates: const [DefaultCupertinoLocalizations.delegate],
        builder: (c, child) =>
            iosAppBuilder(c, child, theme: buildCupertinoLightTheme()),
        home: AppStateScope(
          state: state,
          child: AnimatedBuilder(
            animation: state,
            builder: (_, _) =>
                state.entered ? const Text('主页假入口') : const ModelPrepPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('主页假入口'), findsNothing);
    expect(find.text('稍后配置，先进入'), findsOneWidget);
    expect(find.byKey(const ValueKey('skip-model-setup')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('skip-model-setup')));
    await tester.pumpAndSettle();

    expect(state.entered, isTrue);
    expect(state.settings.skipModelSetup, isTrue);
    expect(find.text('主页假入口'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

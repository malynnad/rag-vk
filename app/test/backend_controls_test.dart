import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/cupertino.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rag_kb/app/app_state.dart';
import 'package:rag_kb/app/ios_dialogs.dart';
import 'package:rag_kb/app/model_prep_page.dart';
import 'package:rag_kb/app/settings.dart';
import 'package:rag_kb/app/settings_page.dart';
import 'package:rag_kb/app/theme.dart';
import 'package:rag_kb/rag/secret_store.dart';

import 'helpers.dart';

/// ADR-0009 后端控件主机验证：切换 / 无 key 提示 / 隐私文案 / 测试连接 /
/// 保存进安全存储 / 云端就绪禁用项 / 准备页云端进入。
void main() {
  AppState buildState() {
    final state = AppState();
    state.settings = AppSettings(confirmed: true);
    state.debugSecretStore = MemorySecretStore();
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

  testWidgets('设置页默认本地；切云端未填 key 显示提示与隐私文案', (tester) async {
    final state = buildState();
    await tester.pumpWidget(wrapSettings(state));
    await tester.pumpAndSettle();

    expect(find.text('生成后端'), findsOneWidget);
    expect(find.byKey(const ValueKey('backend-local')), findsOneWidget);
    expect(find.byKey(const ValueKey('backend-cloud')), findsOneWidget);
    expect(find.byKey(const ValueKey('cloud-no-key-hint')), findsNothing);
    expect(find.byKey(const ValueKey('cloud-privacy-note')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('backend-cloud')));
    await tester.pumpAndSettle();

    expect(state.settings.backend, 'cloud');
    expect(state.cloudActive, isFalse, reason: 'key 为空时运行时仍走本地');
    expect(find.byKey(const ValueKey('cloud-no-key-hint')), findsOneWidget);
    expect(find.text('未填写 API Key，当前仍用本地模型。'), findsOneWidget);
    expect(find.byKey(const ValueKey('cloud-privacy-note')), findsOneWidget);
    expect(find.textContaining('发送给服务商'), findsOneWidget);
    expect(find.byKey(const ValueKey('cloud-base-url-field')), findsOneWidget);
    expect(find.byKey(const ValueKey('cloud-model-field')), findsOneWidget);
    expect(find.byKey(const ValueKey('cloud-api-key-field')), findsOneWidget);
  });

  testWidgets('测试连接调用假实现并显示结果；保存把 key 写入安全存储', (tester) async {
    final state = buildState();
    final secrets = MemorySecretStore();
    state.debugSecretStore = secrets;
    String? pingBase;
    String? pingKey;
    state.debugCloudPing = ({
      String? baseUrl,
      String? apiKey,
      String? model,
    }) async {
      pingBase = baseUrl;
      pingKey = apiKey;
      return ['deepseek-flash', 'deepseek-v4-pro'];
    };

    await tester.pumpWidget(wrapSettings(state));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('backend-cloud')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('cloud-base-url-field')),
      'https://relay.example.com/',
    );
    await tester.enterText(
      find.byKey(const ValueKey('cloud-model-field')),
      'deepseek-v4-pro',
    );
    await tester.enterText(
      find.byKey(const ValueKey('cloud-api-key-field')),
      'sk-test',
    );

    await tester.ensureVisible(find.byKey(const ValueKey('cloud-test')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cloud-test')));
    await tester.pump();
    await tester.pump();

    expect(pingBase, 'https://relay.example.com/');
    expect(pingKey, 'sk-test');
    expect(find.textContaining('连接成功：共 2 个模型'), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('cloud-test-result'))).data,
      contains('deepseek-flash'),
    );

    await tester.ensureVisible(find.byKey(const ValueKey('cloud-save')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cloud-save')));
    await tester.pump();
    await tester.pump();

    expect(state.settings.cloudBaseUrl, 'https://relay.example.com/');
    expect(state.settings.cloudModel, 'deepseek-v4-pro');
    expect(state.cloudApiKey, 'sk-test');
    expect(secrets.snapshot[AppState.cloudApiKeyStorageKey], 'sk-test');
    expect(state.cloudActive, isTrue);
    expect(find.text('已保存'), findsOneWidget);
    expect(find.byKey(const ValueKey('cloud-no-key-hint')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('云端激活：GPU 开关禁用、生成模型区注明由 API 模型名决定，显示今日/累计费用',
      (tester) async {
    final dir = Directory.systemTemp.createTempSync('rag_cloud_settings');
    addTearDown(() => dir.deleteSync(recursive: true));
    final embed = File('${dir.path}/embed.gguf')..writeAsStringSync('x');
    final state = AppState();
    state.settings = AppSettings(
      confirmed: true,
      backend: 'cloud',
      embedModelPath: embed.path,
      cloudModel: 'deepseek-flash',
    );
    state.cloudApiKey = 'sk-test';
    state.debugSecretStore = MemorySecretStore();
    state.debugSupportDir = dir.path;
    final store = await openTestStore(inIsolate: false);
    addTearDown(store.close);
    state.debugStore = store;
    await store.addUsage(
      model: 'deepseek-flash',
      promptTokens: 120,
      completionTokens: 30,
      cost: 0.00024,
    );

    await tester.pumpWidget(wrapSettings(state));
    await tester.pumpAndSettle();

    expect(state.cloudActive, isTrue);
    expect(find.text('云端模式由 API 模型名决定，不加载本地生成模型。'), findsOneWidget);
    final gpuSwitch = tester.widget<CupertinoSwitch>(
      find.byType(CupertinoSwitch),
    );
    expect(gpuSwitch.onChanged, isNull, reason: '云端模式不加载本地生成模型，GPU 开关禁用');
    expect(find.byKey(const ValueKey('usage-today')), findsOneWidget);
    expect(find.byKey(const ValueKey('usage-total')), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('usage-today'))).data,
      contains('1 次'),
    );
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('usage-today'))).data,
      contains('≈¥0.0002'),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('准备页云端模式：无本地生成模型也可点「保存并进入知识库」',
      (tester) async {
    final dir = Directory.systemTemp.createTempSync('rag_prep_cloud');
    addTearDown(() => dir.deleteSync(recursive: true));
    final embed = File('${dir.path}/embed.gguf')..writeAsStringSync('x');
    final state = AppState()
      ..debugSupportDir = dir.path
      ..debugSecretStore = MemorySecretStore();
    state.settings = AppSettings(
      embedModelPath: embed.path,
      backend: 'cloud',
    );
    state.cloudApiKey = 'sk-test';
    state.modelsDirPath = dir.path;
    expect(state.ready, isTrue);
    expect(state.modelsReady, isFalse);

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
    await tester.dragUntilVisible(
      find.textContaining('云端模式无需生成模型'),
      find.byType(ListView),
      const Offset(0, -200),
    );
    expect(find.textContaining('云端模式无需生成模型'), findsOneWidget);
    final saveBtn = tester.widget<CupertinoButton>(
      find.widgetWithText(CupertinoButton, '保存并进入知识库'),
    );
    expect(saveBtn.onPressed, isNotNull, reason: '云端就绪不要求本地生成模型');

    await tester.tap(find.text('保存并进入知识库'));
    await tester.pump();
    expect(state.entered, isTrue);
    expect(find.text('主页假入口'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

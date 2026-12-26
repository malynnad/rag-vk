import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/cupertino.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:rag_kb/app/app_state.dart';
import 'package:rag_kb/app/ios_dialogs.dart';
import 'package:rag_kb/app/settings.dart';
import 'package:rag_kb/app/settings_page.dart';
import 'package:rag_kb/app/theme.dart';
import 'package:rag_kb/rag/model_catalog.dart';
import 'package:rag_kb/rag/rag_service.dart';

import 'fakes/fake_gateway.dart';
import 'helpers.dart';

/// v2 下载圆环进度 + 删除已下载模型：安全闸 / 成功删文件 / 行内圆环 / 垃圾桶。
void main() {
  group('deleteModel 安全闸与成功路径', () {
    test('活跃生成模型拒删', () async {
      final dir = Directory.systemTemp.createTempSync('del_chat');
      addTearDown(() => dir.deleteSync(recursive: true));
      final f = File(p.join(dir.path, 'a.gguf'))..writeAsStringSync('x');
      final state = AppState();
      state.settings = AppSettings(chatModelPath: f.path);
      final err = await state.deleteModel(f.path);
      expect(err, contains('正在使用'));
      expect(f.existsSync(), true);
    });

    test('活跃嵌入模型拒删', () async {
      final dir = Directory.systemTemp.createTempSync('del_embed');
      addTearDown(() => dir.deleteSync(recursive: true));
      final f = File(p.join(dir.path, 'b.gguf'))..writeAsStringSync('x');
      final state = AppState();
      state.settings = AppSettings(embedModelPath: f.path);
      final err = await state.deleteModel(f.path);
      expect(err, contains('正在使用'));
      expect(f.existsSync(), true);
    });

    test('下载进行中拒删', () async {
      final dir = Directory.systemTemp.createTempSync('del_busy');
      addTearDown(() => dir.deleteSync(recursive: true));
      final f = File(p.join(dir.path, 'c.gguf'))..writeAsStringSync('x');
      final state = AppState();
      state.downloadingUrl = 'https://example/x.gguf';
      final err = await state.deleteModel(f.path);
      expect(err, contains('下载进行中'));
      expect(f.existsSync(), true);
    });

    test('文件不存在返回原因', () async {
      final state = AppState();
      final err = await state.deleteModel('/nonexistent/zz.gguf');
      expect(err, contains('文件不存在'));
    });

    test('非活跃模型删除成功：文件移除+modelFiles 移除', () async {
      final dir = Directory.systemTemp.createTempSync('del_ok');
      addTearDown(() => dir.deleteSync(recursive: true));
      final f = File(p.join(dir.path, 'd.gguf'))..writeAsStringSync('x');
      final state = AppState();
      state.modelFiles.add(ModelFile(f.path, 1));
      final err = await state.deleteModel(f.path);
      expect(err, isNull);
      expect(f.existsSync(), false);
      expect(state.modelFiles, isEmpty);
    });
  });

  group('设置页目录圆环进度与垃圾桶', () {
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
      state.modelsDirPath = dir.path;
      await state.refreshCategories();
      return state;
    }

    Widget wrap(AppState state) => AppStateScope(
      state: state,
      child: AnimatedBuilder(
        animation: state,
        builder: (_, _) => MaterialApp(
          theme: buildLightTheme(),
          localizationsDelegates: const [
            DefaultCupertinoLocalizations.delegate,
          ],
          builder: (c, child) =>
              iosAppBuilder(c, child, theme: buildCupertinoLightTheme()),
          home: const SettingsPage(),
        ),
      ),
    );

    testWidgets('下载行显示圆环+百分比，已下载行显示垃圾桶', (tester) async {
      final dir = Directory.systemTemp.createTempSync('ring_ui');
      addTearDown(() => dir.deleteSync(recursive: true));
      final state = await buildState(dir);
      final chat9b = modelCatalog.firstWhere(
        (m) => m.isChat && m.label.contains('9B'),
      );
      final embed06 = modelCatalog.firstWhere(
        (m) => !m.isChat && m.label.contains('0.6B'),
      );
      // 已下载：嵌入 0.6B 文件名匹配 → ✓+垃圾桶。
      state.modelFiles.add(
        ModelFile(p.join(dir.path, p.basename(embed06.url)), 1),
      );
      // 正在下载：生成 9B → 圆环 40%。
      state.downloadingUrl = chat9b.url;
      state.downloadProgress = 0.4;

      await tester.pumpWidget(wrap(state));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('魔搭直链；下载即切换，支持断点续传 + SHA-256 校验'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('魔搭直链；下载即切换，支持断点续传 + SHA-256 校验'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byType(CircularProgressIndicator));
      await tester.pumpAndSettle();

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('40%'), findsOneWidget);
      expect(find.byIcon(CupertinoIcons.trash), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('中断保留 .part：目录行提示已下体积并可续传', (tester) async {
      final dir = Directory.systemTemp.createTempSync('partial_ui');
      addTearDown(() => dir.deleteSync(recursive: true));
      final state = await buildState(dir);
      final chat9b = modelCatalog.firstWhere(
        (m) => m.isChat && m.label.contains('9B'),
      );
      File(p.join(dir.path, '${p.basename(chat9b.url)}.part'))
          .writeAsBytesSync(List<int>.filled(2048, 0));

      await tester.pumpWidget(wrap(state));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.text('魔搭直链；下载即切换，支持断点续传 + SHA-256 校验'),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.text('魔搭直链；下载即切换，支持断点续传 + SHA-256 校验'),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('点云朵从断点续传'), findsOneWidget);
      expect(find.textContaining('已下 2 KB'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('目录外旧模型文件（如旧名 Qwen3-4B）显示可删行', (tester) async {
      final dir = Directory.systemTemp.createTempSync('orphan_ui');
      addTearDown(() => dir.deleteSync(recursive: true));
      final state = await buildState(dir);
      state.modelFiles.add(
        ModelFile(p.join(dir.path, 'Qwen3-4B-Q4_K_M.gguf'), 2684354560),
      );

      await tester.pumpWidget(wrap(state));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('魔搭直链；下载即切换，支持断点续传 + SHA-256 校验'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('魔搭直链；下载即切换，支持断点续传 + SHA-256 校验'));
      await tester.pumpAndSettle();

      expect(find.text('Qwen3-4B-Q4_K_M.gguf'), findsOneWidget);
      expect(find.textContaining('本地文件'), findsOneWidget);
      expect(find.byIcon(CupertinoIcons.trash), findsOneWidget);

      await tester.ensureVisible(find.byIcon(CupertinoIcons.trash));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(CupertinoIcons.trash));
      await tester.pumpAndSettle();
      expect(find.text('删除模型'), findsOneWidget);
      expect(find.textContaining('Qwen3-4B-Q4_K_M.gguf'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });
}

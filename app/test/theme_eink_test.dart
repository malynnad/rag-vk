import 'dart:convert';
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

/// 电子纸（E-Ink）皮肤：固定浅色、无强调色、无明暗切换。
/// 规范来自 StyleKit「电子纸 E-Ink」；此处锁定 tokens、主题构建与界面代码守卫。
void main() {
  group('电子纸 tokens', () {
    test('五档色值对齐 StyleKit 规范', () {
      expect(kPaper, const Color(0xFFF5F3EA));
      expect(kPanel, const Color(0xFFE6E4DA));
      expect(kRule, const Color(0xFFBAB9B0));
      expect(kPressed, const Color(0xFFBAB9B0));
      expect(kGraphite, const Color(0xFF555750));
      expect(kInk, const Color(0xFF20211E));
    });

    test('三档字号对齐 RAGchat：正文 13 / 说明 12 / 标题 18', () {
      expect(kFontBody, 13.0);
      expect(kFontCaption, 12.0);
      expect(kFontTitle, 18.0);
    });
  });

  group('固定浅色主题（无明暗、无强调色）', () {
    test('Cupertino 主题：primaryColor=墨色、纸底纸栏', () {
      final t = buildCupertinoLightTheme();
      expect(t.brightness, Brightness.light);
      expect(t.primaryColor, kInk);
      expect(t.scaffoldBackgroundColor, kPaper);
      expect(t.barBackgroundColor, kPaper);
    });

    test('Material 主题：纸底墨字 + 方角无阴影 SnackBar', () {
      final t = buildLightTheme();
      expect(t.brightness, Brightness.light);
      expect(t.scaffoldBackgroundColor, kPaper);
      expect(t.colorScheme.primary, kInk);
      expect(t.colorScheme.onPrimary, kPaper);
      expect(t.colorScheme.surface, kPaper);
      expect(t.colorScheme.onSurface, kInk);
      expect(t.colorScheme.error, kInk);
      expect(t.snackBarTheme.backgroundColor, kInk);
      expect(t.snackBarTheme.elevation, 0);
      expect(
        (t.snackBarTheme.shape as RoundedRectangleBorder).borderRadius,
        BorderRadius.zero,
      );
    });

    test('不存在暗色主题入口（只导出固定浅色）', () {
      // 编译期即保证：theme.dart 不再有 buildDarkTheme / buildCupertinoDarkTheme。
      final src = File('lib/app/theme.dart').readAsStringSync();
      expect(src.contains('buildDarkTheme'), isFalse);
      expect(src.contains('buildCupertinoDarkTheme'), isFalse);
      expect(src.contains('Brightness.dark'), isFalse);
    });
  });

  group('设置不再含 accentId（旧配置向后兼容）', () {
    test('默认无 accentId；save 不写该字段', () async {
      final dir = Directory.systemTemp.createTempSync('eink_cfg');
      addTearDown(() => dir.deleteSync(recursive: true));
      final s = AppSettings(lastCategory: '历史');
      await s.save(dir.path);
      final j = jsonDecode(
        File('${dir.path}/settings.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      expect(j.containsKey('accentId'), isFalse);
      expect(j['lastCategory'], '历史');
    });

    test('旧 json 含 accentId 不报错，其余字段照常读取', () async {
      final dir = Directory.systemTemp.createTempSync('eink_old');
      addTearDown(() => dir.deleteSync(recursive: true));
      await File('${dir.path}/settings.json').writeAsString(
        jsonEncode({'topK': 7, 'accentId': 'purple', 'lastCategory': '法律'}),
      );
      final loaded = await AppSettings.load(dir.path);
      expect(loaded.topK, 7);
      expect(loaded.lastCategory, '法律');
    });
  });

  group('风格守卫：界面代码不残留旧主题痕迹', () {
    test('lib 下无系统动态色 / 圆角 / 阴影 / 渐变 / 模糊 / 强调色', () {
      final files = <File>[
        File('lib/main.dart'),
        ...Directory('lib/app')
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.dart')),
      ];
      const forbidden = <String, String>{
        'CupertinoColors': 'iOS 系统动态色（不吃主题 token）',
        'Radius.circular': '圆角（电子纸零圆角）',
        'BoxShadow': '阴影（电子纸无阴影）',
        'LinearGradient': '渐变（电子纸无渐变）',
        'BackdropFilter': '模糊（电子纸无模糊）',
        'onAccent': '旧强调色文字色',
        'kAccents': '旧六色主题色板',
        'ThemeMode': '明暗切换',
        'Colors.': 'Material 默认调色板',
        '主题颜色': '旧主题色设置分组',
      };
      for (final f in files) {
        final src = f.readAsStringSync();
        for (final e in forbidden.entries) {
          expect(
            src.contains(e.key),
            isFalse,
            reason: '${f.path} 残留「${e.key}」（${e.value}）',
          );
        }
      }
    });
  });

  group('界面（电子纸）', () {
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

    Widget wrap(AppState state, Widget home) => AppStateScope(
      state: state,
      child: MaterialApp(
        theme: buildLightTheme(),
        localizationsDelegates: const [DefaultCupertinoLocalizations.delegate],
        builder: (c, child) =>
            iosAppBuilder(c, child, theme: buildCupertinoLightTheme()),
        home: home,
      ),
    );

    testWidgets('设置页渲染无异常，且没有「主题颜色」入口', (tester) async {
      final dir = Directory.systemTemp.createTempSync('eink_settings');
      addTearDown(() => dir.deleteSync(recursive: true));
      final state = await buildState(dir);
      await tester.pumpWidget(wrap(state, const SettingsPage()));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('设置'), findsOneWidget);
      expect(find.text('01 / MODEL'), findsOneWidget);
      expect(find.text('主题颜色'), findsNothing);
      expect(find.byKey(const ValueKey('accent-blue')), findsNothing);
    });

    testWidgets('确认框为电子纸方框：1px 墨色边框、零圆角、墨字按钮', (tester) async {
      final dir = Directory.systemTemp.createTempSync('eink_dialog');
      addTearDown(() => dir.deleteSync(recursive: true));
      final state = await buildState(dir);
      bool? result;
      await tester.pumpWidget(
        wrap(
          state,
          Builder(
            builder: (context) => Center(
              child: CupertinoButton(
                onPressed: () async {
                  result = await showIosConfirm(
                    context: context,
                    title: '删除文档',
                    message: '不可恢复',
                    confirmLabel: '删除',
                    destructive: true,
                  );
                },
                child: const Text('开弹窗'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('开弹窗'));
      await tester.pumpAndSettle();

      final box = tester.widget<Container>(find.byKey(kEinkDialogKey));
      final deco = box.decoration as BoxDecoration;
      expect(deco.color, kPaper);
      expect(deco.borderRadius, isNull);
      final border = deco.border as Border;
      expect(border.top.color, kInk);
      expect(border.top.width, 1);
      expect(find.text('删除文档'), findsOneWidget);

      await tester.tap(
        find.descendant(
          of: find.byType(CupertinoButton),
          matching: find.text('删除'),
        ),
      );
      await tester.pumpAndSettle();
      expect(result, true);
      expect(find.byKey(kEinkDialogKey), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}

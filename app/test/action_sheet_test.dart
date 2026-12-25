// ignore: deprecated_member_use
import 'package:flutter/cupertino.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rag_kb/app/ios_dialogs.dart';
import 'package:rag_kb/app/theme.dart';

/// 动作表回归（真机 bug）：选项列表必须真正渲染出文字并可点选。
/// 曾因在 Container 里嵌 Flexible（父级不是 Column）触发
/// Incorrect use of ParentDataWidget，整张动作表只剩标题、列表空白灰块。
void main() {
  testWidgets('动作表：选项文字可见且可点，返回选中值', (tester) async {
    String? picked;
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: const [DefaultCupertinoLocalizations.delegate],
      builder: (c, child) =>
          iosAppBuilder(c, child, theme: buildCupertinoLightTheme()),
      home: Builder(
        builder: (context) => CupertinoButton(
          onPressed: () async {
            picked = await showIosActionSheet<String>(
              context: context,
              title: '选择生成模型',
              actions: const [
                IosAction('Qwen3.5-9B-Q4_K_M.gguf', 'a'),
                IosAction('Qwen3.5-4B-Q4_K_M.gguf', 'b'),
              ],
            );
          },
          child: const Text('开表'),
        ),
      ),
    ));
    await tester.tap(find.text('开表'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Qwen3.5-9B-Q4_K_M.gguf'), findsOneWidget);
    expect(find.text('Qwen3.5-4B-Q4_K_M.gguf'), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);

    await tester.tap(find.text('Qwen3.5-4B-Q4_K_M.gguf'));
    await tester.pumpAndSettle();
    expect(picked, 'b');
    expect(find.text('Qwen3.5-9B-Q4_K_M.gguf'), findsNothing);
  });

  testWidgets('动作表：标题下内容不溢出且取消可关', (tester) async {
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: const [DefaultCupertinoLocalizations.delegate],
      builder: (c, child) =>
          iosAppBuilder(c, child, theme: buildCupertinoLightTheme()),
      home: Builder(
        builder: (context) => CupertinoButton(
          onPressed: () => showIosActionSheet<String>(
            context: context,
            title: '选择模型',
            actions: [for (var i = 0; i < 12; i++) IosAction('模型 $i', '$i')],
          ),
          child: const Text('开长表'),
        ),
      ),
    ));
    await tester.tap(find.text('开长表'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('模型 0'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('模型 0'), findsNothing);
  });
}

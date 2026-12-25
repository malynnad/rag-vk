// 电子纸（E-Ink）皮肤单点入口 —— 固定浅色，无强调色、无明暗切换。
//
// 规范来自 StyleKit「电子纸 E-Ink」：
// - 暖纸白 #F5F3EA 承载正文，墨色 #20211E 作最高层级；
// - Reading Surface #E6E4DA 承担分组/卡片，Pressed Area #BAB9B0 同细线；
// - Graphite #555750 承担次级文字与元信息；
// - 零圆角、无阴影、无渐变、无模糊，层次只靠 1px 细线与留白；
// - 数字/时间用等宽字，状态用文字与几何标记，不靠颜色。
// ignore: deprecated_member_use
import 'package:flutter/cupertino.dart';
import 'package:material_ui/material_ui.dart';

/// 页面画布（长文阅读面）：暖纸白。
const Color kPaper = Color(0xFFF5F3EA);

/// 分组 / 卡片 / 列表行：Reading Surface。
const Color kPanel = Color(0xFFE6E4DA);

/// 1px 细线、卡片边框、非关键分隔。
const Color kRule = Color(0xFFBAB9B0);

/// 按压态 / 选中态的灰底（Pressed Area，与细线同色）。
const Color kPressed = Color(0xFFBAB9B0);

/// 次级正文、元信息、短标签：Graphite。
const Color kGraphite = Color(0xFF555750);

/// 正文、标题、主要操作、焦点轮廓：墨色 Ink。
const Color kInk = Color(0xFF20211E);

/// 印刷排版三档字号：标题 / 正文 / 说明（标签）。
/// 对齐 RAGchat 纸页字阶（区块标题 18 / 正文 13 / 次要 12），不再放大。
const double kFontTitle = 18.0;
const double kFontBody = 13.0;
const double kFontCaption = 12.0;

/// 元信息字样式（Graphite + 说明字号）。
const TextStyle kMetaStyle = TextStyle(
  fontSize: kFontCaption,
  color: kGraphite,
  height: 1.45,
);

/// 等宽元信息（数字 / 时间 / 编号）：只用于纯数字或拉丁字符片段。
const TextStyle kMonoMetaStyle = TextStyle(
  fontSize: kFontCaption,
  color: kGraphite,
  height: 1.45,
  fontFamily: 'monospace',
);

/// 弹窗容器 key：测试用，避免依赖私有弹窗类型。
const Key kEinkDialogKey = ValueKey<String>('eink-dialog');

/// 固定浅色 Cupertino 主题（无暗色分支、无强调色，primaryColor = 墨色）。
CupertinoThemeData buildCupertinoLightTheme() => const CupertinoThemeData(
  brightness: Brightness.light,
  primaryColor: kInk,
  scaffoldBackgroundColor: kPaper,
  barBackgroundColor: kPaper,
  textTheme: CupertinoTextThemeData(
    textStyle: TextStyle(fontSize: kFontBody, color: kInk, height: 1.55),
  ),
);

/// 固定浅色 Material 主题（供残留 Material 组件：Scaffold/SnackBar/进度指示）。
ThemeData buildLightTheme() => ThemeData(
  useMaterial3: true,
  brightness: Brightness.light,
  scaffoldBackgroundColor: kPaper,
  colorScheme:
      const ColorScheme.light(
        primary: kInk,
        onPrimary: kPaper,
        secondary: kGraphite,
        onSecondary: kPaper,
        surface: kPaper,
        onSurface: kInk,
        error: kInk,
        onError: kPaper,
        outline: kRule,
      ).copyWith(
        outlineVariant: kRule,
        onSurfaceVariant: kGraphite,
        errorContainer: kInk,
        onErrorContainer: kPaper,
        inverseSurface: kInk,
        onInverseSurface: kPaper,
        surfaceContainerLowest: kPaper,
        surfaceContainerLow: kPaper,
        surfaceContainer: kPaper,
        surfaceContainerHigh: kPanel,
        surfaceContainerHighest: kPanel,
      ),
  appBarTheme: const AppBarTheme(
    backgroundColor: kPaper,
    foregroundColor: kInk,
    elevation: 0,
    scrolledUnderElevation: 0,
    centerTitle: true,
  ),
  cardTheme: const CardThemeData(
    elevation: 0,
    color: kPanel,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.zero,
      side: BorderSide(color: kRule, width: 1),
    ),
  ),
  dividerTheme: const DividerThemeData(thickness: 1, space: 1, color: kRule),
  snackBarTheme: const SnackBarThemeData(
    behavior: SnackBarBehavior.floating,
    backgroundColor: kInk,
    contentTextStyle: TextStyle(fontSize: kFontBody, color: kPaper),
    elevation: 0,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.zero),
  ),
  progressIndicatorTheme: const ProgressIndicatorThemeData(
    color: kInk,
    linearTrackColor: kPanel,
    circularTrackColor: kPanel,
  ),
  textTheme: const TextTheme(
    bodyMedium: TextStyle(fontSize: kFontBody, color: kInk, height: 1.55),
    bodySmall: TextStyle(
      fontSize: kFontCaption,
      color: kGraphite,
      height: 1.45,
    ),
  ),
);

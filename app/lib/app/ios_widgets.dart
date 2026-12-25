// 电子纸（E-Ink）共享组件：页头 / 页面骨架 / 分组卡片 / 分类标签 / 悬浮 dock。
// 布局结构参考 RAGchat（页头编号 + 发丝线 + 区块、24 页边距、悬浮底 dock），
// 视觉仍是电子纸：方角、1px 细线、零阴影、零模糊、无彩色。固定浅色。
// ignore: deprecated_member_use
import 'package:flutter/cupertino.dart';
import 'package:material_ui/material_ui.dart';

import 'motion.dart';
import 'theme.dart';

/// 版面常量（对齐 RAGchat 的纸页版面：24 页边距 / 56 工具栏 / 54 悬浮 dock）。
const double kPageMargin = 24;
const double kToolbarHeight = 56;
const double kDockHeight = 54;
const double kDockItemWidth = 61.33;

/// 悬空 dock 占掉的高度（胶囊 + 安全区留白），底部有输入条的页面自己让位。
const double kDockReserve = 96;

/// 滚动页底部留白：dock 高度 + 一段呼吸空间（对齐 RAGchat 的 120）。
const double kPageBottomReserve = 120;

/// 键盘开合状态往外传：页面底部留白要据此让位给 dock 或键盘。
/// 外层 Scaffold 会把 viewInsets 从子树里移掉，页面自己读不到，只能由 shell 传。
class KeyboardDockScope extends InheritedWidget {
  const KeyboardDockScope({
    super.key,
    required this.keyboardOpen,
    required super.child,
  });

  final bool keyboardOpen;

  static bool of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<KeyboardDockScope>()
          ?.keyboardOpen ??
      false;

  @override
  bool updateShouldNotify(KeyboardDockScope old) =>
      old.keyboardOpen != keyboardOpen;
}

/// 档案码：等宽 9 / 500 / 1.05 字距，属于印刷标记不参与字体缩放。
class EinkCode extends StatelessWidget {
  const EinkCode(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text.toUpperCase(),
      textScaler: TextScaler.noScaling,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(
        fontSize: 9,
        height: 1.35,
        letterSpacing: 1.05,
        fontWeight: FontWeight.w500,
        fontFamily: 'monospace',
        color: kGraphite,
      ),
    );
  }
}

/// 页头：居中标题 + 编号，左右动作；底部 1px 细线，避开状态栏。
class EinkHeaderBar extends StatelessWidget {
  const EinkHeaderBar({
    super.key,
    required this.title,
    this.code,
    this.leading,
    this.actions,
  });

  final String title;
  final String? code;
  final Widget? leading;
  final List<Widget>? actions;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: kPaper,
        border: Border(bottom: BorderSide(color: kRule, width: 1)),
      ),
      child: SafeArea(
        bottom: false,
        child: SizedBox(
          height: kToolbarHeight,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: kPageMargin),
            child: Stack(
              alignment: Alignment.center,
              children: [
                // 标题永远居中于整条工具栏，不受左右两侧宽度影响。
                Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: kInk,
                      ),
                    ),
                    if (code != null) ...[
                      const SizedBox(height: 2),
                      EinkCode(code!),
                    ],
                  ],
                ),
                if (leading != null)
                  Align(alignment: Alignment.centerLeft, child: leading!),
                if (actions != null && actions!.isNotEmpty)
                  Align(
                    alignment: Alignment.centerRight,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: actions!,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 页面骨架（对齐 RAGchat PaperScaffold）：页头 + 滚动体 + 可选底栏。
/// 内层不再因键盘二次缩高（由外层 shell 的 Scaffold 统一处理）。
class EinkPageScaffold extends StatelessWidget {
  const EinkPageScaffold({
    super.key,
    required this.title,
    this.code,
    this.leading,
    this.actions,
    required this.body,
    this.bottomBar,
    this.scrollable = true,
    this.padding,
  });

  final String title;
  final String? code;
  final Widget? leading;
  final List<Widget>? actions;
  final Widget body;
  final Widget? bottomBar;
  final bool scrollable;
  final EdgeInsets? padding;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: kPaper,
      resizeToAvoidBottomInset: false,
      body: Column(
        children: [
          EinkHeaderBar(
            title: title,
            code: code,
            leading: leading,
            actions: actions,
          ),
          Expanded(
            child: scrollable
                ? ListView(
                    padding:
                        padding ??
                        const EdgeInsets.fromLTRB(0, 20, 0, kPageBottomReserve),
                    children: [body],
                  )
                : body,
          ),
          ?bottomBar,
        ],
      ),
    );
  }
}

/// 分组列表的「一节」：`01 / MODEL` + 细线 + 方点 → 方角分组卡片 → 可选脚注。
/// 卡片用 Reading Surface（kPanel），层次靠 1px 细线，不用阴影与圆角。
class IosSection extends StatelessWidget {
  const IosSection({
    super.key,
    this.header,
    this.footer,
    required this.child,
    this.contentPadding = const EdgeInsets.all(16),
  });

  final String? header;
  final String? footer;
  final Widget child;
  final EdgeInsets contentPadding;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: kPageMargin),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (header != null) ...[
            Row(
              children: [
                Flexible(child: EinkCode(header!)),
                const SizedBox(width: 9),
                Expanded(child: Container(height: 1, color: kRule)),
                const SizedBox(width: 9),
                Container(width: 3, height: 3, color: kGraphite),
              ],
            ),
            const SizedBox(height: 8),
          ],
          Container(
            width: double.infinity,
            decoration: BoxDecoration(
              color: kPanel,
              borderRadius: BorderRadius.zero,
              border: Border.all(color: kRule, width: 1),
            ),
            padding: contentPadding,
            child: child,
          ),
          if (footer != null)
            Padding(
              padding: const EdgeInsets.only(left: 2, top: 8, right: 2),
              child: Text(
                footer!,
                style: const TextStyle(
                  fontSize: kFontCaption,
                  color: kGraphite,
                  height: 1.5,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 分类 / 检索范围标签：选中=墨色实心 + 纸色字，未选=纸底 + 1px 细线。
/// 零圆角，按下只切底色（150ms）。
class IosPill extends StatelessWidget {
  const IosPill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: () {
        macHaptic();
        onTap();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? kInk : kPaper,
          borderRadius: BorderRadius.zero,
          border: Border.all(color: selected ? kInk : kRule, width: 1),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: kFontBody,
            color: selected ? kPaper : kInk,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }
}

/// 导航栏图标动作（带 Tooltip，便于无障碍与测试定位）。
/// [onPressed] 为 null 时呈禁用态。
class IosNavBarAction extends StatelessWidget {
  const IosNavBarAction({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: CupertinoButton(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        minimumSize: Size.zero,
        borderRadius: BorderRadius.zero,
        onPressed: onPressed,
        child: Icon(icon, size: 22, color: kInk),
      ),
    );
  }
}

/// 水平可滚动的分类标签行（分类多时不溢出）。
class IosPillBar extends StatelessWidget {
  const IosPillBar({
    super.key,
    required this.labels,
    required this.selected,
    required this.onSelected,
    this.allLabel = '全部',
  });

  /// 不含「全部」的分类列表；null 选中态由 [selected]==null 表示。
  final List<String> labels;
  final String? selected;
  final ValueChanged<String?> onSelected;
  final String allLabel;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 46,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(
          horizontal: kPageMargin,
          vertical: 6,
        ),
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: IosPill(
              label: allLabel,
              selected: selected == null,
              onTap: () => onSelected(null),
            ),
          ),
          for (final c in labels)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: IosPill(
                label: c,
                selected: selected == c,
                onTap: () => onSelected(c),
              ),
            ),
        ],
      ),
    );
  }
}

/// 底部悬浮 dock：纸底 + 1px 细线 + 方角，无阴影、无模糊。
/// 结构对齐 RAGchat GlassDock：居中、按项数定宽、选中项图标实心 + 加粗 +
/// 下方 12×1.5 墨线；未选为 graphite。按下只切底色（120ms），不缩放不位移。
class EinkDock extends StatelessWidget {
  const EinkDock({
    super.key,
    required this.selectedIndex,
    required this.onSelected,
    required this.items,
  });

  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final List<GlassDockItem> items;

  @override
  Widget build(BuildContext context) {
    final width = kDockItemWidth * items.length + 12;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.only(top: 8, bottom: 12),
        child: Center(
          child: Container(
            width: width,
            height: kDockHeight,
            decoration: BoxDecoration(
              color: kPaper,
              borderRadius: BorderRadius.zero,
              border: Border.all(color: kRule, width: 1),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (var i = 0; i < items.length; i++)
                  _EinkDockItem(
                    item: items[i],
                    selected: i == selectedIndex,
                    onTap: () {
                      if (i == selectedIndex) return;
                      macHaptic();
                      onSelected(i);
                    },
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// dock 项描述（沿用 RAGchat 同名结构，便于对照）。
class GlassDockItem {
  const GlassDockItem(this.icon, this.label, {this.activeIcon});

  final IconData icon;
  final String label;
  final IconData? activeIcon;
}

class _EinkDockItem extends StatefulWidget {
  const _EinkDockItem({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final GlassDockItem item;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_EinkDockItem> createState() => _EinkDockItemState();
}

class _EinkDockItemState extends State<_EinkDockItem> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final color = widget.selected ? kInk : kGraphite;
    return Semantics(
      container: true,
      excludeSemantics: true,
      label: item.label,
      button: true,
      selected: widget.selected,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _down = true),
        onTapCancel: () => setState(() => _down = false),
        onTapUp: (_) => setState(() => _down = false),
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: kDockItemWidth,
          height: kDockHeight,
          color: _down ? kPanel : kPaper,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                widget.selected ? (item.activeIcon ?? item.icon) : item.icon,
                size: 20,
                color: color,
              ),
              const SizedBox(height: 2),
              Text(
                item.label,
                style: TextStyle(
                  fontSize: kFontCaption,
                  height: 1.1,
                  fontWeight: widget.selected
                      ? FontWeight.w700
                      : FontWeight.w500,
                  color: color,
                ),
              ),
              const SizedBox(height: 2),
              SizedBox(
                width: 12,
                height: 1.5,
                child: widget.selected ? Container(color: kInk) : null,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

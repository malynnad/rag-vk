// 电子纸外壳（结构对齐 RAGchat）：页头在各页内，三页 IndexedStack，
// 底部悬浮 dock 居中、键盘弹出时滑走让位；各页底部自行留出 dock 高度。
// 切换只换内容区，各页状态保留（会话不丢）；零阴影零模糊。
// ignore: deprecated_member_use
import 'package:flutter/cupertino.dart';
import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'docs_page.dart';
import 'ios_widgets.dart';
import 'model_prep_page.dart';
import 'motion.dart';
import 'qa_page.dart';
import 'settings_page.dart';
import 'theme.dart';

class IosShell extends StatefulWidget {
  const IosShell({super.key});

  @override
  State<IosShell> createState() => _IosShellState();
}

class _IosShellState extends State<IosShell> {
  int _index = 0;

  static const _items = [
    GlassDockItem(
      CupertinoIcons.chat_bubble,
      '问答',
      activeIcon: CupertinoIcons.chat_bubble_fill,
    ),
    GlassDockItem(
      CupertinoIcons.folder,
      '文档',
      activeIcon: CupertinoIcons.folder_fill,
    ),
    GlassDockItem(
      CupertinoIcons.slider_horizontal_3,
      '设置',
      activeIcon: CupertinoIcons.slider_horizontal_3,
    ),
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) AppStateScope.of(context).warmUp();
    });
  }

  void _select(int i) {
    if (i == _index) return;
    macHaptic();
    setState(() => _index = i);
  }

  @override
  Widget build(BuildContext context) {
    final state = AppStateScope.of(context);
    // 键盘弹出时把 dock 收起来：否则它被顶到输入框上方，可视区只剩一半。
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    return Scaffold(
      backgroundColor: kPaper,
      body: KeyboardDockScope(
        keyboardOpen: keyboardOpen,
        child: Stack(
          children: [
            SafeArea(
              bottom: false,
              child: Column(
                children: [
                  // 当前后端未就绪（如首启选了「稍后配置」、未填 cloud key 且缺本地模型）：
                  // 只提示，不挡路。
                  if (!state.ready)
                    _Banner(
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              state.settings.backend == 'cloud' &&
                                      state.cloudApiKey.trim().isEmpty
                                  ? '未填写 API Key，当前仍用本地模型；还缺本地模型文件'
                                  : '还没有可用模型，问答/导入前需先配置',
                              style: kMetaStyle,
                            ),
                          ),
                          CupertinoButton(
                            key: const ValueKey('open-model-setup'),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: Size.zero,
                            onPressed: () => Navigator.of(context).push(
                              CupertinoPageRoute(
                                builder: (_) => const ModelPrepPage(),
                              ),
                            ),
                            child: const Text(
                              '去配置',
                              style: TextStyle(
                                fontSize: kFontBody,
                                fontWeight: FontWeight.w600,
                                color: kInk,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (state.loadStage.isNotEmpty && !state.gatewayLoaded)
                    _Banner(
                      child: Row(
                        children: [
                          const SizedBox(
                            width: 14,
                            height: 14,
                            child: CupertinoActivityIndicator(
                              radius: 7,
                              color: kInk,
                            ),
                          ),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Text(state.loadStage, style: kMetaStyle),
                          ),
                        ],
                      ),
                    ),
                  if (state.loadError != null)
                    _Banner(
                      dark: true,
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '模型加载失败: ${state.loadError}',
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: kFontCaption,
                                color: kPaper,
                                height: 1.45,
                              ),
                            ),
                          ),
                          CupertinoButton(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: Size.zero,
                            borderRadius: BorderRadius.zero,
                            onPressed: state.warmUp,
                            child: const Text(
                              '重试',
                              style: TextStyle(
                                fontSize: kFontBody,
                                color: kPaper,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  Expanded(
                    child: IndexedStack(
                      index: _index,
                      children: const [QaPage(), DocsPage(), SettingsPage()],
                    ),
                  ),
                ],
              ),
            ),
            // 悬浮 dock：居中一条，无底衬；内容滚到它下面时被纸面挡住。
            // 键盘弹出时整条滑下去消失，把高度让给输入框。
            AnimatedPositioned(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              left: 0,
              right: 0,
              bottom: keyboardOpen ? -kDockHeight - 32 : 0,
              child: IgnorePointer(
                ignoring: keyboardOpen,
                child: EinkDock(
                  selectedIndex: _index,
                  onSelected: _select,
                  items: _items,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 顶部提示条：Reading Surface + 底部细线，不抢层级。
class _Banner extends StatelessWidget {
  const _Banner({required this.child, this.dark = false});

  final Widget child;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: kPageMargin, vertical: 8),
      decoration: BoxDecoration(
        color: dark ? kInk : kPanel,
        border: Border(
          bottom: BorderSide(color: dark ? kInk : kRule, width: 1),
        ),
      ),
      child: child,
    );
  }
}

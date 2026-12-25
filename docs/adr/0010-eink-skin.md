# 视觉皮肤改为电子纸（E-Ink），固定浅色、移除主题色与明暗切换

2026-12-25 用户重启项目后要求换掉「无特色」的 Notion/Linear 候选，选定 StyleKit 的 **电子纸（E-Ink）** 风格并确认「全量电子纸」（非轻量换色）。本次只做 Android 端界面（`lib/app` + `main.dart`），导航外壳沿用 ADR-0008 的底部标签栏，不改业务层。本 ADR 记录视觉决策，并标注已覆盖的 ADR 条款。

## 状态

accepted（2026-12-25，Android 端先行；真机观感待用户确认）

## 决策

1. **固定浅色单皮肤**：画布暖纸白 `#F5F3EA`、卡片/列表 Reading Surface `#E6E4DA`、细线/按压 `#BAB9B0`、次级文字 Graphite `#555750`、正文/主操作 Ink `#20211E`。不再提供暗色主题与 `ThemeMode` 切换（覆盖 ADR-0008 第 5 条「主题双轨」与 v2 的亮暗跟随）。
2. **零圆角、无阴影、无渐变、无模糊**：分组卡片、弹层、按钮、输入框、标签全部方角，层次只靠 1px 细线与留白；原有 `CupertinoAlertDialog` / `CupertinoActionSheet` 改为自绘电子纸方框弹窗与方角动作表；`ios_widgets` 与 `showIosSheet` 面板同步方角。系统滑杆/开关保留其机械形状（仅换色与方框描边）。
3. **全灰阶，状态不靠颜色**：移除 `kAccents` 六色主题色、「主题颜色」设置分组与 `settings.accentId` 持久化（旧 `settings.json` 含 `accentId` 时忽略、其余字段照常读取）；失败/拒答/容量将满/用量等状态改用文字 + 图标形状 + 墨色/石墨深浅 + 字重表达；引用 `[n]` 用墨色加粗下划线表达「可核查」。
4. **字号与排版**：标题 20 / 正文 16 / 说明 13（下限从 10.5 提到 13）；正文行高 1.55、答案行高 1.7；剩余时间、百分比、来源编号、存储数值用等宽字体。
5. **主题单点**：`theme.dart` 仅导出 `buildLightTheme()` 与 `buildCupertinoLightTheme()` 及 `kPaper/kPanel/kRule/kPressed/kGraphite/kInk`；`main.dart` 固定浅色、无 accent 注入。

## 后果

- 界面代码不再出现 `CupertinoColors.*`（原 76 处）与 `BorderRadius.circular`（原 14 处）；`theme_eink_test.dart` 含源码守卫断言，防止回流。
- 移除主题色相关状态与测试；`theme_accent_test.dart` 重写为 `theme_eink_test.dart`（tokens / 固定主题 / 设置兼容 / 风格守卫 / 设置页无主题颜色 / 电子纸确认框）。
- 其它测试仅改主题调用（`buildLightTheme()` / `buildCupertinoLightTheme()`）与滑条宽度阈值（卡片 1px 描边使内容宽少 2px）。
- 验证：`flutter analyze` 零告警；`flutter test` 107/107 通过。Android 调试 APK 构建本次未跑完（15 分钟无输出已中止），真机/模拟器未连接，视觉观感待用户在 Android 上确认。
- 未做：中文字体打包（仍走系统字体，Spec 的 Public Sans 未引入）、暗色反相变体、桌面宽屏外壳。

## 修订：布局结构对齐 RAGchat（2026-12-25，仍保留电子纸皮肤）

用户要求下方导航条、页面布局与设置页参考 RAGchat，并确认「结构照搬、皮肤留电子纸、底栏保留『问答/文档/设置』」。因此覆盖上文「导航外壳沿用 ADR-0008 底部标签栏」一项：

- **底部导航**：`CupertinoTabBar` 改为居中悬浮 `EinkDock`（纸底、1px 细线、方角；图标 20 + 标签 13 + 选中 12×1.5 墨线；按下只切底色；无模糊无阴影）。键盘弹出时整条 180ms 下滑隐藏（`KeyboardDockScope`），各页通过 `kDockReserve=96` / `kPageBottomReserve=120` 让位。
- **页面布局**：各页改用 `EinkPageScaffold` + `EinkHeaderBar`（居中标题 + 等宽编号如 `01 / CONVERSATION`、`02 / DOCUMENTS`、`03 / CONFIG`；左右动作；底部 1px 细线）；分组用 `IosSection` 编号行（`01 / MODEL` + 细线 + 方点），页边距由 16 改为 24，分区间距 28。
- **设置页**：分组顺序与编号为 01 / MODEL（重新扫描·准备页·重新加载同一动作行）、02 / CANDIDATES、03 / PERSONA、04 / RETRIEVAL、05 / BACKEND、06 / STORAGE（统计与清空合并）、07 / DIAGNOSTICS。
- **未改变的电子纸约束**：仍零圆角、零阴影、零模糊、无彩色；RAGchat 的玻璃模糊 / 胶囊圆角 / 渐变底不引入（`theme_eink_test.dart` 源码守卫继续约束）。ADR-0008 的「单列 + 底部三标签」信息架构保留。

## 修订：字号对齐 RAGchat 纸页字阶（2026-12-25）

用户反馈界面文字偏大。核对 RAGchat（ADR-0012）：档案码 9 / dock 11 / 次要 12 / 正文 13 / 控件 14 / 区块标题 18 / 报头 23。本皮肤三档字号从「标题 20 / 正文 16 / 说明 13」下调为 **标题 18 / 正文 13 / 说明 12**；页头标题 14/700、档案码 9 同步对齐 RAGchat 的 `ArchiveHeaderBar` / `ArchiveCode`。Markdown 答案只用三档：h1 用标题档 18，h2 及以下回正文档 13 靠字重（700/600）分层次，表格与代码块用说明档 12 等宽，行内代码继承正文等宽；答案行高由 1.7 调为 1.6（对齐 RAGchat）。

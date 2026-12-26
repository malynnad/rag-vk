# rag_kb（RAG 知识库问答）

本地优先的离线 RAG 问答 App（Flutter，Android）：文档解析分块 → 本地嵌入向量（nobodywho / Qwen3-Embedding-0.6B）→ SQLite 单文件索引 → 生成答案并附 `[n]` 可核查引用。视觉为固定浅色的电子纸皮肤（见 `docs/adr/0010-eink-skin.md`）。后续迭代方向与可参考项目见 `docs/迭代计划.md`。

## 两个生成后端（见 `docs/adr/0009-cloud-generation-backend.md`）

- **本地模型（默认）**：两个 GGUF 模型都在手机本地跑，文档与问题不出手机。
- **云端 API**：OpenAI 兼容 `/chat/completions`（默认 `https://api.deepseek.com`，可换任意兼容中转），SSE 流式生成。

规则与边界：

- 默认始终是本地模型，**不会自动切云端**；用户主动选「云端 API」并填写 API Key 后才外发请求。
- 选云端但未填 Key 时，运行时仍用本地模型，界面会明确提示。
- **云端模式下，检索到的资料分块、问题、会话历史与回答风格会发送给服务商**；不用时请切回本地模型。
- 嵌入模型始终在本地运行：云端模式仍需本地嵌入模型文件，但不需要本地生成模型文件。
- API Key 只保存在系统安全存储（Android Keystore），不写入 `settings.json`。
- 云端每轮回答会显示本轮 token 与估算费用；设置页显示今日 / 累计估算，价格表集中维护在 `lib/rag/pricing.dart`。

## 模型下载（断点续传 + SHA-256）

- 候选目录（`lib/rag/model_catalog.dart`）每个模型带 `sizeBytes` 与 `sha256`（魔搭 files API 核对）；`lib/rag/model_downloader.dart` 负责下载：HTTP Range 续传、手动跟随 302、网络/超时/5xx 指数退避重试、流式 SHA-256 校验（`crypto` 包）。
- 未完成内容写 `<模型目录>/<文件名>.part`；中断或进程被杀后保留，下次点下载自动续传。校验通过才改名为 `.gguf` 并切换为当前模型；哈希不符或大小不符拒绝入库。服务器忽略 Range 返回 200 时自动从头重下。
- 设置页候选行在存在 `.part` 时显示「已下 X，点云朵从断点续传」；当前未做磁盘/内存预检、后台前台服务与主动暂停。

## 构建与测试

```bash
flutter pub get
flutter analyze
flutter test
flutter build apk --release --target-platform android-arm64
```

依赖说明：`pubspec.yaml` 通过 `dependency_overrides` 固定了 `sqlite3`、`android_file_picker`、`file_picker_platform_interface` 等版本，原因是较新版本在本机离线测试或当前 Kotlin/Flutter 组合下会构建失败；升级前请先验证 `flutter test` 与 APK 构建。

答案渲染：`markdown` 包只用于把模型输出的 Markdown 解析成 AST（纯 Dart、无原生依赖），样式与 `[n]` 可点引用由 `lib/app/markdown_answer.dart` 按电子纸规范自绘（标题/加粗靠字重、代码块与表头用 kPanel 底色、1px kRule 细线表格；行内代码不参与引用解析）。

### nobodywho 原生库（当前 7.0.0）

构建时 Gradle 会从 GitHub Releases 拉 `libnobodywho-flutter-aarch64-linux-android-release.so`（约 140 MB），国内直连只有 ~50 KB/s。可先用镜像（如 `https://gh-proxy.com/` 前缀）下载，校验与 GitHub API 资产的 `sha256` 一致后放到缓存目录，构建会直接命中：

```
build/nobodywho/nobodywho-cache/nobodywho/<版本>/android-arm64-v8a/libnobodywho_flutter.so
```

镜像地址示例：`https://gh-proxy.com/https://github.com/nobodywho-ooo/nobodywho/releases/download/nobodywho-flutter-v7.0.0/libnobodywho-flutter-aarch64-linux-android-release.so`。

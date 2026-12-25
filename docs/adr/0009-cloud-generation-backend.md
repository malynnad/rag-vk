# 增加云端生成后端：本地模型 / 云端 API 两个选择

2026-12-25。用户要求「也增加接入 api 接口，不局限于本地，两个选择」。现有架构（ADR-0004/0005）是单进程本地 GGUF；另一成品 RAGchat v1.4.1 已实现同类双后端（RAGchat 的 ADR-0013 与 `lib/rag/cloud_gateway.dart`、`secret_store.dart`、`pricing.dart`），作为移植蓝本。本 ADR 记录 rag-vk 的取舍。

## 状态

accepted（2026-12-25 实施；规格见 docs/specs/2026-12-25-cloud-generation-backend.md）

## 决策

1. **只换生成，嵌入固定本地**：`settings.backend = local | cloud`，默认 `local`。云端只走 OpenAI 兼容 `POST {baseUrl}/chat/completions`（`stream: true`，SSE）。检索向量继续由本地 Qwen3-Embedding-0.6B 生成；索引、分类过滤、拒答阈值 0.30、[n] 引用解析零改动。云端模式仍需嵌入模型文件，但不需要生成 GGUF。
2. **不自动外发**：默认本地；用户主动选云端且 key 非空才发网络请求；切云端但没填 key 时保持本地并在 UI 提示，不静默失败。
3. **网关接缝不破**：`ModelGateway` 与 `RagService` 构造签名不变，现有测试不重写。新增 `CloudGateway`（生成/停止/用量）；云端模式的 `ModelGateway` 由 `CompositeGateway` 提供：embed / embedBatch / embedModelId / resetSession 委托本地 nobodywho，generate / stopGeneration 委托 CloudGateway。`NobodyWhoGateway` 增 `loadChat` 开关，云端模式只加载 encoder，避免白载 5.23 GB 生成权重（ADR-0005 内存预算）。
4. **密钥不进 settings.json**：`SecretStore` 接缝（生产 `flutter_secure_storage`：Android Keystore / iOS Keychain；测试用内存实现）；settings 只持久化 backend / cloudBaseUrl / cloudModel。
5. **就绪条件跟着后端**：本地＝生成与嵌入模型文件都在；云端＝嵌入模型文件在 + key 非空。`entered = confirmed && 当前后端就绪`。模型准备页与设置页共用同一套后端控件，避免首启进不去设置页。
6. **上下文预算跟着后端**：本地 8192（现状）；云端 64000（DeepSeek 64K 留余量）。`RagService.contextSize` 由 AppState 按后端传入；ADR-0006 的 90% 预检、历史剥离、追问兜底、新对话不变。
7. **费用与隐私显性化**：云端每轮读 SSE 末尾 usage，按 `pricing.dart` 估算本轮费用（未知模型只显 token 不编价格）；写 `usage_log`（DB v3 仅增表）供今日 / 累计展示；本地不记不显。设置页云端分组写明：检索到的资料分块、问题、会话历史与回答风格会发给服务商。
8. **错误可读、可停**：401/403、402、429、超时、断网、HTTP 非 200 映射成一句人话；`stopGeneration()` 直接 `HttpClient.close(force: true)` 掐断 SSE；`测试连接` 走 `GET {baseUrl}/models`，不发对话不耗 token。
9. **资源随切换释放**：切云端时 dispose 本地生成模型（重建服务）；切回本地重新加载。改云端 baseUrl / model / key 同样重建网关（云侧无状态，代价小）。

## 备选方案（未采纳）

- **嵌入也走云端**（`/embeddings`）：向量维度不同触发索引 stale + 全量重建；分类过滤与 0.30 阈值按 0.6B 标定会失准；DeepSeek 无嵌入端点。留作后续扩展点（`embed_model_path` / `vector_dim` 守卫已具备）。
- **自动云端回落**：用户没主动选就不外发数据。
- **Hindsight 服务端融入**（2026-12-25 评估）：需 PostgreSQL 14+、Python 服务进程、外部 LLM；与手机离线单进程、内存预算冲突；官网场景表也把「静态语料文档问答」划给传统 RAG。不接入，只借鉴检索思路。

## 后果

- 本地隐私承诺只在 `backend = local` 时成立；云端模式会把检索到的分块发出去，README 与设置页必须写清。
- 新增依赖 `flutter_secure_storage: ^11.2.0`（与 RAGchat 同版），需重新 `pub get` 并真机验证构建与密钥读写。
- 新增 DB v3（仅加 `usage_log` 表，幂等迁移）；旧库文档 / 分类 / 会话不受影响。
- 会话页头上下文占用百分比在云端模式下按 64K 计算；切换后端即换一套预算。
- 现有测试保持全绿；新增云端网关 / 后端策略 / 迁移 / 用量测试（见规格 §5）。

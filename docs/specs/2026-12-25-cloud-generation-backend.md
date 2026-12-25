# 云端生成后端 规格说明书（本地模型 / 云端 API 两个选择）

日期：2026-12-25
依据：ADR-0009（新增，生成后端双选择）、ADR-0006（会话与上下文预算）、ADR-0005（内存实测与本地默认）；移植蓝本：RAGchat v1.4.1（`lib/rag/cloud_gateway.dart`、`secret_store.dart`、`pricing.dart`、设置页 `05 / BACKEND` 分组；其 ADR-0013）。

## 1. 问题与目标

rag-vk 目前只能本地 Qwen3-8B GGUF 生成（约 8 tok/s、首字约 3 秒，质量天花板明确）。本规格增加第二个生成后端：**OpenAI 兼容云端 API**（默认 DeepSeek 端点，可换任意兼容中转）。用户显式选择「本地模型 / 云端 API」，默认本地。

**不做**：云端嵌入（检索、分类过滤、拒答阈值、`[n]` 引用全部保持本地向量不动）；重排；自动云端回落；Hindsight 服务端接入。

## 2. 用户故事

| 编号 | 故事 | 验收 |
|---|---|---|
| US-18 | 生成后端二选一：设置页可切「本地模型 / 云端 API」，重启后保持；默认本地 | 设置页分段控件切换并持久化；旧 settings.json 无该字段时读为 `local` |
| US-19 | 云端配置与密钥：Base URL、模型名、API Key 三项可填可保存；key 不进 settings.json | key 经 `SecretStore` 存系统安全存储；`settings.json` 仅出现 `backend`/`cloudBaseUrl`/`cloudModel`；重启后 key 仍有效 |
| US-20 | 无 key 不误切：选云端但 key 为空时，运行时仍走本地并给出提示 | 无 key 且本地模型在 → 问答走本地；设置页/准备页显示「未填写 API Key，当前仍用本地模型」；不发任何云端请求 |
| US-21 | 连接自检：云端分组内点「测试连接」，走 `GET {baseUrl}/models` 自检 | 成功显示模型数量/首个模型名；失败显示人话原因（401/402/429/超时/断网/返回格式）；不消耗生成 token |
| US-22 | 云端问答：同一问题切云端后流式输出，`[n]` 引用、参考来源面板、停止、拒答行为不变 | 真机：流式出字、点引用可核原文、停止按钮即刻停、低于阈值仍拒答；检索/嵌入代码零改动 |
| US-23 | 就绪条件跟后端：云端模式只需嵌入模型文件 + 有效 key，不要求生成模型 | 未下载生成模型时，选云端并填 key 即可从准备页进入问答；本地模式仍需双模型 |
| US-24 | 上下文预算跟后端：本地 8192、云端 64000（DeepSeek 64K 留余量） | 会话页头占用百分比按当前后端计算；超 90% 预检仍工作并提示开新对话；切后端后占用重算 |
| US-25 | 云端费用可见：每条云端回答显示本轮 token 与估算费用；设置页显示今日/累计估算；本地不显示不记账 | 答案气泡出现「本轮 N tokens · ≈¥x」（未知模型只显 token）；设置页显示今日/累计；切回本地后新一轮不计费 |
| US-26 | 切换释放资源：本地→云端时释放生成模型；切回本地重载双模型；改 Base URL/模型/key 即时生效 | 真机可用内存回升（不再驻留 5.23 GB 生成权重）；切回本地问答正常；改配置下一次问答用新配置 |
| US-27 | 错误可读：401/403、402、429、超时、断网、HTTP 非 200 给一句人话，不透传原始 JSON | 假服务器测试 + 真机断网/错 key 各看到对应提示；重试可恢复 |
| US-28 | 隐私边界显性化：设置页云端分组写明数据外发范围；本地为默认且不自动外发 | 云端模式下文案可见：「检索到的资料分块、问题、会话历史与回答风格会发送给服务商」 |

## 3. 关键设计

### 3.1 设置与密钥

`AppSettings` 新增（全部带默认值，旧 `settings.json` 缺字段向后兼容）：

| 字段 | 默认 | 说明 |
|---|---|---|
| `backend` | `'local'` | `'local' \| 'cloud'` |
| `cloudBaseUrl` | `'https://api.deepseek.com'` | 末尾带不带 `/` 都拼对 `{base}/chat/completions`、`{base}/models` |
| `cloudModel` | `'deepseek-flash'` | 可改任意兼容模型名（如 `deepseek-v4-pro`） |

API key 不进 `settings.json`：`SecretStore` 接缝（生产 `SecureSecretStore` → `flutter_secure_storage`，Android Keystore / iOS Keychain；测试 `MemorySecretStore`），键名 `cloud_api_key`。依赖新增 `flutter_secure_storage: ^11.2.0`。

**回落规则（"active backend"）**：`cloudActive = backend == 'cloud' && apiKey.trim().isNotEmpty`。`backend == 'cloud'` 但 key 为空时运行时按本地执行（若本地模型也不在则未就绪），不静默外发、不静默失败。

### 3.2 网关组装（不改 `RagService` 构造签名）

```
ModelGateway（现有接口，签名不变）
├─ 本地：NobodyWhoGateway（encoder + chat，现状）
└─ 云端：CompositeGateway implements ModelGateway, UsageReporting
     ├─ embed / embedBatch / embedModelId / resetSession → NobodyWhoGateway(loadChat: false，仅 encoder)
     └─ generate / stopGeneration / lastUsage / usageModelId → CloudGateway
```

- `NobodyWhoGateway` 增构造参数 `loadChat = true`：`_load()` 只加载 encoder；`loaded` 只要求 encoder 已完成；`generate` 在 `!loadChat` 时抛 `StateError`（编程错误）。云端模式避免白载 5.23 GB 生成权重。
- `CloudGateway`（新 `lib/rag/cloud_gateway.dart`，从 RAGchat 移植）：
  - `POST {base}/chat/completions`，`stream: true`，`stream_options: {include_usage: true}`，`temperature: 0.6`（首发固定，不加设置项），`Authorization: Bearer <key>`。
  - 纯函数：`toApiMessages`、`parseSseLine`、`parseSseUsage`、`friendlyCloudError(status, body)`。SSE 只取 `choices[0].delta.content`，忽略 `reasoning_content`、空增量、`[DONE]`、非 `data:` 行、坏 JSON；usage 取 `prompt_tokens`/`completion_tokens`。
  - `ping()`：`GET {base}/models`，解析 `data[].id`；不触发对话。
  - `stopGeneration()`：`_stopped = true` 并 `HttpClient.close(force: true)`；`finally` 关闭并置空 client。
  - 超时：生成 60 s、连接 20 s、ping 15 s。
  - 错误人话：401/403「API key 无效或没有权限」；402「账户余额不足」；429「请求太频繁，被限流了」；超时「连接超时：检查网络，或把 baseURL 换成可用的中转」；断网「连不上服务器」；断流「请求中断」；其它「请求失败（HTTP xxx）：<截断 200 字>」。
- `UsageReporting`（`model_gateway.dart`）：`TokenUsage? get lastUsage; String get usageModelId;`；`TokenUsage`（`models.dart`）：`promptTokens`、`completionTokens`。

### 3.3 就绪矩阵与入口

| 状态 | 本地嵌入文件 | 本地生成文件 | API key 非空 | 就绪 |
|---|---|---|---|---|
| 本地模式 | 需在 | 需在 | 不需要 | 是 |
| 云端模式，key 已填 | 需在 | **不需要** | 需要 | 是 |
| 云端模式，key 为空 | 需在 | 按本地模式要求 | 否 | 走本地；缺生成模型则否 |

`AppState`：`bool get cloudActive`、`bool get ready`（按上表；替代现在只认双文件的 `modelsReady`）；`entered = settings.confirmed && ready`（`main.dart` 经 `state.entered` 门控、`model_prep_page.dart` 按钮 `onPressed: state.ready ? state.confirmModels : null`）。

### 3.4 上下文预算

- `contextSizeFor(cloudActive)`：本地 `8192`，云端 `64000`；`RagService.contextSize` 由 `AppState.ensureService()` 与 `updateRetrieval()` 两处按当前后端传入（注意 `updateRetrieval` 现在没传，需补）。
- ADR-0006 机制不变：`projectedUsage`（含资料卡估算）、90% 安全系数、历史剥离、追问拼问兜底、新对话清空、会话不持久化。
- 拒答阈值 0.30、topK、分类 SQL 过滤均不变（本地嵌入）。

### 3.5 用量记录与费用（DB v3）

`VectorStore.schemaVersion` 2 → 3，`_createSchema` 幂等加表（沿用 `_addV2` 套路）：

```sql
CREATE TABLE IF NOT EXISTS usage_log(
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  ts INTEGER NOT NULL,
  model TEXT NOT NULL,
  prompt_tokens INTEGER NOT NULL,
  completion_tokens INTEGER NOT NULL,
  cost REAL               -- 未知价格模型存 NULL，不参与金额累计
);
CREATE INDEX IF NOT EXISTS idx_usage_ts ON usage_log(ts);
```

- `addUsage({promptTokens, completionTokens, model, cost, DateTime? at})`。
- `usageSummary({DateTime? since})` → `({int calls, int promptTokens, int completionTokens, double estimatedCost, int unpricedCalls})`；今日 = `since` 本地零点，累计 = 不传。存在 `unpricedCalls > 0` 时 UI 只显 token 不显金额。
- `RagService.ask()` 收尾：若 gateway 是 `UsageReporting` 且 `lastUsage != null`，按 `estimateCost(usageModelId, usage)` 估算并 `store.addUsage(...)`，`AnswerDone` 新增字段 `TokenUsage? usage`。本地网关不实现 → `usage` 为 null → 不落库、不显示。
- `pricing.dart`（从 RAGchat 移植）：按模型名含 `flash` → 输入 1 / 输出 4 元每百万 token，含 `pro` → 4.5 / 13.5；认不出返回 null；`formatTokens`（1234→1.2k）；`formatCost`（<¥0.01 四位小数等）。价格表集中一处，改价只改这里。

### 3.6 界面

- **共用组件** `lib/app/backend_controls.dart`：分段选择（本地模型 / 云端 API）+ 云端三字段 + 保存 + 测试连接 + 隐私提示 + 无 key 提示；设置页与模型准备页共用，避免首启进不去设置页。
- **设置页**（`settings_page.dart`）：在 `_modelSection` 之前插入 `_backendSection`（header: `生成后端`）；云端激活时费用行显示今日 / 累计；`_modelSection` 的生成模型选择与 GPU 开关在云端激活时禁用并注明「云端模式由 API 模型名决定」；嵌入模型选择保持可用（stale/重建守卫照旧）。
- **模型准备页**（`model_prep_page.dart`）：嵌入同样的后端控件；云端激活时生成模型卡片标「云端模式无需生成模型」，底部按钮按 `state.ready` 启用。
- **问答页**（`qa_page.dart`）：`AnswerDone.usage != null` 时在答案气泡下显示 `本轮 N tokens · ≈¥x`（未知价格只显 token）；拒答与本地回答不显示。占用百分比继续用 `service.contextUsage(history)`，随 `contextSize` 自动变化。

## 4. 改动清单

### 新增

| 文件 | 内容 |
|---|---|
| `lib/rag/cloud_gateway.dart` | `CloudGateway`、`CloudApiException`、`toApiMessages`、`parseSseLine`、`parseSseUsage`、`friendlyCloudError`、`ping()` |
| `lib/rag/composite_gateway.dart` | `CompositeGateway`（embed→本地，generate→云端，转发 `UsageReporting`） |
| `lib/rag/secret_store.dart` | `SecretStore` 接缝 + `SecureSecretStore` + `MemorySecretStore`（移植 RAGchat） |
| `lib/rag/pricing.dart` | `TokenPrice`、`priceFor`、`estimateCost`、`formatTokens`、`formatCost`（移植 RAGchat） |
| `lib/app/backend_policy.dart` | 纯函数：`cloudActive`、`readyFor`、`contextSizeFor`（好测，不碰插件） |
| `lib/app/backend_controls.dart` | 设置页 / 准备页共用的后端控件 |
| `test/cloud_gateway_test.dart` | 纯函数与错误映射 |
| `test/cloud_gateway_stream_test.dart` | loopback 假服务器跑真请求/SSE/停止/usage/ping |
| `test/composite_gateway_test.dart` | 委托关系与 usage 转发 |
| `test/backend_policy_test.dart` | 回落、就绪矩阵、contextSize |
| `test/pricing_test.dart` | 价格档位、未知模型、格式化 |

### 修改

| 文件 | 改动 |
|---|---|
| `lib/rag/models.dart` | `TokenUsage`；`AnswerDone` 增可选 `usage` |
| `lib/rag/model_gateway.dart` | `UsageReporting` 接口（`ModelGateway` 不变） |
| `lib/rag/nobodywho_gateway.dart` | `loadChat` 开关：仅 encoder 加载、`loaded` 判定、`generate` 守卫、`resetSession/stop` 对空 chat 容错 |
| `lib/rag/rag_service.dart` | 收尾读 `UsageReporting`、写 `addUsage`、`AnswerDone.usage` |
| `lib/rag/vector_store.dart` | v3：`usage_log` 幂等建表、`addUsage`、`usageSummary` |
| `lib/app/settings.dart` | `backend`/`cloudBaseUrl`/`cloudModel` 默认值、读写兼容 |
| `lib/app/app_state.dart` | `cloudApiKey` + `SecretStore`、init 读 key；`cloudActive`/`ready`/`entered`；`ensureService()` 按后端组装（本地原样 / 云端 composite + 仅 encoder）、`warmUp`、`reloadModels` 释放；`updateRetrieval` 传 `contextSize`；`setBackend`、`setCloudKey`、`setCloudEndpoint`、`testCloudConnection`；`ready` 替换 `modelsReady` |
| `lib/app/settings_page.dart` | `_backendSection`、云端态模型区禁用与提示、费用行、隐私文案 |
| `lib/app/model_prep_page.dart` | 后端控件、生成模型卡云端态、按钮 `state.ready` |
| `lib/app/qa_page.dart` | 答案气泡后用量/费用行 |
| `pubspec.yaml` | 加 `flutter_secure_storage: ^11.2.0` |
| `CONTEXT.md` | 新增「生成后端」「云端 API」「测试连接」等术语 |
| `test/settings_test.dart`、`store_migration_test.dart`、`rag_service_test.dart` | 增补后端默认值/往返、v2→v3 迁移、usage 落库用例 |
| widget 测试（settings/prepare/qa） | 后端分组、云端就绪、用量行 |

## 5. 测试决策

- **接缝不变**：`FakeGateway` 维持现有行为；另加一个实现 `UsageReporting` 的 Fake 用于验证用量路径；`CloudGateway` 用 loopback `HttpServer`（`dart:io`）测真实 HTTP/SSE，不出网。
- **移植 RAGchat 用例**：`toApiMessages` 角色映射；`parseSseLine` 正常/空 delta/`[DONE]`/注释行/坏 JSON；`parseSseUsage`；SSE 流式逐块、请求带 `Authorization`/`model`/`stream`/`stream_options`、usage 捕获；401 人话；停止后中断；`ping()` 解析 `data[].id` 与错误；baseURL 尾斜杠。
- **策略纯函数**：回流规则 4 组（local / cloud+key / cloud 无 key+本地全 / cloud 无 key+无本地生成）；contextSize 8192/64000。
- **存储**：v2 手写 schema 升 v3 → `usage_log` 存在、旧 documents/chunks/categories 数据与分类完好；`addUsage`/`usageSummary` 今日边界与 `unpricedCalls`。
- **服务**：`RagService` + UsageReporting Fake → `AnswerDone.usage` 且落库；本地 Fake → `usage == null` 且不落库；拒答轮不产生用量。
- **Widget**：设置页切云端无 key 提示、隐私文案、测试连接按钮调用假实现；准备页云端模式无生成模型可点进入；问答页仅云端完成事件出现用量行。
- **回归**：现有 74 例全绿、`flutter analyze` 零警告。预计新增约 25 例。

## 6. 真机冒烟清单（用户输入中文，adb 截图验证）

1. 本地回归：默认本地模式问答、`[n]` 引用、参考来源、拒答、新对话清空不变；无云端请求。
2. 切云端但先不填 key：保持本地并显示提示；填 key → 测试连接成功 → 保存。
3. 云端问答：流式出字；停止按钮即时生效；引用/来源面板正常；答案气泡出现本轮 token 与费用。
4. 云端容量：页头占用按 64K 计算，多轮追问不再提前提示满。
5. 就绪：删除/未装生成模型时，云端模式仍可进入并问答；切回本地提示需要生成模型。
6. 资源释放：本地双模型已加载 → 切云端后可用内存回升（不驻留生成权重）；切回本地重载问答正常。
7. 错误：断网、改错 key、改错 Base URL 各得到人话提示，恢复后重试成功。
8. 安全与持久化：重启后 backend/baseUrl/model 保留、key 仍在安全存储；`settings.json` 无明文 key。
9. 迁移：旧 rag.db 升级后文档/分类/会话正常，费用统计从新记录起算。
10. 回归：删除文档级联、清空知识库、重建索引、模型切换 stale 横幅正常。

## 7. 明确不做（本轮）

- 云端嵌入 / 云端 rerank（保留 `embed_model_path`/`vector_dim` 守卫作后续扩展点）
- 自动云端回落、多个 API 配置档、流式以外的协议（Anthropic/Gemini 原生）、工具调用/思考内容展示
- 精确 tokenizer（仍按 1 字符≈1 token 保守估算，云端 64K 预算偏保守可接受）
- Hindsight 服务端接入（见 ADR-0009 备选）；OCR；iOS；云同步
- 实时拉取价格/汇率（价格表静态在 `pricing.dart`，改价手动改一处）

## 8. 风险与待验证

- `flutter_secure_storage ^11.2.0` 的 Android 构建（compileSdk/minSdk、Kotlin 版本）与真机 Keystore 读写需先验证；读写失败时要显式报错，不降级明文落盘。
- DeepSeek 模型名（`deepseek-flash` / `deepseek-v4-pro`）与单价来自 RAGchat 2026-11 文档，实施前用实网 `/models` 与官方价目核对一次；未知模型已有「只显 token 不编价格」兜底。
- 云端 `usage` 依赖服务端支持 `stream_options.include_usage`；不支持时 `lastUsage` 为 null：不显示费用、不记账，问答不受影响（规格要求行为优雅降级）。
- 云端模式下检索分块会离开手机：设置页与 README 必须写清；默认本地、不自动切云端，避免误外发。
- 64K 仍按字符粗估 token，可能高估导致提前提示开启新对话（保守方向可接受）；首版不引入真实 tokenizer。
- `CompositeGateway.dispose` 需同时释放本地 encoder 与云端 client；切换后端时 `reloadModels` 先停生成再释放（沿用现有防「流式迭代中回收 Rust 模型」的做法）。

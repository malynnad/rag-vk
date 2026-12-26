# ADR-0005：真机验证结论与 CPU 后端默认

日期：2026-11-14
状态：已接受
依据：规格书 §7「实现前必须验证」第一个 ticket；OnePlus PKR110（骁龙 8 至尊版 / Adreno，14.8 GB RAM）实测

## 实测数据（nobodywho 6.0.0，debug APK，真机）

| 验证项 | 结果 |
|---|---|
| 嵌入模型加载（Qwen3-Embedding-0.6B Q8_0，0.64 GB） | 冷 9.7 s / 热 1.3 s |
| encode | 1024 维；单次约 2.6–2.9 s（当时 Encoder 默认 useGpu=true，走 Vulkan） |
| 语义区分度 | 相关句 cos 0.636 vs 无关句 0.174 → 拒答阈值 0.3 落在间隔内，初值合理 |
| 生成模型加载（Qwen3-8B Q4_K_M，5.23 GB） | GPU 13.4 s / CPU 3.0 s |
| 首 token（57 token 短提示） | GPU 5.1 s / CPU 3.2–3.8 s |
| 纯 decode | GPU ≈6.9 tok/s / CPU ≈7.7–8.0 tok/s |
| 加载后可用 RAM | GPU 1.8 GB / CPU 7.4 GB |
| 双模型共存（生产配置） | 通过：CPU chat 驻留时加载 encoder 1.3 s，共存后可用仍 7.4 GB，decode 无衰减，无 OOM/LMK |

## 决策

1. **生成模型选 Qwen3-8B Q4_K_M**（成熟架构，nobodywho 可加载，验证项 1 通过）。不降 Q3、不换 4B：CPU mmap 模式下内存余量充足。
2. **默认 CPU 后端（useGpu=false）**，GPU 仅作设置项开关。理由：本机 Adreno 上 llama.cpp Vulkan 全面慢于 ARM CPU（i8mm），且 GPU 把 5.2 GB 权重拷入匿名内存（可用 RAM 7.0→1.8 GB），CPU 走 mmap 文件页缓存（7.4 GB 余量，可回收）。
3. **2× 内存规则不达标但实测通过**：规则保守（按匿名内存估），mmap 模式下权重占可回收页缓存。以实测共存为准。
4. 嵌入与生成模型**同进程共存**确认可行（US-8 单进程离线架构成立）。

## 已知限制（v1 接受，后续观察）

- 每次 ask/encode 有约 3 s 固定开销（首 token 3.2–3.8 s 不随 warmup 消失）；RAG 长提示的 prompt 处理速度待冒烟实测，过慢则降 topK/上下文或换 4B。
- nobodywho `downloadModel` 有进度回调但**不支持续传**；US-1 以进度条 + 失败重试 + 手动导入兜底，续传缺口如实告知。（2026-12-26 已改用自研 `ModelDownloader`：HTTP Range 续传 + SHA-256 校验；见方向 A / app/README.md。）
- 摄取队列在 App 前台运行（解析走 compute isolate，UI 不卡）；未做前台服务通知，退后台长时间摄取可能被系统杀——几百份文档的 overnight 场景建议保持前台/充电。
## 修订一（2026-12-25 实测：Vulkan 在 RAG 长提示下反超）

后续用 nobodywho 7.0.0 复测真实问答路径（OnePlus PKR110，同一道题、每轮重启清空会话、topK=8、本地 4B/9B + 嵌入 0.6B）：

| 模型 | 后端 | 首字/prefill | decode | 备注 |
|---|---|---|---|---|
| Qwen3.5-4B | Vulkan GPU | 25.0 s（约 50 tok/s） | 12.4 tok/s | 答案 23 token，总 26.8 s |
| Qwen3.5-9B | Vulkan GPU | 44.8 s（约 25.5 tok/s） | 6.7 tok/s | 答案 346 token，总 96.6 s |

- 4B CPU 总耗时 59.5 s（约 22 tok/s prefill）；6.0.0 对照：4B GPU 29.2 s / CPU 65.1 s，7.0 无回退。
- 本 ADR 上表「GPU 慢于 CPU」只在短提示（57 token）下成立：固定开销占主导。RAG 的 topK=8 提示约 1200 token 时 prefill 主导，Vulkan 约为 CPU 的 2 倍。
- 9B + GPU 首轮耗时随回答长度变化（约 60–100 s），回到旧 8B 体验量级；可用内存约 1.2–1.8 GB，余量偏小（曾出现一次进程内 4B→9B GPU 切换后应用回到桌面，原因未确证）。
- 设置页与切换确认弹窗文案已改为「长提示下 Vulkan 比 CPU 快约 2 倍且更省内存（ADR-0005 修订）」；默认值见下方修订二。

## 修订二（2026-12-25）：默认后端改为 Vulkan GPU（0.1.0）

- 用户决定将 `settings.useGpu` 默认值改为 `true`：`AppSettings()`、`AppSettings.load`（旧 settings.json 未写 `useGpu` 时）与 `NobodyWhoGateway` 构造默认值均为 `true`；CPU 保留为设置页 05 / BACKEND 的开关。
- 迁移行为：旧 settings.json 里显式写了 `useGpu: false` 的用户保持 CPU，不覆盖既有选择；只有缺字段或新安装才取 GPU 默认。
- 设置页文案与 ADR 上文修订一的实测结论一致：RAG 长提示下 Vulkan 比 CPU 快约 2 倍且 PSS 更低。9B + Vulkan 可用内存约 1.2–1.8 GB，内存风险列入后续观察（见 `docs/迭代计划.md`）。

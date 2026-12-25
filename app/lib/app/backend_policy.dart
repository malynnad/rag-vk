/// 生成后端策略（ADR-0009）：纯函数，不碰插件/文件系统，便于单测。
/// 本地默认；选云端但 key 为空时运行时按本地执行（不静默外发）。
library;

const String backendLocal = 'local';
const String backendCloud = 'cloud';

/// 本地上下文窗口（ADR-0006 现状）。
const int localContextSize = 8192;

/// 云端上下文窗口（DeepSeek 64K 留余量）。
const int cloudContextSize = 64000;

/// 云端是否实际生效：选了云端且 key 非空。
bool cloudActiveFor({required String backend, required String? apiKey}) =>
    backend == backendCloud && (apiKey?.trim().isNotEmpty ?? false);

/// 就绪矩阵（US-23）：
/// - 本地：嵌入与生成模型文件都在；
/// - 云端（key 非空）：只需嵌入模型文件；
/// - 云端但 key 为空：按本地执行（需双模型）。
bool readyFor({
  required String backend,
  required String? apiKey,
  required bool embedModelReady,
  required bool chatModelReady,
}) {
  if (!embedModelReady) return false;
  if (cloudActiveFor(backend: backend, apiKey: apiKey)) return true;
  return chatModelReady;
}

/// 上下文容量跟后端（US-24）：本地 8192、云端 64000。
int contextSizeFor({required bool cloudActive}) =>
    cloudActive ? cloudContextSize : localContextSize;

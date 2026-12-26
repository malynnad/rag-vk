/// 候选模型目录（v2 P2）：设置页一键下载。
/// 2026-12-25 复核：换魔搭（ModelScope）直链（hf-mirror 不稳定，实测 502），
/// 生成档只保留 Qwen3.5-4B / 9B 两档：
/// - 9B 替代 Qwen3-8B 成为默认（同量级换代，nobodywho 6.0.0 起支持 qwen35 架构）；
/// - 4B 仅作低配机型退路；
/// - 14B 及以上不纳入（8B 的生成速度已是可接受极限，更大档位无实用价值）。
/// 嵌入模型维持 Qwen3-Embedding-0.6B Q8_0（官方文本嵌入未换代）。
/// 体积与 sha256 取自魔搭仓库 files API（2026-12-26 复核），下载后校验。
class CatalogModel {
  const CatalogModel({
    required this.isChat,
    required this.label,
    required this.url,
    required this.sizeBytes,
    required this.sha256,
    required this.note,
    this.isDefault = false,
  });

  final bool isChat;
  final String label;
  final String url;
  final int sizeBytes;

  /// 文件完整 SHA-256（小写十六进制，64 位）；下载完成校验通过才入库。
  final String sha256;
  final String note;
  final bool isDefault;
}

const List<CatalogModel> modelCatalog = [
  CatalogModel(
    isChat: true,
    label: 'Qwen3.5-4B Q4_K_M',
    url:
        'https://www.modelscope.cn/models/unsloth/Qwen3.5-4B-GGUF/resolve/master/Qwen3.5-4B-Q4_K_M.gguf',
    sizeBytes: 2740937888,
    sha256: '00fe7986ff5f6b463e62455821146049db6f9313603938a70800d1fb69ef11a4',
    note: '低配退路：性能不足的机型再选；综合题与引用稳定性弱于 9B',
  ),
  CatalogModel(
    isChat: true,
    label: 'Qwen3.5-9B Q4_K_M',
    url:
        'https://www.modelscope.cn/models/unsloth/Qwen3.5-9B-GGUF/resolve/master/Qwen3.5-9B-Q4_K_M.gguf',
    sizeBytes: 5680522464,
    sha256: '03b74727a860a56338e042c4420bb3f04b2fec5734175f4cb9fa853daf52b7e8',
    note: '默认档：8B 的换代；体积约 +0.65 GB，需真机实测首字与速度',
    isDefault: true,
  ),
  CatalogModel(
    isChat: false,
    label: 'Qwen3-Embedding-0.6B Q8_0',
    url:
        'https://www.modelscope.cn/models/Qwen/Qwen3-Embedding-0.6B-GGUF/resolve/master/Qwen3-Embedding-0.6B-Q8_0.gguf',
    sizeBytes: 639150592,
    sha256: '06507c7b42688469c4e7298b0a1e16deff06caf291cf0a5b278c308249c3e439',
    note: '1024 维；官方文本嵌入当前最新档，本机实测相关 0.64 / 无关 0.17',
    isDefault: true,
  ),
];

/// 候选展示排序（v2 bugfix）：先按类型分组——生成模型在前、嵌入模型在后；
/// 同类型内按体积升序。即 Qwen3.5-4B/9B → Embedding-0.6B。
List<CatalogModel> sortedCatalog() {
  final list = [...modelCatalog];
  list.sort((a, b) {
    if (a.isChat != b.isChat) return a.isChat ? -1 : 1;
    return a.sizeBytes.compareTo(b.sizeBytes);
  });
  return list;
}

import 'package:rag_kb/rag/model_catalog.dart';
import 'package:test/test.dart';

/// v2 P2：候选目录常量完整性。URL 于 2026-12-25 复核（魔搭 files API 取字节数，
/// resolve 链接实测 206 Range 可下），此处只守卫常量不被改坏。
void main() {
  test('目录条目完整：魔搭 https URL、正体积、备注非空', () {
    expect(modelCatalog, isNotEmpty);
    for (final m in modelCatalog) {
      expect(m.url, startsWith('https://www.modelscope.cn/models/'),
          reason: '${m.label} 应走魔搭直链');
      expect(m.url, endsWith('.gguf'));
      expect(m.label, isNotEmpty);
      expect(m.sizeBytes, greaterThan(0));
      expect(m.sha256, matches(RegExp(r'^[0-9a-f]{64}$')),
          reason: '${m.label} 应有小写十六进制 SHA-256 校验值');
      expect(m.note, isNotEmpty);
    }
  });

  test('三个候选的 SHA-256 与魔搭 files API 核对值一致（2026-12-26）', () {
    final bySha = {
      for (final m in modelCatalog) m.label: m.sha256,
    };
    expect(bySha['Qwen3.5-4B Q4_K_M'],
        '00fe7986ff5f6b463e62455821146049db6f9313603938a70800d1fb69ef11a4');
    expect(bySha['Qwen3.5-9B Q4_K_M'],
        '03b74727a860a56338e042c4420bb3f04b2fec5734175f4cb9fa853daf52b7e8');
    expect(bySha['Qwen3-Embedding-0.6B Q8_0'],
        '06507c7b42688469c4e7298b0a1e16deff06caf291cf0a5b278c308249c3e439');
  });

  test('候选收敛：生成 4B/9B，嵌入 0.6B；默认项各恰好一个', () {
    final chat = modelCatalog.where((m) => m.isChat).toList();
    final embed = modelCatalog.where((m) => !m.isChat).toList();
    expect(chat.map((m) => m.label).toList(), [
      'Qwen3.5-4B Q4_K_M',
      'Qwen3.5-9B Q4_K_M',
    ]);
    expect(embed.map((m) => m.label).toList(), [
      'Qwen3-Embedding-0.6B Q8_0',
    ]);
    expect(chat.where((m) => m.isDefault).length, 1);
    expect(embed.where((m) => m.isDefault).length, 1);
    expect(chat.firstWhere((m) => m.isDefault).label, contains('9B'));
    expect(embed.firstWhere((m) => m.isDefault).label, contains('0.6B'));
  });

  test('不再收录 14B 及更大的生成档、也不再收录嵌入 4B', () {
    for (final m in modelCatalog) {
      expect(m.label, isNot(contains('14B')));
      expect(m.label, isNot(contains('Embedding-4B')));
    }
  });
}

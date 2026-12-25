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
      expect(m.note, isNotEmpty);
    }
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

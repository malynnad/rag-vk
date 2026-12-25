import 'package:rag_kb/rag/chunker.dart';
import 'package:rag_kb/rag/models.dart';
import 'package:test/test.dart';

/// 分块接缝测试（规格书 §7：300–500 中文字符/块，重叠约 50 字）。
/// 独立真相源：程序构造的无重复字符文本，边界可手算。
void main() {
  /// 1000 个互不相同的汉字（CJK 统一表意文字区），无句读。
  String distinctText(int n) =>
      List.generate(n, (i) => String.fromCharCode(0x4E00 + i)).join();

  test('长文本分块：每块不超过 500 字，相邻块重叠 50 字，无信息丢失', () {
    final text = distinctText(1000);
    final chunks = Chunker.chunk([TextBlock(text)], DocFormat.txt);

    expect(chunks.length, greaterThan(1), reason: '1000 字必须切多块');
    for (final c in chunks) {
      expect(c.text.length, lessThanOrEqualTo(500));
    }
    // 非末块应落在 300–500 目标区间
    for (final c in chunks.sublist(0, chunks.length - 1)) {
      expect(c.text.length, greaterThanOrEqualTo(300));
    }
    // 相邻块重叠恰为 50 字：前块后缀 == 后块前缀
    for (var i = 0; i + 1 < chunks.length; i++) {
      final a = chunks[i].text, b = chunks[i + 1].text;
      expect(a.substring(a.length - 50), b.substring(0, 50),
          reason: '第 $i 与 ${i + 1} 块应重叠 50 字');
    }
    // 无信息丢失：去掉重叠后拼回原文
    final rebuilt = StringBuffer(chunks.first.text);
    for (final c in chunks.skip(1)) {
      rebuilt.write(c.text.substring(50));
    }
    expect(rebuilt.toString(), text);
  });

  test('短文本（≤500 字）整篇一块，不切分', () {
    final text = distinctText(280);
    final chunks = Chunker.chunk([TextBlock(text)], DocFormat.txt);
    expect(chunks.length, 1);
    expect(chunks.single.text, text);
    expect(chunks.single.index, 0);
  });

  test('分块优先在句子边界（。）断开，不腰斩句子', () {
    // 独立真相：10 句，每句 100 个不同汉字 + 。，共 1010 字。
    // 句末位置：100, 201, 302, 403, 504, ...（0 起算的字符下标）
    final sentences =
        List.generate(10, (i) => '${distinctText(100)}。').join();
    expect(sentences.length, 1010);

    final chunks = Chunker.chunk([TextBlock(sentences)], DocFormat.txt);

    expect(chunks.length, greaterThan(1));
    // 除末块外，每块都应以句号结尾（在句子边界断开）
    for (final c in chunks.sublist(0, chunks.length - 1)) {
      expect(c.text.endsWith('。'), isTrue,
          reason: '块「…${c.text.substring(c.text.length - 10)}」应在句末断开');
      expect(c.text.length, lessThanOrEqualTo(500));
    }
    // 信息不丢失：按 50 字重叠拼回原文
    final rebuilt = StringBuffer(chunks.first.text);
    for (final c in chunks.skip(1)) {
      rebuilt.write(c.text.substring(50));
    }
    expect(rebuilt.toString(), sentences);
  });

  test('MD 分块把标题路径并入块文本，让上下文参与检索', () {
    final blocks = [
      TextBlock('需要 Flutter SDK 3.50。', headingPath: '安装指南 > 环境要求'),
    ];
    final chunks = Chunker.chunk(blocks, DocFormat.md);
    expect(chunks.single.text, '安装指南 > 环境要求\n需要 Flutter SDK 3.50。');
    expect(chunks.single.headingPath, '安装指南 > 环境要求');
  });

  test('CSV 每个行组块的文本都带表头，长行组切分后仍带', () {
    // 独立真相：30 行数据，每行 20 字 → 600 字 + 换行 > 450，必切多块
    final rows = List.generate(
        30, (i) => '数据行${i.toString().padLeft(2, '0')}内容填充字内容填充字内容填充字');
    final blocks = [TextBlock(rows.join('\n'), headerContext: '姓名,年龄,城市')];
    final chunks = Chunker.chunk(blocks, DocFormat.csv);
    expect(chunks.length, greaterThan(1));
    for (final c in chunks) {
      expect(c.text, startsWith('姓名,年龄,城市\n'),
          reason: '每块都应以表头开头');
      expect(c.headerContext, '姓名,年龄,城市');
    }
  });
}
import 'dart:convert';
import 'dart:typed_data';

import 'package:rag_kb/rag/document_parser.dart';
import 'package:rag_kb/rag/models.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// DocumentParser 接缝测试：fixture 驱动（规格书 §5）。
/// 每种格式一份手写样本，期望值来自样本本身（独立真相源）。
void main() {
  Uint8List bytes(String s) => Uint8List.fromList(utf8.encode(s));

  group('Markdown 按标题结构解析', () {
    test('内容块携带所属标题层级路径', () {
      const md = '# 安装指南\n\n本工具用于知识库问答。\n\n'
          '## 环境要求\n\n需要 Flutter SDK 3.50。\n\n'
          '## 安装步骤\n\n运行 flutter pub get。\n\n'
          '# 常见问题\n\n模型加载失败时检查内存。';
      final blocks = DocumentParser.parse(bytes(md), DocFormat.md);

      expect(blocks.length, 4);
      expect(blocks[0].headingPath, '安装指南');
      expect(blocks[0].text, contains('知识库问答'));
      expect(blocks[1].headingPath, '安装指南 > 环境要求');
      expect(blocks[1].text, contains('Flutter SDK 3.50'));
      expect(blocks[2].headingPath, '安装指南 > 安装步骤');
      expect(blocks[3].headingPath, '常见问题',
          reason: '一级标题应重置层级，不继承前面的路径');
    });

    test('标题前的序言内容不带标题路径', () {
      const md = '这是序言。\n\n# 第一章\n\n正文内容。';
      final blocks = DocumentParser.parse(bytes(md), DocFormat.md);
      expect(blocks.length, 2);
      expect(blocks[0].headingPath, isNull);
      expect(blocks[0].text, contains('序言'));
      expect(blocks[1].headingPath, '第一章');
    });
  });

  group('CSV 按行组解析并保留表头', () {
    test('每个行组块都携带表头上下文', () {
      const csv = '姓名,年龄,城市\n张三,30,北京\n李四,25,上海';
      final blocks = DocumentParser.parse(bytes(csv), DocFormat.csv);
      expect(blocks.length, 1);
      expect(blocks[0].headerContext, '姓名,年龄,城市');
      expect(blocks[0].text, '张三,30,北京\n李四,25,上海');
    });

    test('超过行组上限时拆成多块，每块都带同一表头', () {
      final rows = [for (var i = 0; i < 45; i++) '用户$i,${20 + i},城市$i'];
      final csv = '姓名,年龄,城市\n${rows.join('\n')}';
      final blocks = DocumentParser.parse(bytes(csv), DocFormat.csv);
      expect(blocks.length, 3, reason: '45 行按每组 20 行 → 20+20+5');
      expect(blocks[0].text.split('\n').length, 20);
      expect(blocks[2].text.split('\n').length, 5);
      for (final b in blocks) {
        expect(b.headerContext, '姓名,年龄,城市');
      }
      expect(blocks[0].text, startsWith('用户0,'));
      expect(blocks[2].text, startsWith('用户40,'));
    });
  });

  group('DOCX 提取正文段落', () {
    test('每个段落一个块，保留中文原文', () {
      final bytes = buildDocx([
        '长城是中国古代的军事防御工程。',
        '它横跨中国北方多个省份，总长度超过两万公里。',
      ]);
      final blocks = DocumentParser.parse(bytes, DocFormat.docx);
      expect(blocks.length, 2);
      expect(blocks[0].text, '长城是中国古代的军事防御工程。');
      expect(blocks[1].text, contains('两万公里'));
    });

    test('空段落不产生块', () {
      final bytes = buildDocx(['第一段。', '', '第二段。']);
      final blocks = DocumentParser.parse(bytes, DocFormat.docx);
      expect(blocks.length, 2);
      expect(blocks[0].text, '第一段。');
      expect(blocks[1].text, '第二段。');
    });
  });

  group('PDF 提取文字层文本', () {
    test('提取出页面文字内容', () {
      final bytes = buildPdf([
        'Great Wall of China',
        'Total length over 21000 km',
      ]);
      final blocks = DocumentParser.parse(bytes, DocFormat.pdf);
      expect(blocks, isNotEmpty);
      final all = blocks.map((b) => b.text).join('\n');
      expect(all, contains('Great Wall of China'));
      expect(all, contains('Total length over 21000 km'));
    });

    test('损坏的 PDF 报明确错误，不静默跳过（US-3）', () {
      final junk = Uint8List.fromList([0x25, 0x50, 0x44, 0x46, 1, 2, 3]);
      expect(
        () => DocumentParser.parse(junk, DocFormat.pdf),
        throwsA(isA<FormatException>().having(
            (e) => e.message, 'message', contains('无法读取 PDF'))),
      );
    });

    test('无文字层的 PDF（扫描件）提示需要文字层（US-3）', () {
      final scanned = buildPdf([]); // 空内容流 = 无文字
      expect(
        () => DocumentParser.parse(scanned, DocFormat.pdf),
        throwsA(isA<FormatException>().having(
            (e) => e.message, 'message', contains('文字层'))),
      );
    });
  });
}
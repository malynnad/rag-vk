import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';
import 'package:xml/xml.dart';

import 'models.dart';

/// 文档解析接缝：bytes + 格式 → TextBlock 列表（纯函数）。
/// 每种格式一个策略；扫描件/加密 PDF 抛出明确错误（US-3）。
class DocumentParser {
  const DocumentParser._();

  static DocFormat formatFromFileName(String fileName) {
    final ext = fileName.split('.').last.toLowerCase();
    return switch (ext) {
      'txt' => DocFormat.txt,
      'md' || 'markdown' => DocFormat.md,
      'csv' => DocFormat.csv,
      'pdf' => DocFormat.pdf,
      'docx' => DocFormat.docx,
      _ => throw UnsupportedError('不支持的格式: .$ext（支持 txt/md/csv/pdf/docx）'),
    };
  }

  static List<TextBlock> parse(Uint8List bytes, DocFormat format) {
    return switch (format) {
      DocFormat.txt => _parseTxt(bytes),
      DocFormat.md => _parseMd(bytes),
      DocFormat.csv => _parseCsv(bytes),
      DocFormat.docx => _parseDocx(bytes),
      DocFormat.pdf => _parsePdf(bytes),
    };
  }

  static const _emptyDocError = FormatException('文档为空，没有可摄取的文字内容');

  /// TXT：按空行分段；无空行则整篇一块。
  static List<TextBlock> _parseTxt(Uint8List bytes) {
    final text = utf8.decode(bytes, allowMalformed: true).trim();
    if (text.isEmpty) throw _emptyDocError;
    final paragraphs = text
        .split(RegExp(r'\n\s*\n'))
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toList();
    return [for (final p in paragraphs) TextBlock(p)];
  }

  /// MD：按标题切节，每节一块并携带标题层级路径（规格书：MD 按标题结构切）。
  /// 一级标题重置层级；标题前的序言 headingPath 为 null。
  static List<TextBlock> _parseMd(Uint8List bytes) {
    final text = utf8.decode(bytes, allowMalformed: true).trim();
    if (text.isEmpty) throw _emptyDocError;
    final headingRe = RegExp(r'^(#{1,6})\s+(.+?)\s*$');
    final blocks = <TextBlock>[];
    final stack = <String>[];
    final buf = StringBuffer();
    String? currentPath;

    void flush() {
      final content = buf.toString().trim();
      if (content.isNotEmpty) {
        blocks.add(TextBlock(content, headingPath: currentPath));
      }
      buf.clear();
    }

    for (final line in const LineSplitter().convert(text)) {
      final m = headingRe.firstMatch(line);
      if (m != null) {
        flush();
        final level = m.group(1)!.length;
        if (stack.length >= level) stack.removeRange(level - 1, stack.length);
        stack.add(m.group(2)!);
        currentPath = stack.join(' > ');
      } else {
        buf.writeln(line);
      }
    }
    flush();
    if (blocks.isEmpty) throw _emptyDocError;
    return blocks;
  }

  /// 每个行组块最多多少数据行（表头另计）。
  static const _csvRowsPerBlock = 20;

  /// CSV：首行为表头，数据行按行组切块，每块携带表头上下文
  /// （规格书：CSV 按行组切并保留表头上下文）。
  static List<TextBlock> _parseCsv(Uint8List bytes) {
    final text = utf8.decode(bytes, allowMalformed: true).trim();
    if (text.isEmpty) throw _emptyDocError;
    final lines = const LineSplitter()
        .convert(text)
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    if (lines.length < 2) {
      throw const FormatException('CSV 只有表头，没有数据行');
    }
    final header = lines.first;
    final rows = lines.sublist(1);
    final blocks = <TextBlock>[];
    for (var i = 0; i < rows.length; i += _csvRowsPerBlock) {
      final end = (i + _csvRowsPerBlock).clamp(0, rows.length);
      blocks.add(TextBlock(
        rows.sublist(i, end).join('\n'),
        headerContext: header,
      ));
    }
    return blocks;
  }

  /// DOCX：ZIP 解包 → word/document.xml → 按 `w:p` 段落提取文字。
  /// 一个段落的多个 `w:t` run 拼接；空段落跳过。
  static List<TextBlock> _parseDocx(Uint8List bytes) {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const FormatException('无法读取 DOCX（文件损坏或不是 ZIP 格式）');
    }
    final entry = archive.files
        .where((f) => f.name == 'word/document.xml')
        .firstOrNull;
    if (entry == null) {
      throw const FormatException('DOCX 缺少 word/document.xml，无法解析');
    }
    final xmlStr = utf8.decode(entry.content as List<int>, allowMalformed: true);
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(xmlStr);
    } catch (_) {
      throw const FormatException('DOCX 正文 XML 损坏，无法解析');
    }
    final blocks = <TextBlock>[];
    for (final p in doc.findAllElements('w:p')) {
      final text =
          p.findAllElements('w:t').map((t) => t.innerText).join().trim();
      if (text.isNotEmpty) blocks.add(TextBlock(text));
    }
    if (blocks.isEmpty) throw _emptyDocError;
    return blocks;
  }

  /// PDF：仅支持文字层 PDF（规格书：不做 OCR）。逐页提取文字，按空行分段。
  /// 扫描件（无文字层）/加密/损坏给出明确错误（US-3）。
  static List<TextBlock> _parsePdf(Uint8List bytes) {
    final PdfDocument doc;
    try {
      doc = PdfDocument(inputBytes: bytes);
    } catch (_) {
      throw const FormatException('无法读取 PDF：文件可能损坏、已加密或格式不支持');
    }
    try {
      final extractor = PdfTextExtractor(doc);
      final blocks = <TextBlock>[];
      for (var i = 0; i < doc.pages.count; i++) {
        final pageText =
            extractor.extractText(startPageIndex: i, endPageIndex: i).trim();
        if (pageText.isEmpty) continue;
        for (final para in pageText.split(RegExp(r'\n\s*\n'))) {
          final t = para.trim();
          if (t.isNotEmpty) blocks.add(TextBlock(t));
        }
      }
      if (blocks.isEmpty) {
        throw const FormatException('该 PDF 没有文字层（可能是扫描件），需要文字层 PDF');
      }
      return blocks;
    } finally {
      doc.dispose();
    }
  }
}
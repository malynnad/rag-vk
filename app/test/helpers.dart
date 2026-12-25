import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:rag_kb/rag/vector_store.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 测试专用：ffi 内存 SQLite（宿主机可跑，无需真机）。
/// 生产代码不依赖 sqflite_common_ffi（dev dependency）。
/// [inIsolate]=false 用同 isolate 同步工厂：widget 测试跑在 fake-async 沙箱里，
/// 跨 isolate 的端口消息永远送不到，必须用 databaseFactoryFfiNoIsolate。
Future<VectorStore> openTestStore({bool inIsolate = true}) async {
  final factory = inIsolate ? databaseFactoryFfi : databaseFactoryFfiNoIsolate;
  final db = await factory.openDatabase(inMemoryDatabasePath);
  return VectorStore.fromDatabase(db);
}

/// 测试 fixture：手工构造一个最小可用的 DOCX（ZIP + word/document.xml）。
/// 每个字符串是一个段落；独立真相源，不依赖被测解析代码。
Uint8List buildDocx(List<String> paragraphs) {
  final body = paragraphs
      .map((p) => '<w:p><w:r><w:t xml:space="preserve">$p</w:t></w:r></w:p>')
      .join();
  final documentXml = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
      '<w:body>$body</w:body></w:document>';
  final contentTypes = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
      '<Default Extension="xml" ContentType="application/xml"/>'
      '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
      '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
      '</Types>';
  final archive = Archive();
  void add(String name, String content) {
    final bytes = utf8.encode(content);
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  add('[Content_Types].xml', contentTypes);
  add('word/document.xml', documentXml);
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

/// 测试 fixture：手工构造一个带文字层的最小 PDF（标准 Helvetica，ASCII）。
/// 正确计算 xref 偏移，独立于被测解析库。中文 PDF 由真机冒烟用真实文档覆盖。
Uint8List buildPdf(List<String> lines) {
  String esc(String s) => s
      .replaceAll(r'\', r'\\')
      .replaceAll('(', r'\(')
      .replaceAll(')', r'\)');
  final content = StringBuffer();
  content.write('BT\n/F1 18 Tf\n72 720 Td\n');
  for (var i = 0; i < lines.length; i++) {
    if (i > 0) content.write('0 -24 Td\n');
    content.write('(${esc(lines[i])}) Tj\n');
  }
  content.write('ET');
  final stream = content.toString();
  final streamLen = latin1.encode(stream).length;

  final objects = <String>[
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] '
        '/Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>',
    '<< /Length $streamLen >>\nstream\n$stream\nendstream',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
  ];

  final buf = BytesBuilder();
  void write(String s) => buf.add(latin1.encode(s));
  write('%PDF-1.4\n');
  final offsets = <int>[];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(buf.length);
    write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final xrefPos = buf.length;
  write('xref\n0 ${objects.length + 1}\n');
  write('0000000000 65535 f \n');
  for (final off in offsets) {
    write('${off.toString().padLeft(10, '0')} 00000 n \n');
  }
  write('trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\n'
      'startxref\n$xrefPos\n%%EOF');
  return buf.toBytes();
}
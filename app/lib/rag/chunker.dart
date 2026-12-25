import 'models.dart';

/// 分块接缝：TextBlock → Chunk（纯函数，按格式策略）。
/// 参数初值来自规格书 §7：300–500 中文字符/块，重叠约 50 字。
class Chunker {
  const Chunker._();

  static const int maxChars = 450;
  static const int minChars = 300;
  static const int overlapChars = 50;

  /// 句末标点：中文句号/叹号/问号（规格书：中文分块边界）。
  static final _sentenceEnd = RegExp(r'[。！？]');

  static List<Chunk> chunk(List<TextBlock> blocks, DocFormat format) {
    final chunks = <Chunk>[];
    for (final block in blocks) {
      // 标题路径/表头并入块文本，让结构上下文参与嵌入与检索
      final prefix = _contextPrefix(block);
      for (final piece in _splitText(block.text)) {
        chunks.add(Chunk(
          text: prefix.isEmpty ? piece : '$prefix\n$piece',
          index: chunks.length,
          headingPath: block.headingPath,
          headerContext: block.headerContext,
        ));
      }
    }
    return chunks;
  }

  static String _contextPrefix(TextBlock block) {
    return [
      if (block.headingPath != null) block.headingPath!,
      if (block.headerContext != null) block.headerContext!,
    ].join('\n');
  }

  /// plain text 策略：短文本整块；长文本滑窗 + 句子边界优先。
  static List<String> _splitText(String text) {
    if (text.length <= maxChars) return [text];
    final pieces = <String>[];
    var start = 0;
    while (start < text.length) {
      var end = (start + maxChars).clamp(0, text.length);
      if (end < text.length) {
        // 窗口内最后一个句末标点；块长仍须 ≥ minChars，否则退回定长切分
        final window = text.substring(start, end);
        final matches = _sentenceEnd.allMatches(window).toList();
        if (matches.isNotEmpty) {
          final boundary = matches.last.end; // 标点之后断开
          if (boundary >= minChars) end = start + boundary;
        }
      }
      pieces.add(text.substring(start, end));
      if (end == text.length) break;
      start = end - overlapChars;
    }
    return pieces;
  }
}
import 'dart:async';
import 'dart:io';

/// 本地模型文件 HTTP 服务（测试用）：支持 Range/206、重定向、503/404、
/// 首次连接中途断开（模拟断网，保留已下部分），并记录收到的请求。
class ModelHttpTestServer {
  ModelHttpTestServer(
    this.bytes, {
    this.failFirst = 0,
    this.failStatus = 503,
    this.dropFirstAtBytes,
    this.ignoreRange = false,
    this.redirectFromStart = false,
  });

  final List<int> bytes;
  int failFirst;
  final int failStatus;

  /// 仅首次请求：声明完整 Content-Length 但写到该字节数后强行断连。
  final int? dropFirstAtBytes;

  /// 忽略 Range，永远回 200 全量。
  final bool ignoreRange;

  /// `/start` 302 到 `/cdn/model.gguf`（验证重定向仍带 Range）。
  final bool redirectFromStart;

  late HttpServer _server;
  final List<String> paths = [];
  final List<String?> ranges = [];
  int requestCount = 0;

  String url([String path = '/model.gguf']) =>
      'http://127.0.0.1:${_server.port}$path';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_handle);
  }

  Future<void> close() => _server.close(force: true);

  Future<void> _handle(HttpRequest req) async {
    requestCount++;
    paths.add(req.uri.path);
    final range = req.headers.value(HttpHeaders.rangeHeader);
    ranges.add(range);

    if (redirectFromStart && req.uri.path == '/start') {
      req.response.statusCode = HttpStatus.found;
      req.response.headers.set(HttpHeaders.locationHeader, '/cdn/model.gguf');
      req.response.contentLength = 0;
      await req.response.close();
      return;
    }
    if (failFirst > 0) {
      failFirst--;
      req.response.statusCode = failStatus;
      req.response.contentLength = 0;
      await req.response.close();
      return;
    }
    if (dropFirstAtBytes != null && requestCount == 1) {
      await _drop(req, dropFirstAtBytes!);
      return;
    }

    var start = 0;
    final effectiveRange = ignoreRange ? null : range;
    if (effectiveRange != null) {
      final m = RegExp(r'^bytes=(\d+)-$').firstMatch(effectiveRange.trim());
      if (m == null) {
        req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        req.response.contentLength = 0;
        await req.response.close();
        return;
      }
      start = int.parse(m.group(1)!);
      if (start >= bytes.length) {
        req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes */${bytes.length}',
        );
        req.response.contentLength = 0;
        await req.response.close();
        return;
      }
    }

    if (start > 0) {
      req.response.statusCode = HttpStatus.partialContent;
      req.response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-${bytes.length - 1}/${bytes.length}',
      );
      req.response.contentLength = bytes.length - start;
      req.response.add(bytes.sublist(start));
    } else {
      req.response.statusCode = HttpStatus.ok;
      req.response.contentLength = bytes.length;
      req.response.add(bytes);
    }
    await req.response.close();
  }

  Future<void> _drop(HttpRequest req, int cut) async {
    final resp = req.response;
    resp.statusCode = HttpStatus.ok;
    resp.headers.contentType = ContentType.binary;
    resp.contentLength = bytes.length;
    final socket = await resp.detachSocket(writeHeaders: true);
    socket.add(bytes.sublist(0, cut));
    await socket.flush();
    socket.destroy();
  }
}

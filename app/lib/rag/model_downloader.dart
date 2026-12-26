import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';

/// 模型下载异常：message 面向用户，可直接显示在提示条 / 弹窗。
class ModelDownloadException implements Exception {
  const ModelDownloadException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 模型文件下载器：HTTP Range 断点续传 + 完整 SHA-256 校验。
///
/// - 未完成内容写在 `<destPath>.part`；中断 / 失败 / App 被杀后保留，
///   下次自动带 `Range: bytes=<已下字节>-` 续传。服务器忽略 Range 返回 200
///   时自动丢弃旧 `.part` 从头下载。
/// - 完成后以流式方式校验整文件 SHA-256（不会整文件读进内存），通过才改名
///   为 `<destPath>`；不符则删除 `.part` 并拒绝入库。
/// - 网络异常、超时、HTTP 408/429/5xx 做有限次自动重试（指数退避）；
///   其它 4xx、大小不符、哈希不符不自动重试。
/// - 若 `<destPath>` 已存在且哈希通过，直接成功且不发网络请求。
class ModelDownloader {
  ModelDownloader({
    HttpClient Function()? clientFactory,
    this.maxAttempts = 4,
    this.retryDelay = const Duration(seconds: 1),
    this.idleTimeout = const Duration(seconds: 30),
    this.maxRedirects = 5,
  }) : _clientFactory = clientFactory ?? HttpClient.new;

  final HttpClient Function() _clientFactory;

  /// 最多尝试次数（含首次）。
  final int maxAttempts;

  /// 首次重试等待；之后按 2 倍递增。
  final Duration retryDelay;

  /// 连接 / 单次读取无数据的空闲超时。
  final Duration idleTimeout;

  final int maxRedirects;

  /// 下载并校验文件。成功返回时 `<destPath>` 已存在且 SHA-256 已验证。
  Future<void> download({
    required String url,
    required String destPath,
    required String expectedSha256,
    int? expectedSize,
    void Function(int done, int total)? onProgress,
    void Function()? onVerifying,
    void Function(int attempt, String reason)? onRetry,
  }) async {
    final expected = expectedSha256.trim().toLowerCase();
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(expected)) {
      throw const ModelDownloadException('缺少有效的 SHA-256 校验值，无法下载');
    }
    final hasExpectedSize = expectedSize != null && expectedSize > 0;
    final dest = File(destPath);

    if (dest.existsSync()) {
      onVerifying?.call();
      if (await _matches(dest, expected, expectedSize)) {
        onProgress?.call(dest.lengthSync(), dest.lengthSync());
        return;
      }
      throw ModelDownloadException(
        '本机已有同名模型文件 ${dest.uri.pathSegments.last}，但 SHA-256 校验不通过；'
        '请先删除该文件后重试',
      );
    }

    await Directory(destPath).parent.create(recursive: true);
    final part = File('$destPath.part');

    var completed = false;
    Object? lastError;
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        final done = await _fetchOnce(
          url: url,
          part: part,
          expectedSize: hasExpectedSize ? expectedSize : null,
          onProgress: onProgress,
        );
        if (done) {
          completed = true;
          break;
        }
        lastError = const HttpException('连接提前结束，文件未下载完整');
      } on _FatalDownloadError catch (e) {
        throw ModelDownloadException(e.message);
      } catch (e) {
        lastError = e;
      }
      if (attempt < maxAttempts) {
        onRetry?.call(attempt, _shortReason(lastError));
        final delay = retryDelay * (1 << (attempt - 1));
        if (delay.inMilliseconds > 0) {
          await Future<void>.delayed(delay);
        }
      }
    }

    if (!completed) {
      final kept = part.existsSync() ? part.lengthSync() : 0;
      final pct = hasExpectedSize
          ? '（${((kept / expectedSize) * 100).clamp(0, 100).toStringAsFixed(1)}%）'
          : '';
      throw ModelDownloadException(
        '下载未完成：${_shortReason(lastError)}'
        '${kept > 0 ? '；已保留 $kept 字节$pct，重试会从断点继续' : ''}',
      );
    }

    final partSize = part.existsSync() ? part.lengthSync() : 0;
    if (hasExpectedSize && partSize != expectedSize) {
      if (partSize > expectedSize) await _deleteQuietly(part);
      throw ModelDownloadException(
        '下载文件大小不符（期望 $expectedSize 字节，实际 $partSize 字节）',
      );
    }

    onVerifying?.call();
    final actual = await sha256File(part.path);
    if (actual != expected) {
      await _deleteQuietly(part);
      throw ModelDownloadException(
        'SHA-256 校验失败：文件可能损坏或源已更新'
        '（期望 ${expected.substring(0, 12)}…，实际 ${actual.substring(0, 12)}…），'
        '已丢弃未完成文件并拒绝入库',
      );
    }

    if (dest.existsSync()) await dest.delete();
    await part.rename(destPath);
    onProgress?.call(partSize, expectedSize ?? partSize);
  }

  Future<bool> _matches(File file, String expectedSha, int? expectedSize) async {
    if (expectedSize != null &&
        expectedSize > 0 &&
        file.lengthSync() != expectedSize) {
      return false;
    }
    final actual = await sha256File(file.path);
    return actual == expectedSha;
  }

  /// 一次 HTTP 尝试：有 `.part` 就续传；返回是否已收满 expectedSize
  /// （expectedSize 未知时以响应正常结束视为完成）。
  Future<bool> _fetchOnce({
    required String url,
    required File part,
    required int? expectedSize,
    void Function(int done, int total)? onProgress,
  }) async {
    final client = _clientFactory()..connectionTimeout = idleTimeout;
    HttpClientResponse? resp;
    try {
      if (expectedSize != null &&
          part.existsSync() &&
          part.lengthSync() > expectedSize) {
        await _deleteQuietly(part);
      }
      var offset = part.existsSync() ? part.lengthSync() : 0;
      if (expectedSize != null && offset == expectedSize && offset > 0) {
        return true; // 上次已下完但未来得及校验/改名；直接进入校验。
      }

      resp = await _openWithRedirects(client, Uri.parse(url), offset);
      final status = resp.statusCode;
      var append = offset > 0;
      var total = expectedSize ?? -1;

      if (status == HttpStatus.partialContent) {
        final cr = resp.headers.value(HttpHeaders.contentRangeHeader) ?? '';
        final m = RegExp(
          r'^bytes\s+(\d+)-(\d+)/(\d+|\*)$',
        ).firstMatch(cr.trim());
        if (m == null) {
          await _discard(resp);
          await _deleteQuietly(part);
          throw const HttpException('响应缺少有效的 Content-Range，将从头重试');
        }
        final start = int.parse(m.group(1)!);
        final totalStr = m.group(3)!;
        if (start != offset) {
          await _discard(resp);
          await _deleteQuietly(part);
          throw HttpException('续传位置不一致（本地 $offset，服务器 $start），将从头重试');
        }
        if (totalStr != '*') {
          final serverTotal = int.parse(totalStr);
          if (expectedSize != null && serverTotal != expectedSize) {
            await _discard(resp);
            throw _FatalDownloadError(
              '源文件大小与目录不一致（期望 $expectedSize 字节，服务器 $serverTotal 字节），'
              '请核对候选目录后重试',
            );
          }
          total = serverTotal;
        }
      } else if (status == HttpStatus.ok) {
        final cl = resp.contentLength;
        if (expectedSize != null && cl > 0 && cl != expectedSize) {
          await _discard(resp);
          throw _FatalDownloadError(
            '源文件大小与目录不一致（期望 $expectedSize 字节，服务器返回 $cl 字节），'
            '请核对候选目录后重试',
          );
        }
        if (append) {
          // 服务器忽略 Range 返回完整内容：丢弃半截文件，从头写。
          append = false;
          offset = 0;
        }
        if (total <= 0 && cl > 0) total = cl;
      } else if (status == HttpStatus.requestedRangeNotSatisfiable) {
        await _discard(resp);
        if (expectedSize != null && offset == expectedSize && offset > 0) {
          return true;
        }
        await _deleteQuietly(part);
        throw const HttpException('续传范围无效（HTTP 416），将从头重试');
      } else if (status == 408 || status == 429 || status >= 500) {
        await _discard(resp);
        throw HttpException('服务器暂时不可用（HTTP $status）');
      } else {
        await _discard(resp);
        throw _FatalDownloadError('下载失败（HTTP $status）');
      }

      final sink = part.openWrite(
        mode: append ? FileMode.append : FileMode.write,
      );
      var received = offset;
      var overflowed = false;
      try {
        await for (final chunk in resp.timeout(idleTimeout)) {
          sink.add(chunk);
          received += chunk.length;
          if (expectedSize != null && received > expectedSize) {
            overflowed = true;
            throw _FatalDownloadError(
              '服务器返回的数据超出预期大小（$received > $expectedSize 字节）',
            );
          }
          onProgress?.call(received, total > 0 ? total : received);
        }
        await sink.flush();
      } finally {
        try {
          await sink.close();
        } catch (_) {
          // 流已断时 flush 可能报错；已写入的部分文件仍保留供续传。
        }
        if (overflowed) await _deleteQuietly(part);
      }

      if (expectedSize != null) {
        final have = part.existsSync() ? part.lengthSync() : 0;
        if (have != expectedSize) return false;
      }
      return true;
    } finally {
      client.close(force: true);
    }
  }

  Future<HttpClientResponse> _openWithRedirects(
    HttpClient client,
    Uri uri,
    int offset,
  ) async {
    var current = uri;
    for (var redirect = 0; ; redirect++) {
      final req = await client.getUrl(current);
      req.followRedirects = false;
      // 关闭压缩，保证 Range 字节与 Content-Length 可对齐。
      req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      if (offset > 0) {
        req.headers.set(HttpHeaders.rangeHeader, 'bytes=$offset-');
      }
      final resp = await req.close().timeout(idleTimeout);
      if (resp.isRedirect) {
        final loc = resp.headers.value(HttpHeaders.locationHeader);
        await _discard(resp);
        if (loc == null || loc.isEmpty) {
          throw const HttpException('重定向缺少 Location');
        }
        if (redirect >= maxRedirects) {
          throw const HttpException('重定向次数过多');
        }
        // 手动跟随：Dart 的自动重定向对 Range 头的保留不可依赖。
        current = current.resolve(loc);
        continue;
      }
      return resp;
    }
  }

  Future<void> _discard(HttpClientResponse resp) async {
    try {
      await resp.drain<void>();
    } catch (_) {
      // 丢弃错误响应体时忽略读取错误。
    }
  }

  static Future<void> _deleteQuietly(File f) async {
    try {
      if (f.existsSync()) await f.delete();
    } catch (_) {
      // 清理失败不掩盖主错误。
    }
  }

  static String _shortReason(Object? e) {
    if (e == null) return '未知错误';
    final s = switch (e) {
      TimeoutException() => '网络超时',
      SocketException() => '网络连接失败',
      HttpException() => e.message,
      _ => e.toString(),
    };
    final oneLine = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    return oneLine.length <= 120 ? oneLine : '${oneLine.substring(0, 120)}…';
  }
}

/// 流式计算文件 SHA-256（十六进制小写），5 GB 文件不会整块读入内存。
Future<String> sha256File(String path) async {
  final digest = await sha256.bind(File(path).openRead()).first;
  return digest.toString();
}

class _FatalDownloadError implements Exception {
  const _FatalDownloadError(this.message);

  final String message;
}

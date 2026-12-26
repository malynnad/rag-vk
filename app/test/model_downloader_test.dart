import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rag_kb/rag/model_downloader.dart';

import 'fakes/model_http_server.dart';

void main() {
  final bytes = List<int>.generate(220 * 1024 + 17, (i) => (i * 31 + 7) % 251);
  final digest = sha256.convert(bytes).toString();
  const cut = 90 * 1024;

  late Directory dir;
  late ModelHttpTestServer server;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('model_dl_test');
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  String destPath([String name = 'model.gguf']) => '${dir.path}/$name';

  test('sha256File 流式计算与 crypto.convert 一致', () async {
    final f = File(destPath())..writeAsBytesSync(bytes);
    expect(await sha256File(f.path), digest);
  });

  test('全新下载：进度到 100%，校验通过落盘，清除 .part', () async {
    server = ModelHttpTestServer(bytes);
    await server.start();
    addTearDown(server.close);
    final progress = <(int, int)>[];

    await ModelDownloader(retryDelay: Duration.zero).download(
      url: server.url(),
      destPath: destPath(),
      expectedSha256: digest,
      expectedSize: bytes.length,
      onProgress: (done, total) => progress.add((done, total)),
    );

    expect(File(destPath()).readAsBytesSync(), bytes);
    expect(File('${destPath()}.part').existsSync(), isFalse);
    expect(progress.last, (bytes.length, bytes.length));
    expect(progress.every((p) => p.$2 == bytes.length), isTrue);
    expect(server.requestCount, 1);
    expect(server.ranges, [null]);
  });

  test('已有 .part 时带 Range 续传：只收剩余字节，合并后校验通过', () async {
    server = ModelHttpTestServer(bytes);
    await server.start();
    addTearDown(server.close);
    File('${destPath()}.part').writeAsBytesSync(bytes.sublist(0, cut));
    final progress = <(int, int)>[];

    await ModelDownloader(retryDelay: Duration.zero).download(
      url: server.url(),
      destPath: destPath(),
      expectedSha256: digest,
      expectedSize: bytes.length,
      onProgress: (done, total) => progress.add((done, total)),
    );

    expect(server.ranges, ['bytes=$cut-']);
    expect(File(destPath()).readAsBytesSync(), bytes);
    expect(File('${destPath()}.part').existsSync(), isFalse);
    expect(progress.first.$1, greaterThan(cut));
    expect(progress.last, (bytes.length, bytes.length));
  });

  test('下载中途断线：同一次调用内自动重试并从断点续传', () async {
    server = ModelHttpTestServer(bytes, dropFirstAtBytes: cut);
    await server.start();
    addTearDown(server.close);

    await ModelDownloader(
      maxAttempts: 3,
      retryDelay: Duration.zero,
    ).download(
      url: server.url(),
      destPath: destPath(),
      expectedSha256: digest,
      expectedSize: bytes.length,
    );

    expect(File(destPath()).readAsBytesSync(), bytes);
    expect(server.requestCount, 2);
    expect(server.ranges.first, isNull);
    expect(server.ranges[1], matches(RegExp(r'^bytes=\d+-$')));
    final resumedAt = int.parse(
      RegExp(r'^bytes=(\d+)-$').firstMatch(server.ranges[1]!)!.group(1)!,
    );
    expect(resumedAt, greaterThan(0));
    expect(resumedAt, lessThan(bytes.length));
  });

  test('跨调用续传（模拟 App 被杀后重试）：失败保留 .part，第二次接着下', () async {
    final dropServer = ModelHttpTestServer(bytes, dropFirstAtBytes: cut);
    await dropServer.start();
    addTearDown(dropServer.close);

    await expectLater(
      ModelDownloader(maxAttempts: 1).download(
        url: dropServer.url(),
        destPath: destPath(),
        expectedSha256: digest,
        expectedSize: bytes.length,
      ),
      throwsA(
        isA<ModelDownloadException>().having(
          (e) => e.message,
          'message',
          allOf(contains('已保留'), contains('断点继续')),
        ),
      ),
    );
    final part = File('${destPath()}.part');
    expect(part.existsSync(), isTrue);
    expect(File(destPath()).existsSync(), isFalse);
    final kept = part.lengthSync();
    expect(kept, greaterThan(0));
    expect(kept, lessThan(bytes.length));

    // 第二次（新下载器实例）直接续传。
    server = ModelHttpTestServer(bytes);
    await server.start();
    addTearDown(server.close);
    await ModelDownloader(retryDelay: Duration.zero).download(
      url: server.url(),
      destPath: destPath(),
      expectedSha256: digest,
      expectedSize: bytes.length,
    );
    expect(server.ranges, ['bytes=$kept-']);
    expect(File(destPath()).readAsBytesSync(), bytes);
    expect(part.existsSync(), isFalse);
  });

  test('302 重定向到 CDN：Range 头保留，续传仍生效', () async {
    server = ModelHttpTestServer(bytes, redirectFromStart: true);
    await server.start();
    addTearDown(server.close);
    File('${destPath()}.part').writeAsBytesSync(bytes.sublist(0, cut));

    await ModelDownloader(retryDelay: Duration.zero).download(
      url: server.url('/start'),
      destPath: destPath(),
      expectedSha256: digest,
      expectedSize: bytes.length,
    );

    expect(server.paths, ['/start', '/cdn/model.gguf']);
    expect(server.ranges, ['bytes=$cut-', 'bytes=$cut-']);
    expect(File(destPath()).readAsBytesSync(), bytes);
  });

  test('服务器忽略 Range 返回 200：丢弃旧残留从头下载，不重复追加', () async {
    server = ModelHttpTestServer(bytes, ignoreRange: true);
    await server.start();
    addTearDown(server.close);
    // 本地残留（半截）与完整文件不同；若不截断就会前后拼接。
    File('${destPath()}.part').writeAsBytesSync(bytes.sublist(0, 4096));

    await ModelDownloader(retryDelay: Duration.zero).download(
      url: server.url(),
      destPath: destPath(),
      expectedSha256: digest,
      expectedSize: bytes.length,
    );

    expect(File(destPath()).readAsBytesSync(), bytes);
    expect(File(destPath()).lengthSync(), bytes.length);
  });

  test('SHA-256 不符：拒绝入库、删除 .part，不自动重试', () async {
    server = ModelHttpTestServer(bytes);
    await server.start();
    addTearDown(server.close);
    final wrongDigest = sha256.convert(List<int>.filled(bytes.length, 1)).toString();

    await expectLater(
      ModelDownloader(maxAttempts: 3, retryDelay: Duration.zero).download(
        url: server.url(),
        destPath: destPath(),
        expectedSha256: wrongDigest,
        expectedSize: bytes.length,
      ),
      throwsA(
        isA<ModelDownloadException>().having(
          (e) => e.message,
          'message',
          contains('SHA-256 校验失败'),
        ),
      ),
    );

    expect(server.requestCount, 1, reason: '哈希不符不应自动重下');
    expect(File(destPath()).existsSync(), isFalse);
    expect(File('${destPath()}.part').existsSync(), isFalse);
  });

  test('目标文件已存在且哈希通过：不发请求直接成功', () async {
    server = ModelHttpTestServer(bytes);
    await server.start();
    addTearDown(server.close);
    File(destPath()).writeAsBytesSync(bytes);

    await ModelDownloader(retryDelay: Duration.zero).download(
      url: server.url(),
      destPath: destPath(),
      expectedSha256: digest,
      expectedSize: bytes.length,
    );

    expect(server.requestCount, 0);
    expect(File(destPath()).readAsBytesSync(), bytes);
  });

  test('目标文件已存在但哈希不符：报错且不覆盖原文件、不发请求', () async {
    server = ModelHttpTestServer(bytes);
    await server.start();
    addTearDown(server.close);
    final wrong = List<int>.filled(bytes.length, 3);
    File(destPath()).writeAsBytesSync(wrong);

    await expectLater(
      ModelDownloader(retryDelay: Duration.zero).download(
        url: server.url(),
        destPath: destPath(),
        expectedSha256: digest,
        expectedSize: bytes.length,
      ),
      throwsA(
        isA<ModelDownloadException>().having(
          (e) => e.message,
          'message',
          contains('本机已有同名模型文件'),
        ),
      ),
    );

    expect(server.requestCount, 0);
    expect(File(destPath()).readAsBytesSync(), wrong);
  });

  test('HTTP 404 不重试，直接报错', () async {
    server = ModelHttpTestServer(bytes, failFirst: 1, failStatus: 404);
    await server.start();
    addTearDown(server.close);

    await expectLater(
      ModelDownloader(maxAttempts: 3, retryDelay: Duration.zero).download(
        url: server.url(),
        destPath: destPath(),
        expectedSha256: digest,
        expectedSize: bytes.length,
      ),
      throwsA(
        isA<ModelDownloadException>().having(
          (e) => e.message,
          'message',
          contains('HTTP 404'),
        ),
      ),
    );
    expect(server.requestCount, 1);
  });

  test('503 短暂故障：自动重试后成功', () async {
    server = ModelHttpTestServer(bytes, failFirst: 1, failStatus: 503);
    await server.start();
    addTearDown(server.close);

    await ModelDownloader(maxAttempts: 3, retryDelay: Duration.zero).download(
      url: server.url(),
      destPath: destPath(),
      expectedSha256: digest,
      expectedSize: bytes.length,
    );

    expect(server.requestCount, 2);
    expect(File(destPath()).readAsBytesSync(), bytes);
  });

  test('非法 SHA-256 校验值：拒绝开始下载', () async {
    server = ModelHttpTestServer(bytes);
    await server.start();
    addTearDown(server.close);
    await expectLater(
      ModelDownloader().download(
        url: server.url(),
        destPath: destPath(),
        expectedSha256: 'not-a-sha',
      ),
      throwsA(isA<ModelDownloadException>()),
    );
    expect(server.requestCount, 0);
  });
}

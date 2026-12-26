import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:rag_kb/app/app_state.dart';
import 'package:rag_kb/app/settings.dart';
import 'package:rag_kb/rag/model_catalog.dart';
import 'package:rag_kb/rag/model_downloader.dart';

import 'fakes/model_http_server.dart';

/// AppState 与下载器的接缝：校验通过才切换模型、失败不动设置与索引、进度复位。
void main() {
  final bytes = List<int>.generate(60 * 1024 + 3, (i) => (i * 17 + 3) % 239);
  final digest = sha256.convert(bytes).toString();

  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('dl_state_test');
  });

  tearDown(() async {
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  Future<(AppState, Directory, Directory)> buildState() async {
    final support = Directory(p.join(tmp.path, 'support'))..createSync();
    final models = Directory(p.join(tmp.path, 'models'))..createSync();
    final state = AppState();
    state.debugSupportDir = support.path;
    state.modelsDirPath = models.path;
    state.settings = AppSettings();
    state.debugDownloadRetryDelay = Duration.zero;
    return (state, support, models);
  }

  CatalogModel catalogItem(String url, {String? sha256, bool isChat = true}) {
    return CatalogModel(
      isChat: isChat,
      label: isChat ? '测试 9B' : '测试嵌入',
      url: url,
      sizeBytes: bytes.length,
      sha256: sha256 ?? digest,
      note: 'test',
    );
  }

  test('downloadModel：校验通过才写入模型目录、切换路径并持久化，进度复位', () async {
    final server = ModelHttpTestServer(bytes);
    await server.start();
    addTearDown(server.close);
    final (state, support, models) = await buildState();
    final item = catalogItem(server.url());
    state.debugDownloadCatalog = [item];
    final labels = <String?>[];
    state.addListener(() => labels.add(state.downloadLabel));

    await state.downloadModel(isChat: true, url: item.url);

    final dest = p.join(models.path, 'model.gguf');
    expect(File(dest).readAsBytesSync(), bytes);
    expect(File('$dest.part').existsSync(), isFalse);
    expect(state.settings.chatModelPath, dest);
    expect(
      state.modelFiles.any((f) => f.path == dest && f.size == bytes.length),
      isTrue,
    );
    expect((await AppSettings.load(support.path)).chatModelPath, dest);
    expect(state.downloadProgress, isNull);
    expect(state.downloadLabel, isNull);
    expect(state.downloadingUrl, isNull);
    expect(labels, contains('下载生成模型…'));
    expect(labels, contains('校验 SHA-256…'));
    expect(labels.last, isNull);
    expect(server.requestCount, 1);
  });

  test('downloadModel 嵌入模型：校验通过写入 embedModelPath', () async {
    final server = ModelHttpTestServer(bytes);
    await server.start();
    addTearDown(server.close);
    final (state, _, models) = await buildState();
    final item = catalogItem(server.url(), isChat: false);
    state.debugDownloadCatalog = [item];

    await state.downloadModel(isChat: false, url: item.url);

    final dest = p.join(models.path, 'model.gguf');
    expect(state.settings.embedModelPath, dest);
    expect(state.settings.chatModelPath, isNull);
    expect(File(dest).existsSync(), isTrue);
  });

  test('SHA-256 不符：抛错、不切换设置、不入模型列表', () async {
    final server = ModelHttpTestServer(bytes);
    await server.start();
    addTearDown(server.close);
    final (state, _, models) = await buildState();
    final wrongSha = sha256.convert(List<int>.filled(bytes.length, 9)).toString();
    final item = catalogItem(server.url(), sha256: wrongSha);
    state.debugDownloadCatalog = [item];

    await expectLater(
      state.downloadModel(isChat: true, url: item.url),
      throwsA(
        isA<ModelDownloadException>().having(
          (e) => e.message,
          'message',
          contains('SHA-256 校验失败'),
        ),
      ),
    );

    expect(state.settings.chatModelPath, isNull);
    expect(state.modelFiles, isEmpty);
    expect(File(p.join(models.path, 'model.gguf')).existsSync(), isFalse);
    expect(File(p.join(models.path, 'model.gguf.part')).existsSync(), isFalse);
    expect(state.downloadProgress, isNull);
    expect(state.downloadingUrl, isNull);
    expect(server.requestCount, 1);
  });

  test('断点提示：partialBytesFor 返回 .part 大小，无断点返回 0', () async {
    final (state, _, models) = await buildState();
    final url = 'https://example.test/foo/bar.gguf';
    expect(state.partialBytesFor(url), 0);
    File(p.join(models.path, 'bar.gguf.part')).writeAsBytesSync([1, 2, 3, 4, 5]);
    expect(state.partialBytesFor(url), 5);
  });

  test('下载进行中再次触发：拒绝并保持原下载状态', () async {
    final (state, _, _) = await buildState();
    state.downloadProgress = 0.3;
    state.downloadingUrl = 'https://example.test/a.gguf';
    await expectLater(
      state.downloadModel(isChat: true, url: 'https://example.test/a.gguf'),
      throwsA(
        isA<ModelDownloadException>().having(
          (e) => e.message,
          'message',
          contains('已有模型正在下载'),
        ),
      ),
    );
    expect(state.downloadProgress, 0.3);
  });

  test('目录外未知 URL：无校验值拒绝下载', () async {
    final (state, _, models) = await buildState();
    state.debugDownloadCatalog = [];
    await expectLater(
      state.downloadModel(isChat: true, url: 'https://example.test/unknown.gguf'),
      throwsA(
        isA<ModelDownloadException>().having(
          (e) => e.message,
          'message',
          contains('未知模型地址'),
        ),
      ),
    );
    expect(models.listSync(), isEmpty);
    expect(state.downloadProgress, isNull);
  });
}

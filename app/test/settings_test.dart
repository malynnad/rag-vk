import 'dart:convert';
import 'dart:io';

import 'package:rag_kb/app/settings.dart';
import 'package:test/test.dart';

/// v2 P2/P3/P4：settings.json 往返与旧格式向后兼容。
void main() {
  test('全部字段 JSON 往返保真', () async {
    final dir = await Directory.systemTemp.createTemp('rag_settings');
    addTearDown(() => dir.deleteSync(recursive: true));
    final s = AppSettings(
      refusalThreshold: 0.42,
      topK: 7,
      useGpu: true,
      confirmed: true,
      chatModelPath: '/m/chat.gguf',
      embedModelPath: '/m/embed.gguf',
      personaId: 'custom',
      customPersona: '像老师一样讲解，多打比喻',
      lastCategory: '历史',
    );
    await s.save(dir.path);

    final loaded = await AppSettings.load(dir.path);
    expect(loaded.refusalThreshold, 0.42);
    expect(loaded.topK, 7);
    expect(loaded.useGpu, isTrue);
    expect(loaded.confirmed, isTrue);
    expect(loaded.chatModelPath, '/m/chat.gguf');
    expect(loaded.embedModelPath, '/m/embed.gguf');
    expect(loaded.personaId, 'custom');
    expect(loaded.customPersona, '像老师一样讲解，多打比喻');
    expect(loaded.lastCategory, '历史');
    expect(loaded.backend, AppSettings.defaultBackend);
    expect(loaded.cloudBaseUrl, AppSettings.defaultCloudBaseUrl);
    expect(loaded.cloudModel, AppSettings.defaultCloudModel);
  });

  test('后端字段 JSON 往返保真，且 settings.json 不含 API Key', () async {
    final dir = await Directory.systemTemp.createTemp('rag_settings_cloud');
    addTearDown(() => dir.deleteSync(recursive: true));
    final s = AppSettings(
      backend: 'cloud',
      cloudBaseUrl: 'https://relay.example.com/',
      cloudModel: 'deepseek-v4-pro',
    );
    await s.save(dir.path);
    final raw = await File('${dir.path}/settings.json').readAsString();
    expect(raw, isNot(contains('apiKey')));
    expect(raw, isNot(contains('API Key')));
    final loaded = await AppSettings.load(dir.path);
    expect(loaded.backend, 'cloud');
    expect(loaded.cloudBaseUrl, 'https://relay.example.com/');
    expect(loaded.cloudModel, 'deepseek-v4-pro');
  });

  test('旧版 settings.json（无 v2 字段）向后兼容取默认', () async {
    final dir = await Directory.systemTemp.createTemp('rag_settings_old');
    addTearDown(() => dir.deleteSync(recursive: true));
    await File('${dir.path}/settings.json').writeAsString(
      jsonEncode({
        'refusalThreshold': 0.5,
        'topK': 3,
        'useGpu': false,
        'confirmed': true,
        'chatModelPath': '/m/c.gguf',
        'embedModelPath': '/m/e.gguf',
      }),
    );

    final loaded = await AppSettings.load(dir.path);
    expect(loaded.refusalThreshold, 0.5);
    expect(loaded.topK, 3);
    expect(loaded.confirmed, isTrue);
    expect(loaded.personaId, 'default');
    expect(loaded.customPersona, '');
    expect(loaded.lastCategory, '未分类');
    expect(loaded.skipModelSetup, isFalse);
    expect(loaded.useGpu, isFalse, reason: '旧设置里显式选过 CPU，升级后不覆盖用户选择');
    expect(loaded.backend, 'local');
    expect(loaded.cloudBaseUrl, AppSettings.defaultCloudBaseUrl);
    expect(loaded.cloudModel, AppSettings.defaultCloudModel);
  });

  test('损坏 JSON 与缺失文件都回退默认', () async {
    final dir = await Directory.systemTemp.createTemp('rag_settings_bad');
    addTearDown(() => dir.deleteSync(recursive: true));

    final missing = await AppSettings.load(dir.path);
    expect(missing.personaId, 'default');
    expect(missing.refusalThreshold, 0.3);
    expect(missing.useGpu, isTrue, reason: 'ADR-0005 修订：默认 Vulkan GPU');

    // 旧 settings.json 未写 useGpu 时也取新默认 GPU
    await File('${dir.path}/settings.json').writeAsString(jsonEncode({'topK': 4}));
    final noGpuKey = await AppSettings.load(dir.path);
    expect(noGpuKey.useGpu, isTrue);

    await File('${dir.path}/settings.json').writeAsString('{坏掉的');
    final broken = await AppSettings.load(dir.path);
    expect(broken.personaId, 'default');
    expect(broken.topK, 5);
    expect(broken.backend, 'local');
  });

  test('无效 backend 值回退 local，空 baseUrl/model 回退默认', () async {
    final dir = await Directory.systemTemp.createTemp('rag_settings_invalid');
    addTearDown(() => dir.deleteSync(recursive: true));
    await File('${dir.path}/settings.json').writeAsString(
      jsonEncode({
        'backend': 'unknown',
        'cloudBaseUrl': '  ',
        'cloudModel': '',
      }),
    );
    final loaded = await AppSettings.load(dir.path);
    expect(loaded.backend, 'local');
    expect(loaded.cloudBaseUrl, AppSettings.defaultCloudBaseUrl);
    expect(loaded.cloudModel, AppSettings.defaultCloudModel);
  });
}

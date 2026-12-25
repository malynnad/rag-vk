import 'dart:io';

import 'package:rag_kb/app/app_state.dart';
import 'package:rag_kb/app/backend_policy.dart';
import 'package:rag_kb/app/settings.dart';
import 'package:rag_kb/rag/cloud_gateway.dart';
import 'package:rag_kb/rag/secret_store.dart';
import 'package:test/test.dart';

/// US-18/19/20/23：后端配置持久化、安全存储、就绪与进入门控。
void main() {
  test('saveCloudConfig：key 只进 SecretStore，settings.json 无明文', () async {
    final dir = Directory.systemTemp.createTempSync('rag_backend_state');
    addTearDown(() => dir.deleteSync(recursive: true));
    final secrets = MemorySecretStore();
    final state = AppState()
      ..debugSupportDir = dir.path
      ..debugSecretStore = secrets;
    state.settings = AppSettings();

    await state.setBackend('cloud');
    await state.saveCloudConfig(
      baseUrl: ' https://relay.example.com/ ',
      model: ' deepseek-v4-pro ',
      apiKey: ' sk-secret-123 ',
    );

    expect(state.settings.backend, 'cloud');
    expect(state.settings.cloudBaseUrl, 'https://relay.example.com/');
    expect(state.settings.cloudModel, 'deepseek-v4-pro');
    expect(state.cloudApiKey, 'sk-secret-123');
    expect(state.cloudActive, isTrue);
    expect(secrets.snapshot[AppState.cloudApiKeyStorageKey], 'sk-secret-123');

    final raw = File('${dir.path}/settings.json').readAsStringSync();
    expect(raw, isNot(contains('sk-secret-123')), reason: '明文 key 不得落盘');
    expect(raw, contains('"backend":"cloud"'));

    final loaded = await AppSettings.load(dir.path);
    expect(loaded.backend, 'cloud');
    expect(loaded.cloudBaseUrl, 'https://relay.example.com/');
    expect(loaded.cloudModel, 'deepseek-v4-pro');

    // 清空 key：从安全存储删除，云端不再生效
    await state.setCloudKey('');
    expect(state.cloudApiKey, '');
    expect(secrets.snapshot.containsKey(AppState.cloudApiKeyStorageKey), isFalse);
    expect(state.cloudActive, isFalse);
  });

  test('安全存储写失败：显式报错，不降级明文写 settings.json', () async {
    final dir = Directory.systemTemp.createTempSync('rag_backend_secret_fail');
    addTearDown(() => dir.deleteSync(recursive: true));
    final state = AppState()
      ..debugSupportDir = dir.path
      ..debugSecretStore = _FailingSecretStore();
    state.settings = AppSettings();

    await expectLater(
      state.saveCloudConfig(
        baseUrl: 'https://api.deepseek.com',
        model: 'deepseek-flash',
        apiKey: 'sk-cannot-store',
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(state.cloudKeyError, contains('保存 API Key 失败'));
    expect(state.cloudApiKey, isEmpty, reason: '未成功写入安全存储不生效');
    final settingsFile = File('${dir.path}/settings.json');
    if (settingsFile.existsSync()) {
      expect(settingsFile.readAsStringSync(), isNot(contains('sk-cannot-store')));
    }
  });

  test('就绪与进入门控按后端：云端只需嵌入模型与 key', () async {
    final dir = Directory.systemTemp.createTempSync('rag_backend_ready');
    addTearDown(() => dir.deleteSync(recursive: true));
    final embed = File('${dir.path}/embed.gguf')..writeAsStringSync('x');
    final chat = File('${dir.path}/chat.gguf')..writeAsStringSync('x');
    final state = AppState()
      ..debugSupportDir = dir.path
      ..debugSecretStore = MemorySecretStore();
    state.settings = AppSettings(confirmed: false, embedModelPath: embed.path);

    expect(state.modelsReady, isFalse);
    expect(state.ready, isFalse, reason: '本地模式缺生成模型');
    expect(state.entered, isFalse);

    state.settings.backend = backendCloud;
    state.cloudApiKey = 'sk-test';
    expect(state.cloudActive, isTrue);
    expect(state.ready, isTrue, reason: '云端模式不要求本地生成模型');
    expect(state.entered, isFalse, reason: '尚未确认进入');

    await state.confirmModels();
    expect(state.entered, isTrue);

    // 云端无 key：回落本地；缺生成模型则未就绪
    state.cloudApiKey = '';
    expect(state.cloudActive, isFalse);
    expect(state.ready, isFalse);
    expect(state.entered, isFalse, reason: 'confirmModels 已清掉 skipModelSetup');

    state.settings.chatModelPath = chat.path;
    expect(state.ready, isTrue, reason: '补齐本地生成模型后回落本地可用');
    expect(state.entered, isTrue);
  });

  test('testCloudConnection：key 为空直接报人话，不走网络；可注入假实现', () async {
    final state = AppState()..debugSecretStore = MemorySecretStore();
    state.settings = AppSettings(backend: 'cloud', cloudBaseUrl: 'http://x');
    await expectLater(
      state.testCloudConnection(),
      throwsA(
        isA<CloudApiException>().having(
          (e) => e.message,
          'message',
          '请先填写 API Key',
        ),
      ),
    );

    String? seenBase;
    String? seenKey;
    state.debugCloudPing = ({
      String? baseUrl,
      String? apiKey,
      String? model,
    }) async {
      seenBase = baseUrl;
      seenKey = apiKey;
      return ['deepseek-flash'];
    };
    final models = await state.testCloudConnection(
      baseUrl: 'https://relay.example.com',
      apiKey: 'sk-typed',
    );
    expect(models, ['deepseek-flash']);
    expect(seenBase, 'https://relay.example.com');
    expect(seenKey, 'sk-typed');
  });
}

class _FailingSecretStore implements SecretStore {
  @override
  Future<String?> read(String key) async => null;

  @override
  Future<void> write(String key, String? value) async {
    throw const FileSystemException('Keystore unavailable');
  }
}

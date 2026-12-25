import 'package:rag_kb/app/backend_policy.dart';
import 'package:test/test.dart';

/// US-20 / US-23 / US-24：回落规则、就绪矩阵、上下文容量。
void main() {
  test('cloudActive 仅在选云端且 key 非空时为真', () {
    expect(cloudActiveFor(backend: backendLocal, apiKey: 'k'), isFalse);
    expect(cloudActiveFor(backend: backendCloud, apiKey: ''), isFalse);
    expect(cloudActiveFor(backend: backendCloud, apiKey: '   '), isFalse);
    expect(cloudActiveFor(backend: backendCloud, apiKey: 'k'), isTrue);
    expect(cloudActiveFor(backend: backendCloud, apiKey: null), isFalse);
  });

  test('就绪矩阵：本地 / 云端有 key / 云端无 key 回落本地', () {
    // 本地模式：双模型都要在
    expect(
      readyFor(
        backend: backendLocal,
        apiKey: '',
        embedModelReady: true,
        chatModelReady: true,
      ),
      isTrue,
    );
    expect(
      readyFor(
        backend: backendLocal,
        apiKey: 'k',
        embedModelReady: true,
        chatModelReady: false,
      ),
      isFalse,
    );
    // 云端 + key：只需嵌入模型，不需要本地生成模型
    expect(
      readyFor(
        backend: backendCloud,
        apiKey: 'k',
        embedModelReady: true,
        chatModelReady: false,
      ),
      isTrue,
    );
    expect(
      readyFor(
        backend: backendCloud,
        apiKey: 'k',
        embedModelReady: false,
        chatModelReady: true,
      ),
      isFalse,
    );
    // 云端但 key 为空：走本地，缺生成模型不就绪
    expect(
      readyFor(
        backend: backendCloud,
        apiKey: '',
        embedModelReady: true,
        chatModelReady: false,
      ),
      isFalse,
    );
    expect(
      readyFor(
        backend: backendCloud,
        apiKey: '',
        embedModelReady: true,
        chatModelReady: true,
      ),
      isTrue,
    );
  });

  test('上下文容量：本地 8192 / 云端 64000', () {
    expect(localContextSize, 8192);
    expect(cloudContextSize, 64000);
    expect(contextSizeFor(cloudActive: false), 8192);
    expect(contextSizeFor(cloudActive: true), 64000);
  });
}

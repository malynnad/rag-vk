import 'dart:convert';
import 'dart:io';

/// 应用设置（US-10 + ADR-0005 默认值 + v2/v3 扩展）。JSON 持久化在 App 私有目录。
/// 新字段一律带默认值，旧 settings.json 向后兼容。
/// API Key 不进这里（走 SecretStore 系统安全存储，ADR-0009）。
class AppSettings {
  AppSettings({
    this.refusalThreshold = 0.3,
    this.topK = 5,
    this.useGpu = true,
    this.confirmed = false,
    this.skipModelSetup = false,
    this.chatModelPath,
    this.embedModelPath,
    this.personaId = 'default',
    this.customPersona = '',
    this.lastCategory = '未分类',
    this.backend = defaultBackend,
    this.cloudBaseUrl = defaultCloudBaseUrl,
    this.cloudModel = defaultCloudModel,
  });

  /// 生成后端默认值与云端默认配置（ADR-0009）。
  static const String defaultBackend = 'local';
  static const String defaultCloudBaseUrl = 'https://api.deepseek.com';
  static const String defaultCloudModel = 'deepseek-flash';

  /// 拒答相似度阈值（US-7；真机标定：相关 0.636 / 无关 0.174）
  double refusalThreshold;
  int topK;

  /// ADR-0005 修订（2026-12-25）：默认 Vulkan GPU；CPU 作为设置项开关保留
  bool useGpu;

  /// 模型准备页是否已确认（US-1：首启必经准备页）
  bool confirmed;

  /// 「稍后配置，先进入」：没有本地模型也先进主界面（与 RAGchat 同逻辑）。
  /// 之后在设置/模型准备页补齐模型即可；confirmed 仍为 true。
  bool skipModelSetup;

  String? chatModelPath;
  String? embedModelPath;

  /// 回答风格预设（ADR-0007）：default / plain / rigorous / custom。
  String personaId;

  /// 自定义风格文本（personaId == custom 时生效）。
  String customPersona;

  /// 上次导入使用的分类（v2 P3 导入默认值）。
  String lastCategory;

  /// 生成后端（ADR-0009）：'local'（默认）| 'cloud'。
  String backend;

  /// 云端 OpenAI 兼容端点 Base URL（默认 DeepSeek；末尾带不带 / 都行）。
  String cloudBaseUrl;

  /// 云端模型名（费用档位按模型名猜：含 flash / pro）。
  String cloudModel;

  static Future<AppSettings> load(String dirPath) async {
    final f = File('$dirPath/settings.json');
    if (!f.existsSync()) return AppSettings();
    try {
      final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      return AppSettings(
        refusalThreshold: (j['refusalThreshold'] as num?)?.toDouble() ?? 0.3,
        topK: (j['topK'] as num?)?.toInt() ?? 5,
        useGpu: j['useGpu'] as bool? ?? true,
        confirmed: j['confirmed'] as bool? ?? false,
        skipModelSetup: j['skipModelSetup'] as bool? ?? false,
        chatModelPath: j['chatModelPath'] as String?,
        embedModelPath: j['embedModelPath'] as String?,
        personaId: j['personaId'] as String? ?? 'default',
        customPersona: j['customPersona'] as String? ?? '',
        lastCategory: j['lastCategory'] as String? ?? '未分类',
        backend: j['backend'] == 'cloud' ? 'cloud' : defaultBackend,
        cloudBaseUrl: (j['cloudBaseUrl'] as String?)?.trim().isNotEmpty == true
            ? (j['cloudBaseUrl'] as String).trim()
            : defaultCloudBaseUrl,
        cloudModel: (j['cloudModel'] as String?)?.trim().isNotEmpty == true
            ? (j['cloudModel'] as String).trim()
            : defaultCloudModel,
      );
    } catch (_) {
      return AppSettings();
    }
  }

  Future<void> save(String dirPath) async {
    await File('$dirPath/settings.json').writeAsString(
      jsonEncode({
        'refusalThreshold': refusalThreshold,
        'topK': topK,
        'useGpu': useGpu,
        'confirmed': confirmed,
        'skipModelSetup': skipModelSetup,
        'chatModelPath': chatModelPath,
        'embedModelPath': embedModelPath,
        'personaId': personaId,
        'customPersona': customPersona,
        'lastCategory': lastCategory,
        'backend': backend,
        'cloudBaseUrl': cloudBaseUrl,
        'cloudModel': cloudModel,
      }),
    );
  }
}

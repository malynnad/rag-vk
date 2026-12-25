// 生成后端共用控件（ADR-0009）：设置页与模型准备页共用，避免首启进不去设置页。
// 电子纸皮肤：方角分段 + 纸底描边输入框；错误只用墨色文字表达，不靠颜色。
// ignore: deprecated_member_use
import 'package:flutter/cupertino.dart';

import 'app_state.dart';
import 'backend_policy.dart';
import 'settings.dart';
import 'theme.dart';

class BackendControls extends StatefulWidget {
  const BackendControls({super.key, required this.state});

  final AppState state;

  @override
  State<BackendControls> createState() => _BackendControlsState();
}

class _BackendControlsState extends State<BackendControls> {
  final _base = TextEditingController();
  final _model = TextEditingController();
  final _key = TextEditingController();
  final _baseFocus = FocusNode();
  final _modelFocus = FocusNode();
  final _keyFocus = FocusNode();

  bool _inited = false;
  String? _syncedBase;
  String? _syncedModel;
  String? _syncedKey;
  bool _saving = false;
  bool _testing = false;
  String? _status;
  bool _statusError = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_inited) return;
    _inited = true;
    final s = widget.state;
    _syncedBase = s.settings.cloudBaseUrl;
    _syncedModel = s.settings.cloudModel;
    _syncedKey = s.cloudApiKey;
    _base.text = _syncedBase!;
    _model.text = _syncedModel!;
    _key.text = _syncedKey!;
  }

  @override
  void dispose() {
    _base.dispose();
    _model.dispose();
    _key.dispose();
    _baseFocus.dispose();
    _modelFocus.dispose();
    _keyFocus.dispose();
    super.dispose();
  }

  /// 外部（另一页保存 / init 读 key）变化后同步输入框：
  /// 只在「已保存值真的变了」时覆盖，避免用户未保存的编辑被状态刷新清掉。
  void _syncControllers() {
    final s = widget.state;
    if (_baseFocus.hasFocus) return;
    if (_syncedBase != s.settings.cloudBaseUrl) {
      _syncedBase = s.settings.cloudBaseUrl;
      _base.text = s.settings.cloudBaseUrl;
    }
    if (_modelFocus.hasFocus) return;
    if (_syncedModel != s.settings.cloudModel) {
      _syncedModel = s.settings.cloudModel;
      _model.text = s.settings.cloudModel;
    }
    if (_keyFocus.hasFocus) return;
    if (_syncedKey != s.cloudApiKey) {
      _syncedKey = s.cloudApiKey;
      _key.text = s.cloudApiKey;
    }
  }

  Future<void> _save(AppState state) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _status = null;
      _statusError = false;
    });
    try {
      await state.saveCloudConfig(
        baseUrl: _base.text,
        model: _model.text,
        apiKey: _key.text,
      );
      if (!mounted) return;
      setState(() {
        _saving = false;
        _status = '已保存';
        _statusError = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _status = '保存失败：$e';
        _statusError = true;
      });
    }
  }

  Future<void> _test(AppState state) async {
    if (_testing) return;
    setState(() {
      _testing = true;
      _status = '正在连接…';
      _statusError = false;
    });
    try {
      final models = await state.testCloudConnection(
        baseUrl: _base.text,
        apiKey: _key.text,
        model: _model.text,
      );
      if (!mounted) return;
      setState(() {
        _testing = false;
        _statusError = false;
        if (models.isEmpty) {
          _status = '连接成功：端点未返回模型列表';
        } else {
          final preview = models.take(3).join(' / ');
          _status = '连接成功：共 ${models.length} 个模型（$preview'
              '${models.length > 3 ? ' …' : ''}）';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _testing = false;
        _statusError = true;
        _status = '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final cloud = state.settings.backend == backendCloud;
    _syncControllers();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 方角分段：选中墨色实心 + 纸色字，未选纸底。
        Container(
          decoration: BoxDecoration(
            border: Border.all(color: kRule, width: 1),
          ),
          child: Row(
            children: [
              _segment(
                keyName: 'backend-local',
                value: backendLocal,
                label: '本地模型',
                selected: !cloud,
              ),
              _segment(
                keyName: 'backend-cloud',
                value: backendCloud,
                label: '云端 API',
                selected: cloud,
                withLeftBorder: true,
              ),
            ],
          ),
        ),
        if (!cloud)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
              '默认本地：模型与文档都不出手机。需要更强的云端模型时再切云端。',
              style: kMetaStyle,
            ),
          ),
        if (cloud) ...[
          const SizedBox(height: 14),
          _field(
            label: 'Base URL',
            controller: _base,
            focusNode: _baseFocus,
            fieldKey: 'cloud-base-url-field',
            placeholder: AppSettings.defaultCloudBaseUrl,
          ),
          _field(
            label: '模型名',
            controller: _model,
            focusNode: _modelFocus,
            fieldKey: 'cloud-model-field',
            placeholder: AppSettings.defaultCloudModel,
          ),
          _field(
            label: 'API Key',
            controller: _key,
            focusNode: _keyFocus,
            fieldKey: 'cloud-api-key-field',
            obscure: true,
            placeholder: '只存系统安全存储',
          ),
          Row(
            children: [
              CupertinoButton.filled(
                key: const ValueKey('cloud-save'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                minimumSize: Size.zero,
                borderRadius: BorderRadius.zero,
                onPressed: _saving ? null : () => _save(state),
                child: Text(
                  _saving ? '保存中…' : '保存',
                  style: const TextStyle(
                    fontSize: kFontBody,
                    color: kPaper,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              CupertinoButton(
                key: const ValueKey('cloud-test'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                minimumSize: Size.zero,
                onPressed: _testing ? null : () => _test(state),
                child: Text(
                  _testing ? '测试中…' : '测试连接',
                  style: const TextStyle(
                    fontSize: kFontBody,
                    color: kInk,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
          if (_status != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                _status!,
                key: const ValueKey('cloud-test-result'),
                style: TextStyle(
                  fontSize: kFontCaption,
                  height: 1.45,
                  color: _statusError ? kInk : kGraphite,
                  fontWeight: _statusError ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ),
          if (state.cloudKeyError != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                state.cloudKeyError!,
                key: const ValueKey('cloud-key-error'),
                style: const TextStyle(
                  fontSize: kFontCaption,
                  height: 1.45,
                  color: kInk,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          if (state.cloudApiKey.trim().isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text(
                '未填写 API Key，当前仍用本地模型。',
                key: ValueKey('cloud-no-key-hint'),
                style: TextStyle(
                  fontSize: kFontCaption,
                  color: kInk,
                  height: 1.45,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
              '云端模式下，检索到的资料分块、问题、会话历史与回答风格会发送给服务商；'
              '不用时切回本地模型。',
              key: ValueKey('cloud-privacy-note'),
              style: kMetaStyle,
            ),
          ),
        ],
      ],
    );
  }

  Widget _segment({
    required String keyName,
    required String value,
    required String label,
    required bool selected,
    bool withLeftBorder = false,
  }) {
    return Expanded(
      child: Semantics(
        button: true,
        selected: selected,
        child: GestureDetector(
          key: ValueKey(keyName),
          behavior: HitTestBehavior.opaque,
          onTap: () => widget.state.setBackend(value),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 11),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: selected ? kInk : kPaper,
              border: withLeftBorder
                  ? const Border(left: BorderSide(color: kRule, width: 1))
                  : null,
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: kFontBody,
                color: selected ? kPaper : kInk,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _field({
    required String label,
    required TextEditingController controller,
    required FocusNode focusNode,
    required String fieldKey,
    required String placeholder,
    bool obscure = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: kMetaStyle),
          const SizedBox(height: 4),
          Container(
            decoration: BoxDecoration(
              color: kPaper,
              borderRadius: BorderRadius.zero,
              border: Border.all(color: kRule, width: 1),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: CupertinoTextField(
              key: ValueKey(fieldKey),
              controller: controller,
              focusNode: focusNode,
              obscureText: obscure,
              style: const TextStyle(fontSize: kFontBody, color: kInk),
              padding: const EdgeInsets.symmetric(vertical: 10),
              decoration: const BoxDecoration(),
              cursorColor: kInk,
              placeholder: placeholder,
              placeholderStyle: const TextStyle(
                fontSize: kFontBody,
                color: kGraphite,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

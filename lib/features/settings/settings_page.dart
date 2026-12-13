import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/storage/settings_repository.dart';
import '../../core/storage/storage_providers.dart';
import '../../core/translation/llm_client.dart';

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});
  @override ConsumerState<SettingsPage> createState() => _SettingsPageState();
}
class _SettingsPageState extends ConsumerState<SettingsPage> {
  final base = TextEditingController(text: 'https://openrouter.ai/api/v1');
  final model = TextEditingController(text: 'openrouter/free');
  final keys = TextEditingController();
  bool loading = true;
  bool saving = false;
  bool testing = false;
  String? status;
  bool? statusOk;
  String selectedPreset = 'openrouter';

  @override void initState() {
    super.initState();
    unawaited(Future.microtask(_load));
  }
  Future<void> _load() async {
    try {
      final settings = await ref.read(settingsRepositoryProvider).load();
      if (!mounted) return;
      setState(() { base.text = settings.baseUrl; model.text = settings.model; keys.text = settings.apiKeys.join('\n'); selectedPreset = base.text.contains('generativelanguage.googleapis.com') ? 'gemini' : base.text.contains('openrouter.ai') ? 'openrouter' : 'custom'; loading = false; });
    } catch (error) { if (mounted) setState(() { loading = false; status = '读取设置失败：$error'; statusOk = false; }); }
  }
  void _applyPreset(String? preset) {
    if (preset == null) return;
    setState(() {
      selectedPreset = preset;
      if (preset == 'openrouter') {
        base.text = 'https://openrouter.ai/api/v1';
        model.text = 'openrouter/free';
      } else if (preset == 'gemini') {
        base.text = 'https://generativelanguage.googleapis.com/v1beta/openai';
        model.text = 'gemini-3.5-flash-lite';
      }
    });
  }

  List<String> _parseKeys() => keys.text.split(RegExp(r'[,;\n]')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
  AppSettings _current() => AppSettings(baseUrl: base.text.trim(), model: model.text.trim(), apiKeys: _parseKeys());

  Future<void> _save() async {
    if (base.text.trim().isEmpty || model.text.trim().isEmpty || _parseKeys().isEmpty) {
      setState(() { status = '请填写 Base URL、模型名称和至少一个 API Key'; statusOk = false; });
      return;
    }
    setState(() { saving = true; status = null; });
    try {
      await ref.read(settingsRepositoryProvider).save(_current());
      if (mounted) setState(() { status = '接口配置已通过 Android Keystore 安全存储'; statusOk = true; });
    } catch (error) { if (mounted) setState(() { status = '保存失败：$error'; statusOk = false; }); }
    finally { if (mounted) setState(() => saving = false); }
  }

  Future<void> _test() async {
    final config = _current();
    if (config.apiKeys.isEmpty) { setState(() { status = '请先填写 API Key'; statusOk = false; }); return; }
    setState(() { testing = true; status = '正在请求模型接口…'; statusOk = null; });
    try {
      final result = await LlmClient(config.toLlmConfig()).translateBatch(
        const [{'source': 'Hello'}], sourceLanguage: 'English', targetLanguage: '简体中文');
      if (mounted) setState(() { status = '连接成功，测试译文：${result.first}'; statusOk = true; });
    } on DioException catch (error) {
      final detail = error.response?.data?.toString() ?? error.message ?? '网络请求失败';
      if (mounted) setState(() { status = '接口请求失败：$detail'; statusOk = false; });
    } catch (error) { if (mounted) setState(() { status = '测试失败：$error'; statusOk = false; }); }
    finally { if (mounted) setState(() => testing = false); }
  }

  @override void dispose() { base.dispose(); model.dispose(); keys.dispose(); super.dispose(); }

  @override Widget build(BuildContext context) => ListView(padding: const EdgeInsets.all(20), children: [
    Text('设置', style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
    const SizedBox(height: 6), const Text('配置 OpenAI 兼容接口与本地翻译偏好。'),
    const SizedBox(height: 22),
    Text('模型接口', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
    const SizedBox(height: 12),
    DropdownButtonFormField<String>(
      value: selectedPreset,
      decoration: const InputDecoration(labelText: '快速选择接口方案'),
      items: const [
        DropdownMenuItem(value: 'openrouter', child: Text('OpenRouter · 免费模型自动路由')),
        DropdownMenuItem(value: 'gemini', child: Text('Google Gemini · 免费层')),
        DropdownMenuItem(value: 'custom', child: Text('自定义 OpenAI 兼容接口')),
      ],
      onChanged: loading || saving ? null : _applyPreset,
    ),
    const SizedBox(height: 8),
    const Text('免费方案仍需自行申请 API Key；免费额度、可用模型和速率限制由服务商决定。Gemini 免费层的输入内容可能用于改进 Google 产品。成人向文本能否处理取决于具体模型及服务商内容政策。', style: TextStyle(fontSize: 12)),
    const SizedBox(height: 12),
    TextField(controller: base, enabled: !loading && !saving, keyboardType: TextInputType.url, decoration: const InputDecoration(labelText: 'Base URL', hintText: 'https://api.example.com/v1')),
    const SizedBox(height: 12), TextField(controller: model, enabled: !loading && !saving, decoration: const InputDecoration(labelText: '模型名称')),
    const SizedBox(height: 12), TextField(controller: keys, enabled: !loading && !saving, obscureText: true, maxLines: 1, decoration: const InputDecoration(labelText: 'API Key（多个 Key 用逗号分隔）', hintText: 'sk-…')),
    const SizedBox(height: 6), const Text('测试接口会实际调用一次模型。免费模型通常不计费但有额度限制；自定义付费模型可能产生费用。', style: TextStyle(fontSize: 12)),
    const SizedBox(height: 12),
    Row(children: [Expanded(child: OutlinedButton(onPressed: loading || saving || testing ? null : _test, child: Text(testing ? '测试中…' : '测试接口'))), const SizedBox(width: 10), Expanded(child: FilledButton(onPressed: loading || saving ? null : _save, child: Text(saving ? '保存中…' : '安全保存')))]),
    if (status != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(status!, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: statusOk == false ? Theme.of(context).colorScheme.error : statusOk == true ? Colors.green : Theme.of(context).colorScheme.onSurfaceVariant))),
    const SizedBox(height: 22),
    Card(child: Column(children: const [ListTile(leading: Icon(Icons.security_outlined), title: Text('密钥安全'), subtitle: Text('API Key 使用 flutter_secure_storage，通过 Android Keystore 保护。')), Divider(height: 1), ListTile(leading: Icon(Icons.palette_outlined), title: Text('外观'), subtitle: Text('跟随系统深色 / 浅色模式')), Divider(height: 1), ListTile(leading: Icon(Icons.info_outline), title: Text('版本'), subtitle: Text('GameTranslator AI · 0.1.0 · 开发中'))])),
  ]);
}

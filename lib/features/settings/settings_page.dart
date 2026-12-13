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
  String provider = 'ai';
  final region = TextEditingController();

  @override void initState() {
    super.initState();
    unawaited(Future.microtask(_load));
  }
  Future<void> _load() async {
    try {
      final settings = await ref.read(settingsRepositoryProvider).load();
      if (!mounted) return;
      setState(() { base.text = settings.baseUrl; model.text = settings.model; keys.text = settings.apiKeys.join('\n'); selectedPreset = settings.provider == 'google_translate' ? 'google_translate' : settings.provider == 'bing_translate' ? 'bing_translate' : base.text.contains('generativelanguage.googleapis.com') ? 'gemini' : base.text.contains('openrouter.ai') ? 'openrouter' : 'custom'; provider = settings.provider; region.text = settings.region; loading = false; });
    } catch (error) { if (mounted) setState(() { loading = false; status = '读取设置失败：$error'; statusOk = false; }); }
  }
  void _applyPreset(String? preset) {
    if (preset == null) return;
    setState(() {
      selectedPreset = preset;
      provider = (preset == 'google_translate' || preset == 'bing_translate') ? preset : 'ai';
      if (preset == 'openrouter') {
        base.text = 'https://openrouter.ai/api/v1';
        model.text = 'openrouter/free';
      } else if (preset == 'google_translate') {
        base.text = 'https://translation.googleapis.com/language/translate/v2';
        model.text = 'Cloud Translation NMT';
      } else if (preset == 'bing_translate') {
        base.text = 'https://api.cognitive.microsofttranslator.com/translate';
        model.text = 'Microsoft Translator';
      } else if (preset == 'gemini') {
        base.text = 'https://generativelanguage.googleapis.com/v1beta/openai';
        model.text = 'gemini-3.5-flash-lite';
      }
    });
  }

  List<String> _parseKeys() => keys.text.split(RegExp(r'[,;\n]')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
  AppSettings _current() => AppSettings(baseUrl: base.text.trim(), model: model.text.trim(), apiKeys: _parseKeys(), provider: provider, region: region.text.trim());

  String? _validationError() {
    if (_parseKeys().isEmpty) return '请至少填写一个 API Key';
    if (provider == 'ai' &&
        (base.text.trim().isEmpty || model.text.trim().isEmpty)) {
      return '请填写 Base URL 和模型名称';
    }
    if (provider == 'bing_translate' && region.text.trim().isEmpty) {
      return 'Microsoft Translator 必须填写 Azure 资源区域（Region）';
    }
    return null;
  }

  Future<void> _save() async {
    final validationError = _validationError();
    if (validationError != null) {
      setState(() { status = validationError; statusOk = false; });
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
    final validationError = _validationError();
    if (validationError != null) {
      setState(() { status = validationError; statusOk = false; });
      return;
    }
    final config = _current();
    setState(() { testing = true; status = '正在请求翻译服务…'; statusOk = null; });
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

  @override void dispose() { base.dispose(); model.dispose(); keys.dispose(); region.dispose(); super.dispose(); }

  @override Widget build(BuildContext context) => ListView(padding: const EdgeInsets.all(20), children: [
    Text('设置', style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
    const SizedBox(height: 6), const Text('配置 AI / Google / Microsoft 翻译服务。翻译默认每批 30 条、最多并行 2 批；实际速度仍受网络、模型响应和服务商限流影响。'),
    const SizedBox(height: 22),
    Text('模型接口', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
    const SizedBox(height: 12),
    DropdownButtonFormField<String>(
      value: selectedPreset,
      decoration: const InputDecoration(labelText: '快速选择接口方案'),
      items: const [
        DropdownMenuItem(value: 'openrouter', child: Text('OpenRouter · 免费模型自动路由')),
        DropdownMenuItem(value: 'gemini', child: Text('Google Gemini · 免费层')),
        DropdownMenuItem(value: 'google_translate', child: Text('Google Cloud Translation · 每月前 50 万字符免费')),
        DropdownMenuItem(value: 'bing_translate', child: Text('Microsoft Translator · F0 每月 200 万字符免费')),
        DropdownMenuItem(value: 'custom', child: Text('自定义 OpenAI 兼容接口')),
      ],
      onChanged: loading || saving ? null : _applyPreset,
    ),
    const SizedBox(height: 8),
    Text(provider == 'google_translate' ? '需要 Google Cloud 项目和 API Key；每月前 50 万字符免费，超出部分按量计费。标准机器翻译不支持注入游戏术语表。' : provider == 'bing_translate' ? '需要 Azure Translator F0 Key；每月免费 200 万字符，需填写资源区域。标准机器翻译不支持注入游戏术语表。' : 'AI 免费方案仍需自行申请 API Key；免费额度、可用模型和速率限制由服务商决定。AI 模型可使用游戏术语表。', style: const TextStyle(fontSize: 12)),
    const SizedBox(height: 12),
    if (provider == 'bing_translate') ...[
      TextField(controller: region, enabled: !loading && !saving, decoration: const InputDecoration(labelText: 'Azure 资源区域（Region）', hintText: '例如 eastasia')),
      const SizedBox(height: 12),
    ],
    if (provider == 'ai' || provider == 'custom') TextField(controller: base, enabled: !loading && !saving, keyboardType: TextInputType.url, decoration: const InputDecoration(labelText: 'Base URL', hintText: 'https://api.example.com/v1')),
    if (provider == 'ai' || provider == 'custom') ...[
      const SizedBox(height: 12), TextField(controller: model, enabled: !loading && !saving, decoration: const InputDecoration(labelText: '模型名称')),
    ],
    const SizedBox(height: 12), TextField(controller: keys, enabled: !loading && !saving, obscureText: true, maxLines: 1, decoration: const InputDecoration(labelText: 'API Key（多个 Key 用逗号分隔）', hintText: 'sk-…')),
    const SizedBox(height: 6), const Text('测试接口会实际发起一次翻译请求。免费额度和超额计费由服务商决定。', style: TextStyle(fontSize: 12)),
    const SizedBox(height: 12),
    Row(children: [Expanded(child: OutlinedButton(onPressed: loading || saving || testing ? null : _test, child: Text(testing ? '测试中…' : '测试接口'))), const SizedBox(width: 10), Expanded(child: FilledButton(onPressed: loading || saving ? null : _save, child: Text(saving ? '保存中…' : '安全保存')))]),
    if (status != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(status!, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: statusOk == false ? Theme.of(context).colorScheme.error : statusOk == true ? Colors.green : Theme.of(context).colorScheme.onSurfaceVariant))),
    const SizedBox(height: 22),
    Card(child: Column(children: const [ListTile(leading: Icon(Icons.security_outlined), title: Text('密钥安全'), subtitle: Text('API Key 使用 flutter_secure_storage，通过 Android Keystore 保护。')), Divider(height: 1), ListTile(leading: Icon(Icons.palette_outlined), title: Text('外观'), subtitle: Text('跟随系统深色 / 浅色模式')), Divider(height: 1), ListTile(leading: Icon(Icons.info_outline), title: Text('版本'), subtitle: Text('GameTranslator AI · 0.1.0 · 开发中'))])),
  ]);
}

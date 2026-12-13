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
  bool pullingModels = false;
  List<String> remoteModels = [];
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
      setState(() { base.text = settings.baseUrl; model.text = settings.model; keys.text = settings.apiKeys.join('\n'); selectedPreset = settings.provider == 'google_translate' ? 'google_translate' : settings.provider == 'bing_translate' ? 'bing_translate' : settings.provider == 'mymemory' ? 'mymemory' : base.text.contains('generativelanguage.googleapis.com') ? 'gemini' : base.text.contains('openrouter.ai') ? 'openrouter' : base.text.contains('api.groq.com') ? 'groq' : base.text.contains('api.cerebras.ai') ? 'cerebras' : 'custom'; provider = settings.provider; region.text = settings.region; loading = false; });
    } catch (error) { if (mounted) setState(() { loading = false; status = '读取设置失败：$error'; statusOk = false; }); }
  }
  void _applyPreset(String? preset) {
    if (preset == null) return;
    setState(() {
      selectedPreset = preset;
      provider = (preset == 'google_translate' || preset == 'bing_translate' || preset == 'mymemory') ? preset : 'ai';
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
        model.text = 'gemini-2.5-flash';
      } else if (preset == 'groq') {
        base.text = 'https://api.groq.com/openai/v1';
        model.text = 'openai/gpt-oss-20b';
      } else if (preset == 'cerebras') {
        base.text = 'https://api.cerebras.ai/v1';
        model.text = 'gpt-oss-120b';
      } else if (preset == 'mymemory') {
        base.text = 'https://api.mymemory.translated.net';
        model.text = 'MyMemory (free, limited)';
      }
    });
  }

  List<String> _parseKeys() => keys.text.split(RegExp(r'[,;\n]')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
  AppSettings _current() => AppSettings(baseUrl: base.text.trim(), model: model.text.trim(), apiKeys: _parseKeys(), provider: provider, region: region.text.trim());

  String? _validationError() {
    if (provider != 'mymemory' && _parseKeys().isEmpty) return '请至少填写一个 API Key';
    if (provider == 'ai' &&
        (base.text.trim().isEmpty || model.text.trim().isEmpty)) {
      return '请填写 Base URL 和模型名称';
    }
    if (provider == 'bing_translate' && region.text.trim().isEmpty) {
      return 'Microsoft Translator 必须填写 Azure 资源区域（Region）';
    }
    return null;
  }

  Future<void> _pullModels() async {
    if (provider != 'ai') return;
    if (base.text.trim().isEmpty || _parseKeys().isEmpty) {
      setState(() { status = '请先填写 Base URL 和 API Key，再拉取模型'; statusOk = false; });
      return;
    }
    setState(() { pullingModels = true; status = '正在从服务商远端获取模型列表…'; statusOk = null; });
    try {
      final client = LlmClient(_current().toLlmConfig());
      final models = await client.fetchModels();
      if (!mounted) return;
      setState(() { remoteModels = models; status = '成功获取 ${models.length} 个模型，请选择使用'; statusOk = true; });
      final selected = await showModalBottomSheet<String>(
        context: context,
        isScrollControlled: true,
        builder: (context) => SafeArea(
          child: SizedBox(
            height: MediaQuery.of(context).size.height * 0.7,
            child: Column(children: [
              const ListTile(title: Text('远端模型列表'), subtitle: Text('模型由当前服务商实时返回')),
              Expanded(child: ListView.builder(
                itemCount: models.length,
                itemBuilder: (context, index) => ListTile(
                  title: Text(models[index]),
                  trailing: models[index] == model.text ? const Icon(Icons.check) : null,
                  onTap: () => Navigator.pop(context, models[index]),
                ),
              )),
            ]),
          ),
        ),
      );
      if (selected != null && mounted) setState(() { model.text = selected; status = '已选择模型：$selected，请安全保存'; statusOk = true; });
    } on DioException catch (error) {
      final code = error.response?.statusCode;
      final body = error.response?.data?.toString() ?? error.message ?? '网络请求失败';
      if (mounted) setState(() { status = code == 401 || code == 403 ? '模型列表获取失败：API Key 无效或无权访问（HTTP $code）' : '模型列表获取失败：$body'; statusOk = false; });
    } catch (error) {
      if (mounted) setState(() { status = '模型列表获取失败：$error'; statusOk = false; });
    } finally {
      if (mounted) setState(() => pullingModels = false);
    }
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
      final code = error.response?.statusCode;
      final body = error.response?.data?.toString() ?? error.message ?? '网络请求失败';
      final normalized = body.toLowerCase();
      final message = provider == 'bing_translate' &&
              (code == 401 || body.contains('401001') || normalized.contains('credentials'))
          ? 'Azure 认证失败：请核对 Translator Key 和资源 Region，二者必须来自同一个 Azure Translator 资源。'
          : code == 401 || code == 403
              ? '认证失败：API Key 无效、缺失或没有该模型的访问权限。'
              : code == 429
                  ? '请求过于频繁或免费额度已用完，请稍后重试或更换服务商。'
                  : code != null && code >= 500
                      ? '翻译服务暂时不可用（HTTP $code），请稍后重试。'
                      : '接口请求失败：$body';
      if (mounted) setState(() { status = message; statusOk = false; });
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
        DropdownMenuItem(value: 'openrouter', child: Text('OpenRouter · 免费模型路由（限额依模型）')),
        DropdownMenuItem(value: 'gemini', child: Text('Google Gemini · 免费层')),
        DropdownMenuItem(value: 'groq', child: Text('Groq · 免费开发者额度')),
        DropdownMenuItem(value: 'cerebras', child: Text('Cerebras · 免费开发者额度')),
        DropdownMenuItem(value: 'google_translate', child: Text('Google Cloud Translation · 每月前 50 万字符免费')),
        DropdownMenuItem(value: 'bing_translate', child: Text('Microsoft Translator · F0 每月 200 万字符免费')),
        DropdownMenuItem(value: 'mymemory', child: Text('MyMemory · 免 Key 免费额度（有限）')),
        DropdownMenuItem(value: 'custom', child: Text('自定义 OpenAI 兼容接口')),
      ],
      onChanged: loading || saving ? null : _applyPreset,
    ),
    const SizedBox(height: 8),
    Text(provider == 'google_translate' ? '需要 Google Cloud 项目和 API Key；每月前 50 万字符免费，超出部分按量计费。标准机器翻译不支持注入游戏术语表。' : provider == 'bing_translate' ? '需要 Azure Translator F0 Key；每月免费 200 万字符，需填写资源区域。标准机器翻译不支持注入游戏术语表。' : provider == 'mymemory' ? '免 API Key 的社区翻译记忆服务，匿名额度较低（约 5,000 字符/天），速度和可用性不保证；适合作为备用。' : 'AI 免费方案仍需自行申请 API Key；免费额度、可用模型和速率限制由服务商决定。AI 模型可使用游戏术语表。', style: const TextStyle(fontSize: 12)),
    const SizedBox(height: 12),
    if (provider == 'bing_translate') ...[
      TextField(controller: region, enabled: !loading && !saving, decoration: const InputDecoration(labelText: 'Azure 资源区域（Region）', hintText: '例如 eastasia')),
      const SizedBox(height: 12),
    ],
    if (provider == 'ai' || provider == 'custom') TextField(controller: base, enabled: !loading && !saving, keyboardType: TextInputType.url, decoration: const InputDecoration(labelText: 'Base URL', hintText: 'https://api.example.com/v1')),
    if (provider == 'ai' || provider == 'custom') ...[
      const SizedBox(height: 12), TextField(controller: model, enabled: !loading && !saving, decoration: const InputDecoration(labelText: '模型名称')),
    ],
    const SizedBox(height: 12), if (provider != 'mymemory') TextField(controller: keys, enabled: !loading && !saving, obscureText: true, maxLines: 1, decoration: const InputDecoration(labelText: 'API Key（多个 Key 用逗号分隔）', hintText: 'sk-…')),
    if (provider == 'ai') ...[
      const SizedBox(height: 8),
      OutlinedButton.icon(
        onPressed: loading || saving || testing || pullingModels ? null : _pullModels,
        icon: pullingModels ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.cloud_download_outlined),
        label: Text(pullingModels ? '正在拉取模型…' : '远端拉取模型列表'),
      ),
    ],
    const SizedBox(height: 6), const Text('测试接口会实际发起一次翻译请求。免费额度和超额计费由服务商决定。', style: TextStyle(fontSize: 12)),
    const SizedBox(height: 12),
    Row(children: [Expanded(child: OutlinedButton(onPressed: loading || saving || testing ? null : _test, child: Text(testing ? '测试中…' : '测试接口'))), const SizedBox(width: 10), Expanded(child: FilledButton(onPressed: loading || saving ? null : _save, child: Text(saving ? '保存中…' : '安全保存')))]),
    if (status != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(status!, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: statusOk == false ? Theme.of(context).colorScheme.error : statusOk == true ? Colors.green : Theme.of(context).colorScheme.onSurfaceVariant))),
    const SizedBox(height: 22),
    Card(child: Column(children: const [ListTile(leading: Icon(Icons.security_outlined), title: Text('密钥安全'), subtitle: Text('API Key 使用 flutter_secure_storage，通过 Android Keystore 保护。')), Divider(height: 1), ListTile(leading: Icon(Icons.palette_outlined), title: Text('外观'), subtitle: Text('跟随系统深色 / 浅色模式')), Divider(height: 1), ListTile(leading: Icon(Icons.info_outline), title: Text('版本'), subtitle: Text('GameTranslator AI · 0.1.0 · 开发中'))])),
  ]);
}

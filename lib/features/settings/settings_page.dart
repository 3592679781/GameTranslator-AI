import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/storage/settings_repository.dart';
import '../../core/storage/storage_providers.dart';
import '../../core/translation/llm_client.dart';
import '../../core/translation/api_error_formatter.dart';
import 'storage_manager_page.dart';

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});
  @override ConsumerState<SettingsPage> createState() => _SettingsPageState();
}
class _SettingsPageState extends ConsumerState<SettingsPage> {
  final base = TextEditingController(text: 'https://openrouter.ai/api/v1');
  final model = TextEditingController(text: 'openrouter/free');
  final keys = TextEditingController();
  final keyNotes = TextEditingController();
  int activeApiKeyIndex = 0;
  List<bool> keyEnabled = [];
  List<int> keyConcurrencyLimits = [];
  final Set<int> revealedKeys = {};
  bool loading = true;
  bool saving = false;
  bool testing = false;
  bool fetchingModels = false;
  bool benchmarkingConcurrency = false;
  String? concurrencyReport;
  List<RemoteModel> remoteModels = [];
  String remoteModelQuery = '';
  final TextEditingController modelSearchController = TextEditingController();
  String? status;
  bool? statusOk;
  String? suggestedModelId;
  String selectedPreset = 'openrouter';
  String provider = 'ai';
  int batchSize = 30;
  int maxConcurrentBatches = 4;
  int maxRetries = 1;
  bool filterGlossaryPerBatch = true;
  final region = TextEditingController();
  final agentBase = TextEditingController(text: 'https://openrouter.ai/api/v1');
  final agentModel = TextEditingController(text: 'openrouter/free');
  final agentKey = TextEditingController();
  String agentProvider = 'ai';
  bool fetchingAgentModels = false;
  List<RemoteModel> agentRemoteModels = [];
  String agentModelQuery = '';
  final profileName = TextEditingController(text: '默认配置');
  List<TranslationProfile> profiles = [];
  String? activeProfileId;

  @override void initState() {
    super.initState();
    unawaited(Future.microtask(_load));
  }
  Future<void> _load() async {
    try {
      final repository = ref.read(settingsRepositoryProvider);
      final loadedProfiles = await repository.loadProfiles();
      final selectedId = await repository.activeProfileId();
      final selected = loadedProfiles.firstWhere((item) => item.id == selectedId, orElse: () => loadedProfiles.first);
      final settings = selected.settings;
      final agentSettings = await repository.loadAgentModel();
      if (!mounted) return;
      setState(() {
        agentBase.text = agentSettings.baseUrl;
        agentModel.text = agentSettings.model;
        agentKey.text = agentSettings.apiKey;
        agentProvider = agentSettings.provider;
        profiles = loadedProfiles;
        activeProfileId = selected.id;
        profileName.text = selected.name;
        base.text = settings.baseUrl;
        model.text = settings.model;
        keys.text = settings.apiKeys.join('\n');
        keyNotes.text = settings.apiKeyNotes.join('\n');
        activeApiKeyIndex = settings.activeApiKeyIndex;
      keyEnabled = List.generate(settings.apiKeys.length, (i) => i < settings.apiKeyEnabled.length ? settings.apiKeyEnabled[i] : true);
      keyConcurrencyLimits = List.generate(settings.apiKeys.length, (i) => i < settings.apiKeyConcurrencyLimits.length ? settings.apiKeyConcurrencyLimits[i] : 2);
        selectedPreset = settings.provider == 'google_translate' ? 'google_translate' : settings.provider == 'bing_translate' ? 'bing_translate' : base.text.contains('generativelanguage.googleapis.com') ? 'gemini' : base.text.contains('openrouter.ai') ? 'openrouter' : base.text.contains('api.groq.com') ? 'groq' : base.text.contains('api.sambanova.ai') ? 'sambanova' : base.text.contains('api.deepseek.com') ? 'deepseek' : base.text.contains('dashscope.aliyuncs.com') ? 'qwen' : base.text.contains('api.siliconflow.cn') ? 'siliconflow' : base.text.contains('open.bigmodel.cn') ? 'zhipu' : 'custom';
        provider = settings.provider;
        region.text = settings.region;
        batchSize = settings.batchSize;
        maxConcurrentBatches = settings.maxConcurrentBatches;
        maxRetries = settings.maxRetries;
        filterGlossaryPerBatch = settings.filterGlossaryPerBatch;
        loading = false;
      });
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
      } else if (preset == 'groq') {
        base.text = 'https://api.groq.com/openai/v1';
        model.text = 'openai/gpt-oss-120b';
      } else if (preset == 'sambanova') {
        base.text = 'https://api.sambanova.ai/v1';
        model.text = 'gpt-oss-120b';
      } else if (preset == 'deepseek') {
        base.text = 'https://api.deepseek.com';
        model.text = 'deepseek-flash';
      } else if (preset == 'qwen') {
        base.text = 'https://dashscope.aliyuncs.com/compatible-mode/v1';
        model.text = 'qwen3.8-flash';
      } else if (preset == 'siliconflow') {
        base.text = 'https://api.siliconflow.cn/v1';
        model.text = 'Qwen/Qwen3-8B';
      } else if (preset == 'zhipu') {
        base.text = 'https://open.bigmodel.cn/api/paas/v4';
        model.text = 'glm-4-flash';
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
  AppSettings _current() => AppSettings(baseUrl: base.text.trim(), model: model.text.trim(), apiKeys: _parseKeys(), apiKeyNotes: keyNotes.text.split('\n').map((e) => e.trim()).toList(), activeApiKeyIndex: activeApiKeyIndex, provider: provider, region: region.text.trim(), batchSize: batchSize, maxConcurrentBatches: maxConcurrentBatches, maxRetries: maxRetries, filterGlossaryPerBatch: filterGlossaryPerBatch, apiKeyEnabled: List.generate(_parseKeys().length, (i) => i < keyEnabled.length ? keyEnabled[i] : true), apiKeyConcurrencyLimits: List.generate(_parseKeys().length, (i) => i < keyConcurrencyLimits.length ? keyConcurrencyLimits[i] : 2));



  Future<void> _fetchAgentModels() async {
    if (agentProvider != 'ai' && agentProvider != 'custom') return;
    if (agentBase.text.trim().isEmpty || agentKey.text.trim().isEmpty) {
      setState(() { status = '请先填写 Agent Base URL 和独立 API Key，再拉取模型。'; statusOk = false; });
      return;
    }
    setState(() { fetchingAgentModels = true; status = '正在拉取 Agent 远端模型…'; statusOk = null; });
    try {
      final config = AgentModelSettings(
        provider: agentProvider,
        baseUrl: agentBase.text.trim(),
        model: agentModel.text.trim(),
        apiKey: agentKey.text.trim(),
      );
      final models = await LlmClient(config.toLlmConfig()).fetchModels();
      if (!mounted) return;
      setState(() {
        agentRemoteModels = models;
        agentModelQuery = '';
        status = 'Agent 已获取 ${models.length} 个模型。列表仅代表接口可见，不保证账号有免费额度或工具调用能力。';
        statusOk = true;
      });
    } on DioException catch (error) {
      final detail = ApiErrorFormatter.format(error, modelId: 'Agent GET /models');
      if (mounted) setState(() { status = 'Agent 模型拉取失败：$detail。部分服务商不开放模型列表，可手动填写模型 ID。'; statusOk = false; });
    } catch (error) {
      if (mounted) setState(() { status = 'Agent 模型拉取失败：$error'; statusOk = false; });
    } finally {
      if (mounted) setState(() => fetchingAgentModels = false);
    }
  }

  Future<void> _saveAgentModel() async {
    setState(() { saving = true; status = null; });
    try {
      final repository = ref.read(settingsRepositoryProvider);
      final previous = await repository.loadAgentModel();
      await repository.saveAgentModel(AgentModelSettings(
        provider: agentProvider,
        model: agentModel.text.trim(),
        apiKey: agentKey.text.trim(),
        baseUrl: agentBase.text.trim(),
        proofreadConcurrency: previous.proofreadConcurrency,
        proofreadConcurrencyByModel: previous.proofreadConcurrencyByModel,
      ));
      if (!mounted) return;
      setState(() { status = 'Agent 模型配置已独立保存，不会影响翻译模型。'; statusOk = true; });
    } catch (error) {
      if (mounted) setState(() { status = '保存 Agent 模型失败：$error'; statusOk = false; });
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> _selectProfile(String? id) async {
    if (id == null || id == activeProfileId) return;
    final repository = ref.read(settingsRepositoryProvider);
    await repository.activateProfile(id);
    final selected = profiles.firstWhere((profile) => profile.id == id);
    final settings = selected.settings;
    setState(() {
      activeProfileId = id;
      profileName.text = selected.name;
      base.text = settings.baseUrl;
      model.text = settings.model;
      keys.text = settings.apiKeys.join('\n');
        keyNotes.text = settings.apiKeyNotes.join('\n');
        activeApiKeyIndex = settings.activeApiKeyIndex;
        keyEnabled = List.generate(settings.apiKeys.length, (i) => i < settings.apiKeyEnabled.length ? settings.apiKeyEnabled[i] : true);
      provider = settings.provider;
      region.text = settings.region;
      batchSize = settings.batchSize;
      maxConcurrentBatches = settings.maxConcurrentBatches;
      maxRetries = settings.maxRetries;
      filterGlossaryPerBatch = settings.filterGlossaryPerBatch;
      selectedPreset = settings.provider == 'google_translate' ? 'google_translate' : settings.provider == 'bing_translate' ? 'bing_translate' : settings.baseUrl.contains('generativelanguage.googleapis.com') ? 'gemini' : settings.baseUrl.contains('openrouter.ai') ? 'openrouter' : settings.baseUrl.contains('api.groq.com') ? 'groq' : settings.baseUrl.contains('api.sambanova.ai') ? 'sambanova' : settings.baseUrl.contains('api.deepseek.com') ? 'deepseek' : settings.baseUrl.contains('dashscope.aliyuncs.com') ? 'qwen' : settings.baseUrl.contains('api.siliconflow.cn') ? 'siliconflow' : settings.baseUrl.contains('open.bigmodel.cn') ? 'zhipu' : 'custom';
      remoteModels = [];
      status = '已切换到「${selected.name}」';
      statusOk = true;
    });
  }

  Future<void> _saveAsProfile() async {
    final name = profileName.text.trim();
    if (name.isEmpty) {
      setState(() { status = '请先填写配置名称'; statusOk = false; });
      return;
    }
    setState(() { saving = true; status = null; });
    try {
      final repository = ref.read(settingsRepositoryProvider);
      final id = await repository.saveProfile(name: name, settings: _current());
      final loaded = await repository.loadProfiles();
      if (!mounted) return;
      setState(() {
        profiles = loaded;
        activeProfileId = id;
        status = '已另存为「${name}」，API Key 独立保存在这套配置中';
        statusOk = true;
      });
    } catch (error) {
      if (mounted) setState(() { status = '另存配置失败：${error}'; statusOk = false; });
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> _deleteProfile() async {
    final id = activeProfileId;
    if (id == null || profiles.length <= 1) return;
    try {
      await ref.read(settingsRepositoryProvider).deleteProfile(id);
      final loaded = await ref.read(settingsRepositoryProvider).loadProfiles();
      final next = loaded.first;
      if (!mounted) return;
      setState(() {
        profiles = loaded;
        activeProfileId = next.id;
        profileName.text = next.name;
        base.text = next.settings.baseUrl;
        model.text = next.settings.model;
        keys.text = next.settings.apiKeys.join('\n');
        keyNotes.text = next.settings.apiKeyNotes.join('\n');
        activeApiKeyIndex = next.settings.activeApiKeyIndex;
        keyEnabled = List.generate(next.settings.apiKeys.length, (i) => i < next.settings.apiKeyEnabled.length ? next.settings.apiKeyEnabled[i] : true);
        keyConcurrencyLimits = List.generate(next.settings.apiKeys.length, (i) => i < next.settings.apiKeyConcurrencyLimits.length ? next.settings.apiKeyConcurrencyLimits[i] : 2);
        provider = next.settings.provider;
        region.text = next.settings.region;
        batchSize = next.settings.batchSize;
        maxConcurrentBatches = next.settings.maxConcurrentBatches;
        maxRetries = next.settings.maxRetries;
        filterGlossaryPerBatch = next.settings.filterGlossaryPerBatch;
        selectedPreset = next.settings.provider == 'google_translate' ? 'google_translate' : next.settings.provider == 'bing_translate' ? 'bing_translate' : next.settings.baseUrl.contains('generativelanguage.googleapis.com') ? 'gemini' : next.settings.baseUrl.contains('openrouter.ai') ? 'openrouter' : next.settings.baseUrl.contains('api.deepseek.com') ? 'deepseek' : next.settings.baseUrl.contains('dashscope.aliyuncs.com') ? 'qwen' : next.settings.baseUrl.contains('api.siliconflow.cn') ? 'siliconflow' : next.settings.baseUrl.contains('open.bigmodel.cn') ? 'zhipu' : 'custom';
        status = '配置已删除，已切换到「${next.name}」';
        statusOk = true;
      });
    } catch (error) {
      if (mounted) setState(() { status = '删除配置失败：${error}'; statusOk = false; });
    }
  }

  /// Conservative provider-aware hints. A model being listed does not mean
  /// the account has free quota; the provider's current dashboard remains final.
  String _modelCostHint(RemoteModel item) {
    final host = Uri.tryParse(base.text.trim())?.host.toLowerCase() ?? '';
    final id = item.id.toLowerCase().replaceFirst(RegExp(r'^models/'), '');
    if (host == 'generativelanguage.googleapis.com') {
      if (id.contains('gemini')) return 'Google 模型 · 免费资格需核实';
      if (id.contains('image') || id.contains('audio') || id.contains('tts') ||
          id.contains('live') || id.contains('computer-use') ||
          id.contains('deep-research') || id.contains('preview')) {
        return '预览/特殊用途，免费状态需确认';
      }
      return '免费状态未确认';
    }
    if (host == 'openrouter.ai') {
      return id.endsWith(':free') ? '免费路由 · 有额度/速率限制' : '该模型可能按量收费';
    }
    if (host == 'api.groq.com') {
      return 'Groq 开发者额度 · 以账号为准';
    }
    if (host == 'api.sambanova.ai') {
      return 'SambaNova 额度 · 以账号为准';
    }
    if (host == 'api.deepseek.com') return 'DeepSeek API 按量计费';
    if (host == 'dashscope.aliyuncs.com') return '百炼 · 部分模型/地区有新用户免费额度';
    if (host == 'api.siliconflow.cn') return '硅基流动中国站 · 价格页标注免费的模型需实名认证并受速率限制';
    return '计费由当前服务商决定';
  }

  Color _modelCostColor(String hint, ColorScheme colors) {
    if (hint.contains('免费路由')) return Colors.green;
    if (hint.startsWith('预览/') || hint.contains('按量收费')) return Colors.orange;
    return colors.onSurfaceVariant;
  }
  Future<void> _fetchModels() async {
    final config = _current();
    if (config.provider != 'ai' && config.provider != 'custom') {
      setState(() { status = '当前翻译方案不使用 OpenAI 兼容模型列表'; statusOk = false; });
      return;
    }
    if (config.baseUrl.trim().isEmpty || config.apiKeys.isEmpty) {
      setState(() { status = '请先填写 Base URL 和 API Key，再拉取远端模型'; statusOk = false; });
      return;
    }
    setState(() { fetchingModels = true; status = '正在从服务商拉取模型列表…'; statusOk = null; });
    try {
      final models = await LlmClient(config.toLlmConfig()).fetchModels();
      if (!mounted) return;
      final current = model.text.trim().toLowerCase();
      RemoteModel? match;
      for (final item in models) {
        if (item.id.toLowerCase() == current ||
            (item.name.isNotEmpty && item.name.toLowerCase() == current)) {
          match = item;
          break;
        }
      }
      setState(() {
        remoteModels = models;
        if (match != null) model.text = match.id;
        status = '已获取 ${models.length} 个模型。请求时使用模型 ID，不使用展示名称。';
        statusOk = true;
      });
    } on DioException catch (error) {
      final detail = ApiErrorFormatter.format(error, modelId: 'GET /models');
      if (mounted) setState(() { status = '拉取模型失败：${detail}。部分兼容接口不开放 GET /models，可手动填写模型 ID。'; statusOk = false; });
    } catch (error) {
      if (mounted) setState(() { status = '拉取模型失败：${error}'; statusOk = false; });
    } finally {
      if (mounted) setState(() => fetchingModels = false);
    }
  }

  Future<void> _save() async {
    if (_parseKeys().isEmpty || (provider == 'ai' && (base.text.trim().isEmpty || model.text.trim().isEmpty))) {
      setState(() { status = '请填写 Base URL、模型名称和至少一个 API Key'; statusOk = false; });
      return;
    }
    setState(() { saving = true; status = null; });
    try {
      final repository = ref.read(settingsRepositoryProvider);
      final id = await repository.saveProfile(
        name: profileName.text.trim().isEmpty ? '默认配置' : profileName.text.trim(),
        settings: _current(),
        id: activeProfileId,
      );
      final loaded = await repository.loadProfiles();
      if (mounted) setState(() {
        profiles = loaded;
        activeProfileId = id;
        status = '「${profileName.text.trim()}」已更新，API Key 已独立安全保存';
        statusOk = true;
      });
    } catch (error) { if (mounted) setState(() { status = '保存失败：$error'; statusOk = false; }); }
    finally { if (mounted) setState(() => saving = false); }
  }

  void _setKeyAt(int index, String value) {
    final items = _parseKeys();
    if (index >= items.length) return;
    items[index] = value.trim();
    keys.text = items.join('\n');
    setState(() {});
  }

  void _setNoteAt(int index, String value) {
    final items = keyNotes.text.split('\n');
    while (items.length <= index) { items.add(''); }
    items[index] = value;
    keyNotes.text = items.join('\n');
  }

  void _reorderKeys(int oldIndex, int newIndex) {
    final items = _parseKeys();
    final notes = keyNotes.text.split('\n');
    while (notes.length < items.length) { notes.add(''); }
    final enabled = List.generate(items.length, (i) => i < keyEnabled.length ? keyEnabled[i] : true);
    final limits = List.generate(items.length, (i) => i < keyConcurrencyLimits.length ? keyConcurrencyLimits[i] : 2);
    if (newIndex > oldIndex) newIndex--;
    var nextActiveIndex = activeApiKeyIndex;
    if (activeApiKeyIndex == oldIndex) {
      nextActiveIndex = newIndex;
    } else {
      if (oldIndex < nextActiveIndex) nextActiveIndex--;
      if (newIndex <= nextActiveIndex) nextActiveIndex++;
    }
    final key = items.removeAt(oldIndex); items.insert(newIndex, key);
    final note = notes.removeAt(oldIndex); notes.insert(newIndex, note);
    final flag = enabled.removeAt(oldIndex); enabled.insert(newIndex, flag);
    final limit = limits.removeAt(oldIndex); limits.insert(newIndex, limit);
    keys.text = items.join('\n'); keyNotes.text = notes.join('\n');
    setState(() { keyEnabled = enabled; keyConcurrencyLimits = limits; activeApiKeyIndex = nextActiveIndex; });
  }

  Future<void> _pasteKeys() async {
    final controller = TextEditingController();
    final pasted = await showDialog<String>(context: context, builder: (context) => AlertDialog(
      title: const Text('批量导入 API Key'),
      content: TextField(controller: controller, minLines: 4, maxLines: 8, autofocus: true,
        decoration: const InputDecoration(hintText: '粘贴多个 Key，支持换行、逗号或分号分隔')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(context, controller.text), child: const Text('导入')),
      ],
    ));
    if (pasted == null) return;
    final incoming = pasted.split(RegExp(r'[,;\s]+')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
    if (incoming.isEmpty) return;
    final existing = _parseKeys();
    final merged = [...existing, ...incoming.where((key) => !existing.contains(key))];
    keys.text = merged.join('\n');
    while (keyEnabled.length < merged.length) { keyEnabled.add(true); }
    while (keyConcurrencyLimits.length < merged.length) { keyConcurrencyLimits.add(2); }
    setState(() { status = '已导入 ${merged.length - existing.length} 个新 Key'; statusOk = true; });
  }

  Widget _buildApiKeyCards() {
    final items = _parseKeys();
    final notes = keyNotes.text.split('\n');
    while (keyEnabled.length < items.length) { keyEnabled.add(true); }
    while (keyConcurrencyLimits.length < items.length) { keyConcurrencyLimits.add(2); }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(child: Text('API Key（${items.length}）', style: const TextStyle(fontWeight: FontWeight.w700))),
        TextButton.icon(onPressed: loading || saving ? null : _pasteKeys, icon: const Icon(Icons.content_paste), label: const Text('批量粘贴')),
        IconButton(tooltip: '添加 Key / 批量导入', onPressed: loading || saving ? null : _pasteKeys, icon: const Icon(Icons.add_circle_outline)),
      ]),
      if (items.isEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 12), child: Text('尚未添加 Key。点击右侧加号或批量粘贴导入。')),
      ReorderableListView.builder(
        shrinkWrap: true, physics: const NeverScrollableScrollPhysics(), buildDefaultDragHandles: false,
        itemCount: items.length,
        onReorder: _reorderKeys,
        itemBuilder: (context, index) {
          final raw = items[index];
          final note = index < notes.length ? notes[index] : '';
          final visible = revealedKeys.contains(index);
          final masked = raw.length <= 8 ? '•' * raw.length : '${raw.substring(0,4)}…${raw.substring(raw.length-4)}';
          return Card(key: ValueKey('api-key-$index'), margin: const EdgeInsets.symmetric(vertical: 5),
            child: Padding(padding: const EdgeInsets.all(12), child: Column(children: [
              Row(children: [
                ReorderableDragStartListener(index: index, child: const Padding(padding: EdgeInsets.only(right: 8), child: Icon(Icons.drag_handle))),
                Expanded(child: TextFormField(key: ValueKey('note-$index-$note'), initialValue: note,
                  enabled: !loading && !saving, onChanged: (v) => _setNoteAt(index, v),
                  decoration: InputDecoration(isDense: true, border: InputBorder.none, hintText: '备注（例如：谷歌 / 主账号）'))),
                if (index == activeApiKeyIndex) const Chip(label: Text('起始')),
                IconButton(tooltip: visible ? '隐藏 Key' : '显示 Key', onPressed: () => setState(() { if (visible) { revealedKeys.remove(index); } else { revealedKeys.add(index); } }),
                  icon: Icon(visible ? Icons.visibility_off : Icons.visibility)),
                IconButton(tooltip: '删除 Key', onPressed: loading || saving ? null : () {
                  items.removeAt(index); final ns = keyNotes.text.split('\n'); if (index < ns.length) ns.removeAt(index);
                  keys.text = items.join('\n'); keyNotes.text = ns.join('\n');
                  final flags = [...keyEnabled]; if (index < flags.length) flags.removeAt(index);
                  final limits = [...keyConcurrencyLimits]; if (index < limits.length) limits.removeAt(index);
                  setState(() { keyEnabled = flags; keyConcurrencyLimits = limits; revealedKeys.clear(); activeApiKeyIndex = items.isEmpty ? 0 : activeApiKeyIndex.clamp(0, items.length-1); });
                }, icon: const Icon(Icons.delete_outline)),
              ]),
              TextFormField(key: ValueKey('key-$index-$visible'), initialValue: visible ? raw : masked,
                enabled: !loading && !saving, readOnly: !visible, onChanged: visible ? (v) => _setKeyAt(index, v) : null,
                obscureText: false, decoration: InputDecoration(isDense: true, hintText: '粘贴 API Key', border: InputBorder.none)),
              Row(children: [
                const Text('单 Key 并发上限', style: TextStyle(fontSize: 12)),
                const SizedBox(width: 8),
                DropdownButton<int>(
                  value: keyConcurrencyLimits[index].clamp(1, 4).toInt(),
                  items: const [1, 2, 3, 4].map((v) => DropdownMenuItem(value: v, child: Text('$v 路'))).toList(),
                  onChanged: loading || saving ? null : (v) => setState(() => keyConcurrencyLimits[index] = v ?? 1),
                ),
              ]),
              Row(children: [
                Expanded(child: RadioListTile<int>(dense: true, contentPadding: EdgeInsets.zero, title: const Text('设为起始', style: TextStyle(fontSize: 12)),
                  value: index, groupValue: activeApiKeyIndex, onChanged: loading || saving ? null : (v) => setState(() => activeApiKeyIndex = v ?? 0))),
                Switch(value: index < keyEnabled.length ? keyEnabled[index] : true, onChanged: loading || saving ? null : (v) => setState(() { keyEnabled[index] = v; })),
                const Text('启用', style: TextStyle(fontSize: 12)),
                TextButton(onPressed: testing || saving || raw.isEmpty ? null : () => _testSingleKey(index), child: const Text('测试')),
              ]),
            ])));
        },
      ),
    ]);
  }

  Future<void> _testSingleKey(int index) async {
    final all = _parseKeys();
    if (index >= all.length || all[index].trim().isEmpty) return;
    setState(() { testing = true; status = '正在单独测试 Key ${index + 1}…'; statusOk = null; });
    try {
      final cfg = _current();
      final single = AppSettings(baseUrl: cfg.baseUrl, model: cfg.model, apiKeys: [all[index]], apiKeyConcurrencyLimits: [index < keyConcurrencyLimits.length ? keyConcurrencyLimits[index] : 2], provider: cfg.provider, region: cfg.region);
      final result = await LlmClient(single.toLlmConfig()).translateBatch(const [{'source':'Hello'}], sourceLanguage: 'English', targetLanguage: '简体中文');
      if (mounted) setState(() { status = 'Key ${index + 1} 测试成功：${result.first}'; statusOk = true; });
    } on DioException catch (error) {
      final detail = ApiErrorFormatter.format(error, modelId: model.text.trim());
      if (mounted) setState(() { status = 'Key ${index + 1} 测试失败：$detail'; statusOk = false; });
    } catch (error) {
      if (mounted) setState(() { status = 'Key ${index + 1} 测试失败：$error'; statusOk = false; });
    } finally { if (mounted) setState(() => testing = false); }
  }

  int _suggestedConcurrency() {
    final host = Uri.tryParse(base.text.trim())?.host.toLowerCase() ?? '';
    final modelId = model.text.trim().toLowerCase();
    // Conservative starting points only; actual account limits must be measured.
    if (provider == 'google_translate' || provider == 'bing_translate') return 2;
    if (host == 'generativelanguage.googleapis.com') return 1;
    if (host == 'openrouter.ai' && modelId.endsWith(':free')) return 1;
    if (host == 'api.groq.com' || host == 'api.sambanova.ai') return 1;
    if (host == 'api.deepseek.com' || host == 'dashscope.aliyuncs.com' ||
        host == 'api.siliconflow.cn' || host == 'open.bigmodel.cn') return 2;
    return 1;
  }

  String _concurrencyExplanation() {
    final host = Uri.tryParse(base.text.trim())?.host.toLowerCase() ?? '';
    if (provider == 'google_translate') return 'Google Cloud Translation：一次请求可携带多条文本；并发按 HTTP 请求数计算。先从 2 路测试，仍需遵守项目配额与每分钟请求限制。';
    if (provider == 'bing_translate') return 'Microsoft Translator：一次请求可携带多条文本；并发按请求数计算。先从 2 路测试，并确认 Azure 资源区域与订阅配额。';
    if (host == 'generativelanguage.googleapis.com') return 'Gemini：不同模型、免费/付费层的 RPM、TPM 和每日额度不同。先从 1 路测试，不能用模型列表推断账号配额。';
    if (host == 'openrouter.ai') return 'OpenRouter：限制可能同时受模型上游与账户层级影响；:free 模型通常更容易触发限流。先从 1 路测试。';
    if (host == 'api.groq.com') return 'Groq：模型分别受 RPM、TPM 等限制；切换模型后应重新测试。先从 1 路测试。';
    if (host == 'api.sambanova.ai') return 'SambaNova：可用模型和速率额度依账号及模型而定。先从 1 路测试。';
    if (host == 'api.deepseek.com') return 'DeepSeek：并发与速率限制以账号当前服务政策为准。先从 2 路测试，出现 429 就降到 1 路。';
    if (host == 'dashscope.aliyuncs.com') return '阿里云百炼：模型、地域、免费额度和业务空间可能有不同限流。先从 2 路测试。';
    if (host == 'api.siliconflow.cn') return '硅基流动：不同模型的 RPM/TPM 和免费额度可能不同。先从 2 路测试，模型更换后重新实测。';
    if (host == 'open.bigmodel.cn') return '智谱 BigModel：模型及账号套餐影响调用频率。先从 2 路测试，最终以控制台显示为准。';
    return '自定义/中转接口：限制由上游服务商和中转商共同决定，无法仅凭 OpenAI 兼容协议判断。先从 1 路测试。';
  }

  Future<void> _benchmarkConcurrency() async {
    final config = _current();
    if (config.apiKeys.isEmpty ||
        ((provider == 'ai' || provider == 'custom') &&
            (config.baseUrl.isEmpty || config.model.isEmpty))) {
      setState(() { concurrencyReport = '请先填写接口地址、模型 ID 和 API Key。'; });
      return;
    }
    setState(() {
      benchmarkingConcurrency = true;
      concurrencyReport = '正在对当前配置的 ${config.model} 进行真实请求测试。每个并发档位都会消耗 API 额度…';
    });
    final llmConfig = config.toLlmConfig();
    final reports = <String>[];
    try {
      for (final level in [1, 2, 4]) {
        // During benchmarking, lift local per-key caps to the tested level so
        // this measures provider capacity rather than the user's current gate.
        final client = LlmClient(LlmConfig(
          baseUrl: llmConfig.baseUrl,
          model: llmConfig.model,
          apiKeys: llmConfig.apiKeys,
          provider: llmConfig.provider,
          region: llmConfig.region,
          apiKeyStartIndex: llmConfig.apiKeyStartIndex,
          apiKeyConcurrencyLimits: List<int>.filled(llmConfig.apiKeys.length, level),
        ));
        final watch = Stopwatch()..start();
        var succeeded = 0;
        var limited = 0;
        final errors = <String>[];
        await Future.wait([
          for (var i = 0; i < level; i++)
            () async {
              try {
                await client.translateBatch(
                  [{'source': 'Concurrency probe ${i + 1}: Hello, how are you?'}],
                  sourceLanguage: 'English',
                  targetLanguage: '简体中文',
                );
                succeeded++;
              } catch (error) {
                if (error is DioException && error.response?.statusCode == 429) {
                  limited++;
                }
                if (errors.length < 2) {
                  errors.add(error is DioException
                      ? ApiErrorFormatter.format(error, modelId: config.model)
                      : error.toString());
                }
              }
            }(),
        ]);
        watch.stop();
        reports.add('${level} 路：成功 $succeeded/$level，限流 $limited，耗时 ${watch.elapsedMilliseconds} ms');
        if (succeeded != level) {
          if (errors.isNotEmpty) reports.add(errors.join('\n'));
          break;
        }
      }
      var lastGood = 0;
      for (final line in reports) {
        final match = RegExp(r'^(\d+) 路：成功 (\d+)/(\d+)').firstMatch(line);
        if (match != null && match.group(2) == match.group(3)) {
          final level = int.tryParse(match.group(1)!) ?? 1;
          if (level > lastGood) lastGood = level;
        }
      }
      if (mounted) {
        setState(() {
          final recommended = lastGood > 0 ? lastGood : _suggestedConcurrency();
          concurrencyReport = [
            '模型：${config.model}',
            '服务商：${Uri.tryParse(config.baseUrl)?.host ?? config.provider}',
            ...reports,
            '建议并发：${lastGood > 0 ? '$recommended 路' : '暂未测出可用并发，先检查接口/Key/模型错误，再用 1 路重试。'}',
            '注意：本测试只测当前 Key、当前模型、当前时段；不同账号、模型版本和额度等级结果可能不同。',
          ].join('\n');
          if (lastGood > 0) {
            maxConcurrentBatches = recommended.clamp(1, 4).toInt();
            keyConcurrencyLimits = List.generate(_parseKeys().length, (i) {
              final enabled = i >= keyEnabled.length || keyEnabled[i];
              return enabled ? recommended.clamp(1, 4).toInt() :
                  (i < keyConcurrencyLimits.length ? keyConcurrencyLimits[i] : 2);
            });
          }
        });
      }
    } finally {
      if (mounted) setState(() => benchmarkingConcurrency = false);
    }
  }

  Future<void> _test() async {
    final config = _current();
    if (config.apiKeys.isEmpty) { setState(() { status = '请先填写 API Key'; statusOk = false; }); return; }
    setState(() { testing = true; status = '正在请求模型接口…'; statusOk = null; suggestedModelId = null; });
    try {
      final result = await LlmClient(config.toLlmConfig()).translateBatch(
        const [{'source': 'Hello'}], sourceLanguage: 'English', targetLanguage: '简体中文');
      if (mounted) setState(() { status = '连接成功，测试译文：${result.first}'; statusOk = true; });
    } on DioException catch (error) {
      final detail = ApiErrorFormatter.format(error, modelId: config.model);
      if (mounted) setState(() { status = '接口请求失败：$detail'; statusOk = false; suggestedModelId = ApiErrorFormatter.suggestedModel(error); });
    } catch (error) { if (mounted) setState(() { status = '测试失败：$error'; statusOk = false; }); }
    finally { if (mounted) setState(() => testing = false); }
  }

  @override void dispose() { base.dispose(); model.dispose(); keys.dispose(); keyNotes.dispose(); region.dispose(); profileName.dispose(); modelSearchController.dispose(); super.dispose(); }

  @override Widget build(BuildContext context) => ListView(padding: const EdgeInsets.all(20), children: [
    Text('设置', style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
    const SizedBox(height: 6), const Text('配置 OpenAI 兼容接口与本地翻译偏好。'),
    const SizedBox(height: 14),
    Card(child: ListTile(
      leading: const Icon(Icons.storage_outlined),
      title: const Text('存储空间管理'),
      subtitle: const Text('查看 APK 副本、提取资源和临时文件占用，并安全清理'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const StorageManagerPage())),
    )),
    const SizedBox(height: 12),
    Text('Agent 模型', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
    const SizedBox(height: 8),
    Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('Agent 使用独立的模型和 API Key。翻译任务继续使用上方翻译配置；Agent 可单独选择更强的模型处理分析和校对。', style: TextStyle(fontSize: 12)),
      const SizedBox(height: 10),
      DropdownButtonFormField<String>(
        value: agentProvider,
        decoration: const InputDecoration(labelText: 'Agent 服务商类型'),
        items: const [
          DropdownMenuItem(value: 'ai', child: Text('OpenAI 兼容 AI 接口')),
          DropdownMenuItem(value: 'custom', child: Text('自定义 OpenAI 兼容接口')),
        ],
        onChanged: loading || saving ? null : (value) => setState(() => agentProvider = value ?? 'ai'),
      ),
      const SizedBox(height: 10),
      TextField(controller: agentBase, enabled: !loading && !saving, decoration: const InputDecoration(labelText: 'Agent Base URL')),
      const SizedBox(height: 10),
      TextField(controller: agentKey, enabled: !loading && !saving && !fetchingAgentModels, obscureText: true, decoration: const InputDecoration(labelText: 'Agent API Key', hintText: '单独填写，不与翻译 Key 共用')),
      const SizedBox(height: 10),
      Row(children: [
        Expanded(child: TextField(controller: agentModel, enabled: !loading && !saving && !fetchingAgentModels, decoration: const InputDecoration(labelText: 'Agent 模型 ID', hintText: '例如 gemini-3.5-flash-lite'))),
        const SizedBox(width: 8),
        FilledButton.tonalIcon(
          onPressed: loading || saving || fetchingAgentModels ? null : _fetchAgentModels,
          icon: fetchingAgentModels ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.cloud_download_outlined),
          label: Text(fetchingAgentModels ? '拉取中' : '拉取模型'),
        ),
      ]),
      if (agentRemoteModels.isNotEmpty) ...[
        const SizedBox(height: 10),
        TextField(
          enabled: !loading && !saving,
          decoration: InputDecoration(
            labelText: '搜索 Agent 模型',
            hintText: '搜索 gemini、qwen、deepseek、free…',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: agentModelQuery.isEmpty ? null : IconButton(
              onPressed: () => setState(() => agentModelQuery = ''),
              icon: const Icon(Icons.close),
            ),
          ),
          onChanged: (value) => setState(() => agentModelQuery = value),
        ),
        const SizedBox(height: 8),
        Builder(builder: (context) {
          final query = agentModelQuery.trim().toLowerCase();
          final filtered = agentRemoteModels.where((item) =>
            query.isEmpty || '${item.id} ${item.name} ${item.ownedBy}'.toLowerCase().contains(query)
          ).toList();
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('已获取 ${agentRemoteModels.length} 个 · 匹配 ${filtered.length} 个', style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 4),
            if (filtered.isEmpty)
              const Text('没有匹配模型，请更换关键词。')
            else
              DropdownButtonFormField<String>(
                isExpanded: true,
                value: filtered.any((item) => item.id == agentModel.text.trim()) ? agentModel.text.trim() : null,
                decoration: const InputDecoration(labelText: '选择 Agent 模型'),
                items: filtered.map((item) => DropdownMenuItem(
                  value: item.id,
                  child: Text(item.displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
                )).toList(),
                onChanged: loading || saving ? null : (value) {
                  if (value != null) setState(() => agentModel.text = value);
                },
              ),
          ]);
        }),
      ],
      const SizedBox(height: 10),
      SizedBox(width: double.infinity, child: OutlinedButton.icon(
        onPressed: loading || saving || fetchingAgentModels ? null : _saveAgentModel,
        icon: const Icon(Icons.save_outlined),
        label: const Text('保存 Agent 模型'),
      )),
    ]))),
    const SizedBox(height: 18),
    Text('模型接口', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
    const SizedBox(height: 12),
    Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Text('已保存的配置', style: TextStyle(fontWeight: FontWeight.w700)),
      const SizedBox(height: 10),
      Row(children: [
        Expanded(child: DropdownButtonFormField<String>(
          value: profiles.any((item) => item.id == activeProfileId) ? activeProfileId : null,
          isExpanded: true,
          decoration: const InputDecoration(labelText: '切换接口配置'),
          items: profiles.map((item) => DropdownMenuItem(value: item.id, child: Text(item.name, overflow: TextOverflow.ellipsis))).toList(),
          onChanged: loading || saving ? null : _selectProfile,
        )),
        const SizedBox(width: 8),
        IconButton(tooltip: '删除当前配置', onPressed: loading || saving || profiles.length <= 1 ? null : _deleteProfile, icon: const Icon(Icons.delete_outline)),
      ]),
      const SizedBox(height: 8),
      TextField(controller: profileName, enabled: !loading && !saving, decoration: const InputDecoration(labelText: '配置名称', hintText: '例如：Gemini 免费 / 自建中转')),
      const SizedBox(height: 6),
      const Text('每套配置独立保存服务商、Base URL、模型、区域和 API Key。切换时会一并切换密钥，不会串用其他配置。', style: TextStyle(fontSize: 12)),
      const SizedBox(height: 8),
      SizedBox(width: double.infinity, child: OutlinedButton.icon(
        onPressed: loading || saving || fetchingModels ? null : _saveAsProfile,
        icon: const Icon(Icons.library_add_outlined),
        label: const Text('另存为新配置'),
      )),
    ]))),
    const SizedBox(height: 14),
    DropdownButtonFormField<String>(
      value: selectedPreset,
      decoration: const InputDecoration(labelText: '快速选择接口方案'),
      items: const [
        DropdownMenuItem(value: 'openrouter', child: Text('OpenRouter · :free 免费模型')),
        DropdownMenuItem(value: 'gemini', child: Text('Google Gemini · 免费资格需核实')),
        DropdownMenuItem(value: 'groq', child: Text('Groq · 开发者额度需核实')),
        DropdownMenuItem(value: 'sambanova', child: Text('SambaNova Cloud · 额度需核实')),
        DropdownMenuItem(value: 'deepseek', child: Text('DeepSeek · 付费 API')),
        DropdownMenuItem(value: 'qwen', child: Text('阿里云百炼 / 千问 · 国内直连')),
        DropdownMenuItem(value: 'siliconflow', child: Text('硅基流动 SiliconFlow · 国内直连')), 
        DropdownMenuItem(value: 'zhipu', child: Text('智谱 GLM-4-Flash · 国内直连')),
        DropdownMenuItem(value: 'google_translate', child: Text('Google Cloud Translation · 每月前 50 万字符免费')),
        DropdownMenuItem(value: 'bing_translate', child: Text('Microsoft Translator · F0 每月 200 万字符免费')),
        DropdownMenuItem(value: 'custom', child: Text('自定义 OpenAI 兼容接口')),
      ],
      onChanged: loading || saving ? null : _applyPreset,
    ),
    const SizedBox(height: 8),
    Text(provider == 'google_translate' ? '需要 Google Cloud 项目和 API Key；每月前 50 万字符免费，超出部分按量计费。标准机器翻译不支持注入游戏术语表。' : provider == 'bing_translate' ? '需要 Azure Translator F0 Key；每月免费 200 万字符，需填写资源区域。标准机器翻译不支持注入游戏术语表。' : selectedPreset == 'qwen' ? '国内直连接入：北京地域使用 dashscope.aliyuncs.com。百炼新用户部分模型可能有免费额度，但受地域、模型、账号资格和有效期限制；免费额度用完后可能转为按量计费，请在控制台开启“免费额度用完即停”。' : selectedPreset == 'siliconflow' ? '国内直连接入：硅基流动中国站 OpenAI 兼容 API，默认 Qwen/Qwen3-8B。请在模型价格页确认“免费”标记及账号资格（通常需实名认证）；不同模型的速率限制不同。' : selectedPreset == 'zhipu' ? '国内直连接入：智谱 BigModel OpenAI 兼容 API，默认 glm-4-flash。模型可用性、免费权益和并发额度以当前账号控制台为准，不保证所有账号永久免费。' : 'AI 免费方案仍需自行申请 API Key.当前内置 Gemini、OpenRouter、Groq、SambaNova 免费层模型提示；具体额度按账号和服务商实时政策为准。AI 模型可使用游戏术语表。', style: const TextStyle(fontSize: 12)),
    const SizedBox(height: 12),
    if (provider == 'bing_translate') ...[
      TextField(controller: region, enabled: !loading && !saving, decoration: const InputDecoration(labelText: 'Azure 资源区域（Region）', hintText: '例如 eastasia')),
      const SizedBox(height: 12),
    ],
    if (provider == 'ai' || provider == 'custom') TextField(controller: base, enabled: !loading && !saving, keyboardType: TextInputType.url, decoration: const InputDecoration(labelText: 'Base URL', hintText: 'https://api.example.com/v1')),
    if (provider == 'ai' || provider == 'custom') ...[
      const SizedBox(height: 12),
      Row(children: [
        Expanded(child: TextField(controller: model, enabled: !loading && !saving && !fetchingModels, decoration: const InputDecoration(labelText: '模型 ID', hintText: '例如 deepseek-flash'))),
        const SizedBox(width: 8),
        FilledButton.tonalIcon(
          onPressed: loading || saving || testing || fetchingModels ? null : _fetchModels,
          icon: fetchingModels ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.cloud_download_outlined),
          label: Text(fetchingModels ? '拉取中' : '拉取模型'),
        ),
      ]),
      if (remoteModels.isNotEmpty) ...[
        const SizedBox(height: 10),
        TextField(
          enabled: !loading && !saving,
          decoration: InputDecoration(
            labelText: '搜索模型名称或 ID',
            hintText: '输入 gemini、qwen、deepseek、free…',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: remoteModelQuery.isEmpty ? null : IconButton(
              tooltip: '清除搜索',
              onPressed: () { modelSearchController.clear(); setState(() => remoteModelQuery = ''); },
              icon: const Icon(Icons.close),
            ),
          ),
          controller: modelSearchController,
          onChanged: (value) => setState(() => remoteModelQuery = value),
        ),
        const SizedBox(height: 8),
        Builder(builder: (context) {
          final query = remoteModelQuery.trim().toLowerCase();
          final filtered = remoteModels.where((item) =>
            query.isEmpty || '${item.id} ${item.name} ${item.ownedBy}'.toLowerCase().contains(query)
          ).toList();
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('已发现 ${remoteModels.length} 个模型 · 当前显示 ${filtered.length} 个', style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 4),
            if (filtered.isEmpty)
              const Padding(padding: EdgeInsets.all(12), child: Text('没有匹配的模型，请更换关键词。'))
            else
              DropdownButtonFormField<String>(
                value: filtered.any((item) => item.id == model.text.trim()) ? model.text.trim() : null,
                isExpanded: true,
                decoration: const InputDecoration(labelText: '选择远端模型'),
                items: filtered.map((item) => DropdownMenuItem<String>(
                  value: item.id,
                  child: Row(children: [
                    Expanded(child: Text(item.displayName, overflow: TextOverflow.ellipsis)),
                    const SizedBox(width: 8),
                    Flexible(child: Text(_modelCostHint(item), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: _modelCostColor(_modelCostHint(item), Theme.of(context).colorScheme)))),
                  ]),
                )).toList(),
                onChanged: loading || saving ? null : (value) {
                  if (value == null) return;
                  setState(() { model.text = value; });
                },
              ),
          ]);
        }),
      ],
      const SizedBox(height: 6),
      const Text('模型列表只代表服务商返回了该模型 ID，不代表当前账号有调用权限或免费额度。OpenRouter :free 是免费路由标记；Gemini、Groq、SambaNova 的免费资格需按账号、地区、配额和服务商控制台确认。自建中转不继承上游免费资格。', style: TextStyle(fontSize: 12)),
    ],
    const SizedBox(height: 12),
    _buildApiKeyCards(),
    const SizedBox(height: 6),
    const Text('启用的 Key 按卡片顺序轮换；停用的 Key 会跳过。每张卡片可单独设置同时处理请求数（默认 2 路，可调 1–4 路），总并发仍受下方“并发批次数”限制。遇到 429 会按服务端 Retry-After 等待，重试时会继续轮换 Key。备注、启用状态、并发上限和顺序都会随当前配置保存。', style: TextStyle(fontSize: 12)),
    const SizedBox(height: 6), const Text('测试接口会实际发起一次翻译请求。免费额度和超额计费由服务商决定。', style: TextStyle(fontSize: 12)),
    const SizedBox(height: 12),
    Row(children: [Expanded(child: OutlinedButton(onPressed: loading || saving || testing || fetchingModels ? null : _test, child: Text(testing ? '测试中…' : '测试接口'))), const SizedBox(width: 10), Expanded(child: FilledButton(onPressed: loading || saving || fetchingModels ? null : _save, child: Text(saving ? '保存中…' : '安全保存')))]),
    if (status != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(status!, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: statusOk == false ? Theme.of(context).colorScheme.error : statusOk == true ? Colors.green : Theme.of(context).colorScheme.onSurfaceVariant))),
    if (suggestedModelId != null) Padding(
      padding: const EdgeInsets.only(top: 10),
      child: OutlinedButton.icon(
        onPressed: testing || saving ? null : () {
          final replacement = suggestedModelId!;
          setState(() {
            model.text = replacement;
            suggestedModelId = null;
            status = '已将当前配置的模型 ID 暂时切换为 $replacement。请重新测试；确认可用后再点「安全保存」。';
            statusOk = null;
          });
          _test();
        },
        icon: const Icon(Icons.swap_horiz),
        label: Text('切换到建议模型并重试：$suggestedModelId', maxLines: 2, overflow: TextOverflow.ellipsis),
      ),
    ),
    const SizedBox(height: 18),
    Text('翻译性能', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
    const SizedBox(height: 8),
    Card(child: Padding(
      padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [const Expanded(child: Text('并发批次数')), Text('$maxConcurrentBatches 路')]),
        Slider(
          value: maxConcurrentBatches.toDouble(), min: 1, max: 10, divisions: 9,
          label: '$maxConcurrentBatches 路',
          onChanged: loading || saving ? null : (value) => setState(() => maxConcurrentBatches = value.round()),
        ),
        Text('当前模型的保守起点：${_suggestedConcurrency()} 路。该值只是起步建议，不代表服务商承诺的并发上限。', style: const TextStyle(fontSize: 12)),
        const SizedBox(height: 4),
        const Text('实际并发同时受全局批次数和每张 Key 的并发上限约束。例：只有 1 张 Key 且它设为 1 路时，全局即使设为 4 路，实际也最多同时发送 1 个请求。', style: TextStyle(fontSize: 12)),
        const SizedBox(height: 6),
        Text(_concurrencyExplanation(), style: const TextStyle(fontSize: 12)),
        Align(alignment: Alignment.centerRight, child: TextButton(
          onPressed: loading || saving || benchmarkingConcurrency ? null : () => setState(() {
            final suggested = _suggestedConcurrency();
            maxConcurrentBatches = suggested;
            keyConcurrencyLimits = List.generate(_parseKeys().length, (i) {
              final enabled = i >= keyEnabled.length || keyEnabled[i];
              return enabled ? suggested : (i < keyConcurrencyLimits.length ? keyConcurrencyLimits[i] : 2);
            });
          }),
          child: const Text('应用保守建议值'),
        )),
        const SizedBox(height: 8),
        SizedBox(width: double.infinity, child: OutlinedButton.icon(
          onPressed: loading || saving || testing || benchmarkingConcurrency ? null : _benchmarkConcurrency,
          icon: benchmarkingConcurrency ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.speed),
          label: Text(benchmarkingConcurrency ? '真实并发测试中…' : '实测当前模型并发（消耗额度）'),
        )),
        if (concurrencyReport != null) ...[
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(10),
            ),
            child: SelectableText(concurrencyReport!, style: const TextStyle(fontSize: 12)),
          ),
        ],

        const SizedBox(height: 12),
        Row(children: [const Expanded(child: Text('每批文本条数')), Text('$batchSize 条')]),
        Slider(
          value: batchSize.toDouble(), min: 10, max: 50, divisions: 8,
          label: '$batchSize 条',
          onChanged: loading || saving ? null : (value) => setState(() => batchSize = value.round()),
        ),
        const Text('建议先从 20–30 条开始；若出现漏条、串行或截断，降低批次大小。', style: TextStyle(fontSize: 12)),
        const SizedBox(height: 12),
        Row(children: [const Expanded(child: Text('失败重试次数')), Text('$maxRetries 次')]),
        Slider(
          value: maxRetries.toDouble(), min: 0, max: 3, divisions: 3,
          label: '$maxRetries 次',
          onChanged: loading || saving ? null : (value) => setState(() => maxRetries = value.round()),
        ),
        const Text('术语按句筛选：每条 AI 请求只附带当前句实际命中的术语，不会把其他句子的术语混入提示词。整句精确命中术语表时直接使用固定译文。', style: TextStyle(fontSize: 12)),
        const Text('当前采用结构校验（返回条数、占位符恢复），不会额外调用 AI 对全部译文做第二轮逐条校验。失败批次才会按设置重试或自动拆小。', style: TextStyle(fontSize: 12)),
      ]),
    )),
    const SizedBox(height: 18),
    const SizedBox(height: 22),
    Card(child: Column(children: const [ListTile(leading: Icon(Icons.security_outlined), title: Text('密钥安全'), subtitle: Text('API Key 使用 flutter_secure_storage，通过 Android Keystore 保护。')), Divider(height: 1), ListTile(leading: Icon(Icons.palette_outlined), title: Text('外观'), subtitle: Text('跟随系统深色 / 浅色模式')), Divider(height: 1), ListTile(leading: Icon(Icons.info_outline), title: Text('版本'), subtitle: Text('GameTranslator AI · 0.1.0 · 开发中'))])),
  ]);

}

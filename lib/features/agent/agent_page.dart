import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/agent/game_translation_agent.dart';
import '../../core/storage/storage_providers.dart';
import '../../core/translation/llm_client.dart';
import '../projects/project_session.dart';

class AgentPage extends ConsumerStatefulWidget {
  const AgentPage({super.key, this.onStartTranslation});
  final Future<void> Function()? onStartTranslation;

  @override
  ConsumerState<AgentPage> createState() => _AgentPageState();
}

class _AgentPageState extends ConsumerState<AgentPage> {
  final _controller = TextEditingController();
  final _scrollController = ScrollController();
  final List<_AgentMessage> _messages = [];
  AgentMode _mode = AgentMode.assisted;
  bool _sending = false;
  int _callsThisSession = 0;
  final String _agentTaskId = 'agent-${DateTime.now().microsecondsSinceEpoch}';
  String _modelLabel = '读取模型配置中…';

  @override
  void initState() {
    super.initState();
    _loadModelLabel();
  }

  @override
  void dispose() {
    _controller.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _loadModelLabel() async {
    try {
      final settings = await ref.read(settingsRepositoryProvider).load();
      if (!mounted) return;
      setState(() => _modelLabel = '${settings.model} · ${settings.provider}');
    } catch (_) {
      if (mounted) setState(() => _modelLabel = '模型配置不可用');
    }
  }

  Future<AgentProjectContext> _loadContext() async {
    final session = ref.read(projectSessionProvider);
    final glossaryRepository = ref.read(glossaryRepositoryProvider);
    await glossaryRepository.ensureBuiltInTerms();
    return AgentProjectContext(
      projectName: session.project?.name,
      engineName: session.project?.engineName,
      entries: session.entries,
      glossary: await glossaryRepository.load(),
    );
  }

  void _addMessage(String text, {required bool user, bool error = false}) {
    setState(() => _messages.add(_AgentMessage(text: text, user: user, error: error)));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _recordAgentEvent(String event, String message) async {
    final project = ref.read(projectSessionProvider).project;
    if (project == null) return;
    try {
      final projectId = ref.read(entryRepositoryProvider).projectIdFor(project.rootUri);
      await ref.read(taskLogRepositoryProvider).add(
        taskId: _agentTaskId,
        projectId: projectId,
        projectName: project.name,
        event: event,
        message: message,
      );
      ref.invalidate(taskLogsProvider(projectId));
    } catch (_) {
      // Agent audit logging is best-effort.
    }
  }

  Future<void> _send() async {
    final message = _controller.text.trim();
    if (message.isEmpty || _sending) return;
    final command = message.replaceAll(RegExp(r'\s+'), '');
    if (const {'开始翻译', '请开始翻译', '帮我开始翻译', '启动翻译', '请启动翻译', '翻译当前项目'}.contains(command)) {
      _controller.clear();
      _addMessage(message, user: true);
      await _requestTranslation();
      return;
    }
    if (const {'检查术语', '检查术语表', '本地术语检查', '运行术语检查', '请检查术语'}.contains(command)) {
      _controller.clear();
      _addMessage(message, user: true);
      await _runLocalAudit();
      return;
    }
    if (const {'AI校对', '抽查校对', 'AI抽查校对', '校对当前项目', '请AI校对'}.contains(command)) {
      _controller.clear();
      _addMessage(message, user: true);
      await _runAiProofread();
      return;
    }
    if (_callsThisSession >= 30) {
      _addMessage('本次 Agent 会话已达到 30 次模型调用上限。请新建会话或稍后继续，避免意外消耗额度。', user: false, error: true);
      return;
    }
    _controller.clear();
    _addMessage(message, user: true);
    setState(() => _sending = true);
    try {
      final settingsRepository = ref.read(settingsRepositoryProvider);
      final settings = await settingsRepository.load();
      if (settings.apiKeys.isEmpty) throw StateError('请先到「设置」配置 AI 模型 API Key。');
      if (settings.provider == 'google_translate' || settings.provider == 'bing_translate') {
        throw StateError('当前选择的是免费直译接口，不支持 Agent 对话。请切换到 AI 模型配置。');
      }
      final profiles = await settingsRepository.loadProfiles();
      final fallback = profiles
          .where((profile) =>
              profile.settings.apiKeys.isNotEmpty &&
              (profile.settings.provider == 'ai' || profile.settings.provider == 'custom') &&
              (profile.settings.baseUrl != settings.baseUrl ||
                  profile.settings.model != settings.model ||
                  profile.settings.apiKeys.join() != settings.apiKeys.join()))
          .map((profile) => LlmClient(profile.settings.toLlmConfig()))
          .toList();
      final projectContext = await _loadContext();
      final agent = GameTranslationAgent(LlmClient(settings.toLlmConfig(), fallbackClients: fallback));
      final previousMessages = _messages.take(_messages.length - 1).toList();
      final history = previousMessages
          .skip((previousMessages.length - 8).clamp(0, previousMessages.length))
          .map((item) {
        final clipped = item.text.length > 1500 ? '${item.text.substring(0, 1500)}…' : item.text;
        return '${item.user ? '用户' : 'Agent'}：$clipped';
      }).toList();
      final response = await agent.respond(
        message: message,
        context: projectContext,
        mode: _mode,
        conversationHistory: history,
      );
      _callsThisSession++;
      await _recordAgentEvent('agent_chat', 'Agent 对话完成；模式：${_mode.label}；模型：${settings.model}。');
      _addMessage(response, user: false);
    } catch (error) {
      await _recordAgentEvent('agent_error', 'Agent 调用失败：$error');
      _addMessage('Agent 调用失败：$error', user: false, error: true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _requestTranslation() async {
    if (_sending) return;
    final session = ref.read(projectSessionProvider);
    if (session.project == null || session.entries.isEmpty) {
      _addMessage('还没有可翻译的游戏文本。请先到「项目」页面导入游戏并提取文本。', user: false, error: true);
      return;
    }
    final pending = session.entries.where((entry) => entry.target?.trim().isNotEmpty != true).length;
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('确认启动翻译任务'),
        content: Text('项目：${session.project!.name}\n引擎：${session.project!.engineName}\n文本总数：${session.entries.length}\n待翻译：$pending 条\n\n将使用「翻译」页面当前的语言、模型、并发和缓存设置。已完成条目会自动跳过。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('确认并开始')),
        ],
      ),
    );
    if (approved != true || !mounted) return;
    _addMessage('已确认启动翻译任务。我会调用现有翻译流水线；每批结果仍按原有机制保存，写回游戏目录仍需单独确认。', user: false);
    await _recordAgentEvent('agent_translation_requested', '用户确认由 Agent 启动现有翻译流水线。');
    await widget.onStartTranslation?.call();
  }

  Future<void> _runAiProofread() async {
    if (_sending) return;
    if (_callsThisSession >= 30) {
      _addMessage('本次 Agent 会话已达到 30 次模型调用上限。请新建会话后再进行 AI 校对。', user: false, error: true);
      return;
    }
    final projectRootAtStart = ref.read(projectSessionProvider).project?.rootUri;
    if (projectRootAtStart == null) {
      _addMessage('请先选择一个游戏项目，再运行 AI 校对。', user: false, error: true);
      return;
    }
    setState(() => _sending = true);
    try {
      final projectContext = await _loadContext();
      final findings = await projectContext.qualityCandidates(limit: 20, scanLimit: 5000);
      if (findings.isEmpty) {
        _addMessage('本地规则没有筛出明显风险文本。没有命中不代表所有译文都完美。', user: false);
        return;
      }
      final approved = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('确认 AI 抽查校对'),
          content: Text('本地规则从最多 5000 条已翻译文本中筛出 ${findings.length} 条可疑译文。只会发送这些条目的原文、译文和必要上下文，不会上传整个项目。AI 建议会先预览，不会自动修改。\n\n是否继续？'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('开始校对')),
          ],
        ),
      );
      if (approved != true || !mounted) return;
      final settingsRepository = ref.read(settingsRepositoryProvider);
      final settings = await settingsRepository.load();
      if (settings.apiKeys.isEmpty) throw StateError('请先配置 AI 模型 API Key。');
      if (settings.provider == 'google_translate' || settings.provider == 'bing_translate') {
        throw StateError('当前免费直译接口不支持 AI 校对，请切换到 AI 模型。');
      }
      final profiles = await settingsRepository.loadProfiles();
      final fallback = profiles
          .where((profile) =>
              profile.settings.apiKeys.isNotEmpty &&
              (profile.settings.provider == 'ai' || profile.settings.provider == 'custom') &&
              (profile.settings.baseUrl != settings.baseUrl ||
                  profile.settings.model != settings.model ||
                  profile.settings.apiKeys.join() != settings.apiKeys.join()))
          .map((profile) => LlmClient(profile.settings.toLlmConfig()))
          .toList();
      final agent = GameTranslationAgent(LlmClient(settings.toLlmConfig(), fallbackClients: fallback));
      final suggestions = await agent.proofread(findings: findings, mode: _mode);
      _callsThisSession++;
      await _recordAgentEvent('agent_ai_proofread', 'AI 抽查校对完成；候选：${findings.length}；有效建议：${suggestions.length}；模型：${settings.model}。');
      if (suggestions.isEmpty) {
        _addMessage('AI 校对完成，没有返回通过安全检查的修改建议。没有改动任何译文。', user: false);
        return;
      }
      final selectedIds = suggestions.map((item) => item.entry.id).toSet();
      final selected = await showDialog<Set<String>>(
        context: context,
        builder: (dialogContext) {
          var checked = Set<String>.from(selectedIds);
          return StatefulBuilder(
            builder: (dialogContext, setDialogState) => AlertDialog(
              title: Text('校对建议（${suggestions.length} 条）'),
              content: SizedBox(
                width: double.maxFinite,
                height: MediaQuery.sizeOf(dialogContext).height * 0.58,
                child: ListView(
                  children: [
                    const Text('逐条检查建议。未勾选的条目不会应用。应用后只更新应用内译文记录，不会直接覆盖游戏文件。'),
                    const SizedBox(height: 8),
                    for (final suggestion in suggestions)
                      Card(
                        child: CheckboxListTile(
                          value: checked.contains(suggestion.entry.id),
                          onChanged: (value) => setDialogState(() {
                            if (value == true) {
                              checked.add(suggestion.entry.id);
                            } else {
                              checked.remove(suggestion.entry.id);
                            }
                          }),
                          controlAffinity: ListTileControlAffinity.leading,
                          title: Text('${suggestion.issue} · ${suggestion.entry.file}'),
                          subtitle: Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('原文：${suggestion.entry.source}'),
                                Text('当前：${suggestion.entry.target ?? ''}'),
                                Text('建议：${suggestion.suggestedTranslation}', style: const TextStyle(fontWeight: FontWeight.w600)),
                                if (suggestion.explanation.isNotEmpty) Text('原因：${suggestion.explanation}'),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              actions: [
                TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('取消')),
                FilledButton(
                  onPressed: checked.isEmpty ? null : () => Navigator.pop(dialogContext, checked),
                  child: Text('应用选中（${checked.length}）'),
                ),
              ],
            ),
          );
        },
      );
      if (selected == null || selected.isEmpty || !mounted) {
        _addMessage('已取消应用校对建议，没有修改译文。', user: false);
        return;
      }
      final session = ref.read(projectSessionProvider);
      final project = session.project;
      if (project == null || project.rootUri != projectRootAtStart) throw StateError('当前项目已切换，无法应用这批建议。');
      final suggestionById = {for (final item in suggestions) item.entry.id: item};
      final updates = <TranslationEntry>[];
      final updatedSessionEntries = session.entries.map((entry) {
        if (!selected.contains(entry.id)) return entry;
        final suggestion = suggestionById[entry.id];
        if (suggestion == null ||
            entry.source != suggestion.entry.source ||
            entry.target != suggestion.entry.target) {
          return entry;
        }
        final updated = entry.copyWith(
          target: suggestion.suggestedTranslation,
          status: EntryStatus.edited,
        );
        updates.add(updated);
        return updated;
      }).toList();
      if (updates.isEmpty) {
        _addMessage('项目内容在校对期间发生变化，未应用过期建议。请重新运行校对。', user: false, error: true);
        return;
      }
      final repository = ref.read(entryRepositoryProvider);
      final projectId = repository.projectIdFor(project.rootUri);
      await repository.saveEntries(projectId, updates);
      ref.read(projectSessionProvider.notifier).updateEntries(updatedSessionEntries);
      await _recordAgentEvent('agent_proofread_applied', '用户确认应用 AI 校对建议；已更新 ${updates.length} 条应用内译文记录。');
      _addMessage('已应用 ${updates.length} 条校对建议到应用内译文记录。游戏原文件没有被覆盖；如需生成游戏文件，请到翻译/导出流程继续操作。', user: false);
    } catch (error) {
      await _recordAgentEvent('agent_ai_proofread_error', 'AI 抽查校对失败：$error');
      _addMessage('AI 抽查校对失败：$error', user: false, error: true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _runLocalAudit() async {
    if (_sending) return;
    setState(() => _sending = true);
    try {
      final context = await _loadContext();
      final audit = context.glossaryAudit();
      await _recordAgentEvent('agent_glossary_audit', '完成本地术语检查。');
      _addMessage('本地术语检查\n$audit', user: false);
    } catch (error) {
      _addMessage('本地检查失败：$error', user: false, error: true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  void _newChat() {
    setState(() {
      _messages.clear();
      _callsThisSession = 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final session = ref.watch(projectSessionProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('GameTranslator Agent'),
            Text('游戏翻译智能助手', style: TextStyle(fontSize: 11, fontWeight: FontWeight.normal)),
          ],
        ),
        actions: [
          IconButton(
            tooltip: '新会话',
            onPressed: _sending ? null : _newChat,
            icon: const Icon(Icons.add_comment_outlined),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        CircleAvatar(
                          backgroundColor: theme.colorScheme.primaryContainer,
                          child: Icon(Icons.smart_toy_outlined, color: theme.colorScheme.onPrimaryContainer),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('游戏翻译助手', style: TextStyle(fontWeight: FontWeight.w700)),
                              Text(_modelLabel, maxLines: 1, overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                            ],
                          ),
                        ),
                        Chip(label: Text('$_callsThisSession / 30 次')),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(
                      session.project == null
                          ? '尚未选择游戏项目。你仍然可以询问翻译、引擎和术语相关问题。'
                          : '${session.project!.name} · ${session.project!.engineName} · ${session.entries.length} 条文本',
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 10),
                    SegmentedButton<AgentMode>(
                      segments: const [
                        ButtonSegment(value: AgentMode.fast, label: Text('极速')),
                        ButtonSegment(value: AgentMode.assisted, label: Text('辅助')),
                        ButtonSegment(value: AgentMode.deep, label: Text('深度')),
                      ],
                      selected: {_mode},
                      onSelectionChanged: _sending ? null : (value) => setState(() => _mode = value.first),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                ActionChip(
                  avatar: const Icon(Icons.folder_open, size: 17),
                  label: const Text('分析当前项目'),
                  onPressed: _sending ? null : () {
                    _controller.text = '请分析当前项目的引擎、文本数量、翻译进度和潜在风险。';
                    _send();
                  },
                ),
                ActionChip(
                  avatar: const Icon(Icons.play_circle_outline, size: 17),
                  label: const Text('开始翻译当前项目'),
                  onPressed: _sending ? null : _requestTranslation,
                ),
                ActionChip(
                  avatar: const Icon(Icons.fact_check_outlined, size: 17),
                  label: const Text('AI 抽查校对'),
                  onPressed: _sending ? null : _runAiProofread,
                ),
                ActionChip(
                  avatar: const Icon(Icons.spellcheck, size: 17),
                  label: const Text('本地术语检查'),
                  onPressed: _sending ? null : _runLocalAudit,
                ),
                ActionChip(
                  avatar: const Icon(Icons.rule_folder_outlined, size: 17),
                  label: const Text('翻译质量建议'),
                  onPressed: _sending ? null : () {
                    _controller.text = '请根据当前项目样例，检查译文质量、语气、漏译和控制符风险，并给出优先级建议。';
                    _send();
                  },
                ),
              ],
            ),
          ),
          const Divider(height: 12),
          Expanded(
            child: _messages.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(28),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.smart_toy_outlined, size: 52, color: theme.colorScheme.primary),
                          const SizedBox(height: 12),
                          Text('让 Agent 帮你处理游戏翻译', style: theme.textTheme.titleMedium),
                          const SizedBox(height: 8),
                          Text('可以分析项目、解释错误、检查术语和评估译文。当前版本不会擅自修改游戏文件。',
                              textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
                        ],
                      ),
                    ),
                  )
                : ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
                    itemCount: _messages.length + (_sending ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (_sending && index == _messages.length) {
                        return const Padding(
                          padding: EdgeInsets.all(12),
                          child: Row(children: [SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)), SizedBox(width: 10), Text('Agent 正在分析…')]),
                        );
                      }
                      final item = _messages[index];
                      return Align(
                        alignment: item.user ? Alignment.centerRight : Alignment.centerLeft,
                        child: Container(
                          constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .88),
                          margin: const EdgeInsets.symmetric(vertical: 5),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: item.user
                                ? theme.colorScheme.primaryContainer
                                : item.error ? theme.colorScheme.errorContainer : theme.colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: SelectableText(item.text),
                        ),
                      );
                    },
                  ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      minLines: 1,
                      maxLines: 5,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _send(),
                      decoration: const InputDecoration(
                        hintText: '让 Agent 做什么…',
                        border: OutlineInputBorder(),
                        contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    onPressed: _sending ? null : _send,
                    icon: _sending
                        ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.send),
                    iconSize: 24,
                    style: IconButton.styleFrom(padding: const EdgeInsets.all(16)),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AgentMessage {
  const _AgentMessage({required this.text, required this.user, this.error = false});
  final String text;
  final bool user;
  final bool error;
}
,
      r'^(请|帮我)?翻译当前项目[。！!]*
      _addMessage('本次 Agent 会话已达到 30 次模型调用上限。请新建会话或稍后继续，避免意外消耗额度。', user: false, error: true);
      return;
    }
    _controller.clear();
    _addMessage(message, user: true);
    setState(() => _sending = true);
    try {
      final settingsRepository = ref.read(settingsRepositoryProvider);
      final settings = await settingsRepository.load();
      if (settings.apiKeys.isEmpty) throw StateError('请先到「设置」配置 AI 模型 API Key。');
      if (settings.provider == 'google_translate' || settings.provider == 'bing_translate') {
        throw StateError('当前选择的是免费直译接口，不支持 Agent 对话。请切换到 DeepSeek、Gemini、Qwen 等 AI 模型配置。');
      }
      final profiles = await settingsRepository.loadProfiles();
      final fallback = profiles
          .where((profile) =>
              profile.settings.apiKeys.isNotEmpty &&
              (profile.settings.provider == 'ai' || profile.settings.provider == 'custom') &&
              (profile.settings.baseUrl != settings.baseUrl ||
                  profile.settings.model != settings.model ||
                  profile.settings.apiKeys.join() != settings.apiKeys.join()))
          .map((profile) => LlmClient(profile.settings.toLlmConfig()))
          .toList();
      final context = await _loadContext();
      final agent = GameTranslationAgent(LlmClient(settings.toLlmConfig(), fallbackClients: fallback));
      final previousMessages = _messages.take(_messages.length - 1).toList();
      final history = previousMessages.skip((previousMessages.length - 8).clamp(0, previousMessages.length)).map((item) {
        final clipped = item.text.length > 1500 ? '${item.text.substring(0, 1500)}…' : item.text;
        return '${item.user ? '用户' : 'Agent'}：$clipped';
      }).toList();
      final response = await agent.respond(message: message, context: context, mode: _mode, conversationHistory: history);
      _callsThisSession++;
      await _recordAgentEvent('agent_chat', 'Agent 对话完成；模式：${_mode.label}；模型：${settings.model}。');
      _addMessage(response, user: false);
    } catch (error) {
      await _recordAgentEvent('agent_error', 'Agent 调用失败：$error');
      _addMessage('Agent 调用失败：$error', user: false, error: true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _requestTranslation() async {
    if (_sending) return;
    final session = ref.read(projectSessionProvider);
    if (session.project == null || session.entries.isEmpty) {
      _addMessage('还没有可翻译的游戏文本。请先到「项目」页面导入游戏并提取文本。', user: false, error: true);
      return;
    }
    final pending = session.entries.where((entry) => entry.target?.trim().isNotEmpty != true).length;
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('确认启动翻译任务'),
        content: Text('项目：${session.project!.name}\n引擎：${session.project!.engineName}\n文本总数：${session.entries.length}\n待翻译：$pending 条\n\n将使用「翻译」页面当前的语言、模型、并发和缓存设置。已完成条目会自动跳过。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('确认并开始')),
        ],
      ),
    );
    if (approved != true || !mounted) return;
    _addMessage('已确认启动翻译任务。我会调用现有翻译流水线；每批结果仍按原有机制保存，写回游戏目录仍需单独确认。', user: false);
    await _recordAgentEvent('agent_translation_requested', '用户确认由 Agent 启动现有翻译流水线。');
    await widget.onStartTranslation?.call();
  }

  Future<void> _runAiProofread() async {
    if (_sending) return;
    try {
      final projectContext = await _loadContext();
      final findings = projectContext.qualityCandidates(limit: 20);
      if (findings.isEmpty) {
        _addMessage('本地规则没有筛出明显风险文本。可以先运行本地术语检查；没有命中不代表所有译文都完美。', user: false);
        return;
      }
      final approved = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('确认 AI 抽查校对'),
          content: Text('本地规则筛出 ${findings.length} 条可疑译文（最多 20 条）。将只把这些条目的原文、译文和必要上下文发送给当前 AI 模型，不会上传整个项目，也不会自动修改译文。\n\n是否继续？'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('开始校对')),
          ],
        ),
      );
      if (approved != true || !mounted) return;
      setState(() => _sending = true);
      final settingsRepository = ref.read(settingsRepositoryProvider);
      final settings = await settingsRepository.load();
      if (settings.apiKeys.isEmpty) throw StateError('请先配置 AI 模型 API Key。');
      if (settings.provider == 'google_translate' || settings.provider == 'bing_translate') {
        throw StateError('当前免费直译接口不支持 AI 校对，请切换到 AI 模型。');
      }
      final profiles = await settingsRepository.loadProfiles();
      final fallback = profiles
          .where((profile) =>
              profile.settings.apiKeys.isNotEmpty &&
              (profile.settings.provider == 'ai' || profile.settings.provider == 'custom') &&
              (profile.settings.baseUrl != settings.baseUrl ||
                  profile.settings.model != settings.model ||
                  profile.settings.apiKeys.join() != settings.apiKeys.join()))
          .map((profile) => LlmClient(profile.settings.toLlmConfig()))
          .toList();
      final agent = GameTranslationAgent(LlmClient(settings.toLlmConfig(), fallbackClients: fallback));
      final report = await agent.proofread(findings: findings, mode: _mode);
      _callsThisSession++;
      await _recordAgentEvent('agent_ai_proofread', 'AI 抽查校对完成；抽查条数：${findings.length}；模型：${settings.model}。');
      _addMessage('AI 抽查校对结果（仅报告，未修改原文）：\n$report', user: false);
    } catch (error) {
      await _recordAgentEvent('agent_ai_proofread_error', 'AI 抽查校对失败：$error');
      _addMessage('AI 抽查校对失败：$error', user: false, error: true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _runLocalAudit() async {
    if (_sending) return;
    setState(() => _sending = true);
    try {
      final context = await _loadContext();
      final audit = context.glossaryAudit();
      await _recordAgentEvent('agent_glossary_audit', '完成本地术语检查。');
      _addMessage('本地术语检查\n$audit', user: false);
    } catch (error) {
      _addMessage('本地检查失败：$error', user: false, error: true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  void _newChat() {
    setState(() {
      _messages.clear();
      _callsThisSession = 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final session = ref.watch(projectSessionProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('GameTranslator Agent'),
            Text('游戏翻译智能助手', style: TextStyle(fontSize: 11, fontWeight: FontWeight.normal)),
          ],
        ),
        actions: [
          IconButton(
            tooltip: '新会话',
            onPressed: _sending ? null : _newChat,
            icon: const Icon(Icons.add_comment_outlined),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        CircleAvatar(
                          backgroundColor: theme.colorScheme.primaryContainer,
                          child: Icon(Icons.smart_toy_outlined, color: theme.colorScheme.onPrimaryContainer),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('游戏翻译助手', style: TextStyle(fontWeight: FontWeight.w700)),
                              Text(_modelLabel, maxLines: 1, overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                            ],
                          ),
                        ),
                        Chip(label: Text('$_callsThisSession / 30 次')),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(
                      session.project == null
                          ? '尚未选择游戏项目。你仍然可以询问翻译、引擎和术语相关问题。'
                          : '${session.project!.name} · ${session.project!.engineName} · ${session.entries.length} 条文本',
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 10),
                    SegmentedButton<AgentMode>(
                      segments: const [
                        ButtonSegment(value: AgentMode.fast, label: Text('极速')),
                        ButtonSegment(value: AgentMode.assisted, label: Text('辅助')),
                        ButtonSegment(value: AgentMode.deep, label: Text('深度')),
                      ],
                      selected: {_mode},
                      onSelectionChanged: _sending ? null : (value) => setState(() => _mode = value.first),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                ActionChip(
                  avatar: const Icon(Icons.folder_open, size: 17),
                  label: const Text('分析当前项目'),
                  onPressed: _sending ? null : () {
                    _controller.text = '请分析当前项目的引擎、文本数量、翻译进度和潜在风险。';
                    _send();
                  },
                ),
                ActionChip(
                  avatar: const Icon(Icons.play_circle_outline, size: 17),
                  label: const Text('开始翻译当前项目'),
                  onPressed: _sending ? null : _requestTranslation,
                ),
                ActionChip(
                  avatar: const Icon(Icons.fact_check_outlined, size: 17),
                  label: const Text('AI 抽查校对'),
                  onPressed: _sending ? null : _runAiProofread,
                ),
                ActionChip(
                  avatar: const Icon(Icons.spellcheck, size: 17),
                  label: const Text('本地术语检查'),
                  onPressed: _sending ? null : _runLocalAudit,
                ),
                ActionChip(
                  avatar: const Icon(Icons.rule_folder_outlined, size: 17),
                  label: const Text('翻译质量建议'),
                  onPressed: _sending ? null : () {
                    _controller.text = '请根据当前项目样例，检查译文质量、语气、漏译和控制符风险，并给出优先级建议。';
                    _send();
                  },
                ),
              ],
            ),
          ),
          const Divider(height: 12),
          Expanded(
            child: _messages.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(28),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.smart_toy_outlined, size: 52, color: theme.colorScheme.primary),
                          const SizedBox(height: 12),
                          Text('让 Agent 帮你处理游戏翻译', style: theme.textTheme.titleMedium),
                          const SizedBox(height: 8),
                          Text('可以分析项目、解释错误、检查术语和评估译文。当前版本不会擅自修改游戏文件。',
                              textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
                        ],
                      ),
                    ),
                  )
                : ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
                    itemCount: _messages.length + (_sending ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (_sending && index == _messages.length) {
                        return const Padding(
                          padding: EdgeInsets.all(12),
                          child: Row(children: [SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)), SizedBox(width: 10), Text('Agent 正在分析…')]),
                        );
                      }
                      final item = _messages[index];
                      return Align(
                        alignment: item.user ? Alignment.centerRight : Alignment.centerLeft,
                        child: Container(
                          constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .88),
                          margin: const EdgeInsets.symmetric(vertical: 5),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: item.user
                                ? theme.colorScheme.primaryContainer
                                : item.error ? theme.colorScheme.errorContainer : theme.colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: SelectableText(item.text),
                        ),
                      );
                    },
                  ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      minLines: 1,
                      maxLines: 5,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _send(),
                      decoration: const InputDecoration(
                        hintText: '让 Agent 做什么…',
                        border: OutlineInputBorder(),
                        contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    onPressed: _sending ? null : _send,
                    icon: _sending
                        ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.send),
                    iconSize: 24,
                    style: IconButton.styleFrom(padding: const EdgeInsets.all(16)),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AgentMessage {
  const _AgentMessage({required this.text, required this.user, this.error = false});
  final String text;
  final bool user;
  final bool error;
}
,
    ])) {
      _controller.clear();
      _addMessage(message, user: true);
      await _requestTranslation();
      return;
    }
    if (_isExplicitCommand(message, [
      r'^(请|帮我)?(运行|执行)?(本地)?术语检查[。！!]*
      _addMessage('本次 Agent 会话已达到 30 次模型调用上限。请新建会话或稍后继续，避免意外消耗额度。', user: false, error: true);
      return;
    }
    _controller.clear();
    _addMessage(message, user: true);
    setState(() => _sending = true);
    try {
      final settingsRepository = ref.read(settingsRepositoryProvider);
      final settings = await settingsRepository.load();
      if (settings.apiKeys.isEmpty) throw StateError('请先到「设置」配置 AI 模型 API Key。');
      if (settings.provider == 'google_translate' || settings.provider == 'bing_translate') {
        throw StateError('当前选择的是免费直译接口，不支持 Agent 对话。请切换到 DeepSeek、Gemini、Qwen 等 AI 模型配置。');
      }
      final profiles = await settingsRepository.loadProfiles();
      final fallback = profiles
          .where((profile) =>
              profile.settings.apiKeys.isNotEmpty &&
              (profile.settings.provider == 'ai' || profile.settings.provider == 'custom') &&
              (profile.settings.baseUrl != settings.baseUrl ||
                  profile.settings.model != settings.model ||
                  profile.settings.apiKeys.join() != settings.apiKeys.join()))
          .map((profile) => LlmClient(profile.settings.toLlmConfig()))
          .toList();
      final context = await _loadContext();
      final agent = GameTranslationAgent(LlmClient(settings.toLlmConfig(), fallbackClients: fallback));
      final previousMessages = _messages.take(_messages.length - 1).toList();
      final history = previousMessages.skip((previousMessages.length - 8).clamp(0, previousMessages.length)).map((item) {
        final clipped = item.text.length > 1500 ? '${item.text.substring(0, 1500)}…' : item.text;
        return '${item.user ? '用户' : 'Agent'}：$clipped';
      }).toList();
      final response = await agent.respond(message: message, context: context, mode: _mode, conversationHistory: history);
      _callsThisSession++;
      await _recordAgentEvent('agent_chat', 'Agent 对话完成；模式：${_mode.label}；模型：${settings.model}。');
      _addMessage(response, user: false);
    } catch (error) {
      await _recordAgentEvent('agent_error', 'Agent 调用失败：$error');
      _addMessage('Agent 调用失败：$error', user: false, error: true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _requestTranslation() async {
    if (_sending) return;
    final session = ref.read(projectSessionProvider);
    if (session.project == null || session.entries.isEmpty) {
      _addMessage('还没有可翻译的游戏文本。请先到「项目」页面导入游戏并提取文本。', user: false, error: true);
      return;
    }
    final pending = session.entries.where((entry) => entry.target?.trim().isNotEmpty != true).length;
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('确认启动翻译任务'),
        content: Text('项目：${session.project!.name}\n引擎：${session.project!.engineName}\n文本总数：${session.entries.length}\n待翻译：$pending 条\n\n将使用「翻译」页面当前的语言、模型、并发和缓存设置。已完成条目会自动跳过。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('确认并开始')),
        ],
      ),
    );
    if (approved != true || !mounted) return;
    _addMessage('已确认启动翻译任务。我会调用现有翻译流水线；每批结果仍按原有机制保存，写回游戏目录仍需单独确认。', user: false);
    await _recordAgentEvent('agent_translation_requested', '用户确认由 Agent 启动现有翻译流水线。');
    await widget.onStartTranslation?.call();
  }

  Future<void> _runAiProofread() async {
    if (_sending) return;
    try {
      final projectContext = await _loadContext();
      final findings = projectContext.qualityCandidates(limit: 20);
      if (findings.isEmpty) {
        _addMessage('本地规则没有筛出明显风险文本。可以先运行本地术语检查；没有命中不代表所有译文都完美。', user: false);
        return;
      }
      final approved = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('确认 AI 抽查校对'),
          content: Text('本地规则筛出 ${findings.length} 条可疑译文（最多 20 条）。将只把这些条目的原文、译文和必要上下文发送给当前 AI 模型，不会上传整个项目，也不会自动修改译文。\n\n是否继续？'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('开始校对')),
          ],
        ),
      );
      if (approved != true || !mounted) return;
      setState(() => _sending = true);
      final settingsRepository = ref.read(settingsRepositoryProvider);
      final settings = await settingsRepository.load();
      if (settings.apiKeys.isEmpty) throw StateError('请先配置 AI 模型 API Key。');
      if (settings.provider == 'google_translate' || settings.provider == 'bing_translate') {
        throw StateError('当前免费直译接口不支持 AI 校对，请切换到 AI 模型。');
      }
      final profiles = await settingsRepository.loadProfiles();
      final fallback = profiles
          .where((profile) =>
              profile.settings.apiKeys.isNotEmpty &&
              (profile.settings.provider == 'ai' || profile.settings.provider == 'custom') &&
              (profile.settings.baseUrl != settings.baseUrl ||
                  profile.settings.model != settings.model ||
                  profile.settings.apiKeys.join() != settings.apiKeys.join()))
          .map((profile) => LlmClient(profile.settings.toLlmConfig()))
          .toList();
      final agent = GameTranslationAgent(LlmClient(settings.toLlmConfig(), fallbackClients: fallback));
      final report = await agent.proofread(findings: findings, mode: _mode);
      _callsThisSession++;
      await _recordAgentEvent('agent_ai_proofread', 'AI 抽查校对完成；抽查条数：${findings.length}；模型：${settings.model}。');
      _addMessage('AI 抽查校对结果（仅报告，未修改原文）：\n$report', user: false);
    } catch (error) {
      await _recordAgentEvent('agent_ai_proofread_error', 'AI 抽查校对失败：$error');
      _addMessage('AI 抽查校对失败：$error', user: false, error: true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _runLocalAudit() async {
    if (_sending) return;
    setState(() => _sending = true);
    try {
      final context = await _loadContext();
      final audit = context.glossaryAudit();
      await _recordAgentEvent('agent_glossary_audit', '完成本地术语检查。');
      _addMessage('本地术语检查\n$audit', user: false);
    } catch (error) {
      _addMessage('本地检查失败：$error', user: false, error: true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  void _newChat() {
    setState(() {
      _messages.clear();
      _callsThisSession = 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final session = ref.watch(projectSessionProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('GameTranslator Agent'),
            Text('游戏翻译智能助手', style: TextStyle(fontSize: 11, fontWeight: FontWeight.normal)),
          ],
        ),
        actions: [
          IconButton(
            tooltip: '新会话',
            onPressed: _sending ? null : _newChat,
            icon: const Icon(Icons.add_comment_outlined),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        CircleAvatar(
                          backgroundColor: theme.colorScheme.primaryContainer,
                          child: Icon(Icons.smart_toy_outlined, color: theme.colorScheme.onPrimaryContainer),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('游戏翻译助手', style: TextStyle(fontWeight: FontWeight.w700)),
                              Text(_modelLabel, maxLines: 1, overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                            ],
                          ),
                        ),
                        Chip(label: Text('$_callsThisSession / 30 次')),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(
                      session.project == null
                          ? '尚未选择游戏项目。你仍然可以询问翻译、引擎和术语相关问题。'
                          : '${session.project!.name} · ${session.project!.engineName} · ${session.entries.length} 条文本',
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 10),
                    SegmentedButton<AgentMode>(
                      segments: const [
                        ButtonSegment(value: AgentMode.fast, label: Text('极速')),
                        ButtonSegment(value: AgentMode.assisted, label: Text('辅助')),
                        ButtonSegment(value: AgentMode.deep, label: Text('深度')),
                      ],
                      selected: {_mode},
                      onSelectionChanged: _sending ? null : (value) => setState(() => _mode = value.first),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                ActionChip(
                  avatar: const Icon(Icons.folder_open, size: 17),
                  label: const Text('分析当前项目'),
                  onPressed: _sending ? null : () {
                    _controller.text = '请分析当前项目的引擎、文本数量、翻译进度和潜在风险。';
                    _send();
                  },
                ),
                ActionChip(
                  avatar: const Icon(Icons.play_circle_outline, size: 17),
                  label: const Text('开始翻译当前项目'),
                  onPressed: _sending ? null : _requestTranslation,
                ),
                ActionChip(
                  avatar: const Icon(Icons.fact_check_outlined, size: 17),
                  label: const Text('AI 抽查校对'),
                  onPressed: _sending ? null : _runAiProofread,
                ),
                ActionChip(
                  avatar: const Icon(Icons.spellcheck, size: 17),
                  label: const Text('本地术语检查'),
                  onPressed: _sending ? null : _runLocalAudit,
                ),
                ActionChip(
                  avatar: const Icon(Icons.rule_folder_outlined, size: 17),
                  label: const Text('翻译质量建议'),
                  onPressed: _sending ? null : () {
                    _controller.text = '请根据当前项目样例，检查译文质量、语气、漏译和控制符风险，并给出优先级建议。';
                    _send();
                  },
                ),
              ],
            ),
          ),
          const Divider(height: 12),
          Expanded(
            child: _messages.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(28),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.smart_toy_outlined, size: 52, color: theme.colorScheme.primary),
                          const SizedBox(height: 12),
                          Text('让 Agent 帮你处理游戏翻译', style: theme.textTheme.titleMedium),
                          const SizedBox(height: 8),
                          Text('可以分析项目、解释错误、检查术语和评估译文。当前版本不会擅自修改游戏文件。',
                              textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
                        ],
                      ),
                    ),
                  )
                : ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
                    itemCount: _messages.length + (_sending ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (_sending && index == _messages.length) {
                        return const Padding(
                          padding: EdgeInsets.all(12),
                          child: Row(children: [SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)), SizedBox(width: 10), Text('Agent 正在分析…')]),
                        );
                      }
                      final item = _messages[index];
                      return Align(
                        alignment: item.user ? Alignment.centerRight : Alignment.centerLeft,
                        child: Container(
                          constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .88),
                          margin: const EdgeInsets.symmetric(vertical: 5),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: item.user
                                ? theme.colorScheme.primaryContainer
                                : item.error ? theme.colorScheme.errorContainer : theme.colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: SelectableText(item.text),
                        ),
                      );
                    },
                  ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      minLines: 1,
                      maxLines: 5,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _send(),
                      decoration: const InputDecoration(
                        hintText: '让 Agent 做什么…',
                        border: OutlineInputBorder(),
                        contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    onPressed: _sending ? null : _send,
                    icon: _sending
                        ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.send),
                    iconSize: 24,
                    style: IconButton.styleFrom(padding: const EdgeInsets.all(16)),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AgentMessage {
  const _AgentMessage({required this.text, required this.user, this.error = false});
  final String text;
  final bool user;
  final bool error;
}
,
      r'^(请|帮我)?检查术语(表)?[。！!]*
      _addMessage('本次 Agent 会话已达到 30 次模型调用上限。请新建会话或稍后继续，避免意外消耗额度。', user: false, error: true);
      return;
    }
    _controller.clear();
    _addMessage(message, user: true);
    setState(() => _sending = true);
    try {
      final settingsRepository = ref.read(settingsRepositoryProvider);
      final settings = await settingsRepository.load();
      if (settings.apiKeys.isEmpty) throw StateError('请先到「设置」配置 AI 模型 API Key。');
      if (settings.provider == 'google_translate' || settings.provider == 'bing_translate') {
        throw StateError('当前选择的是免费直译接口，不支持 Agent 对话。请切换到 DeepSeek、Gemini、Qwen 等 AI 模型配置。');
      }
      final profiles = await settingsRepository.loadProfiles();
      final fallback = profiles
          .where((profile) =>
              profile.settings.apiKeys.isNotEmpty &&
              (profile.settings.provider == 'ai' || profile.settings.provider == 'custom') &&
              (profile.settings.baseUrl != settings.baseUrl ||
                  profile.settings.model != settings.model ||
                  profile.settings.apiKeys.join() != settings.apiKeys.join()))
          .map((profile) => LlmClient(profile.settings.toLlmConfig()))
          .toList();
      final context = await _loadContext();
      final agent = GameTranslationAgent(LlmClient(settings.toLlmConfig(), fallbackClients: fallback));
      final previousMessages = _messages.take(_messages.length - 1).toList();
      final history = previousMessages.skip((previousMessages.length - 8).clamp(0, previousMessages.length)).map((item) {
        final clipped = item.text.length > 1500 ? '${item.text.substring(0, 1500)}…' : item.text;
        return '${item.user ? '用户' : 'Agent'}：$clipped';
      }).toList();
      final response = await agent.respond(message: message, context: context, mode: _mode, conversationHistory: history);
      _callsThisSession++;
      await _recordAgentEvent('agent_chat', 'Agent 对话完成；模式：${_mode.label}；模型：${settings.model}。');
      _addMessage(response, user: false);
    } catch (error) {
      await _recordAgentEvent('agent_error', 'Agent 调用失败：$error');
      _addMessage('Agent 调用失败：$error', user: false, error: true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _requestTranslation() async {
    if (_sending) return;
    final session = ref.read(projectSessionProvider);
    if (session.project == null || session.entries.isEmpty) {
      _addMessage('还没有可翻译的游戏文本。请先到「项目」页面导入游戏并提取文本。', user: false, error: true);
      return;
    }
    final pending = session.entries.where((entry) => entry.target?.trim().isNotEmpty != true).length;
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('确认启动翻译任务'),
        content: Text('项目：${session.project!.name}\n引擎：${session.project!.engineName}\n文本总数：${session.entries.length}\n待翻译：$pending 条\n\n将使用「翻译」页面当前的语言、模型、并发和缓存设置。已完成条目会自动跳过。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('确认并开始')),
        ],
      ),
    );
    if (approved != true || !mounted) return;
    _addMessage('已确认启动翻译任务。我会调用现有翻译流水线；每批结果仍按原有机制保存，写回游戏目录仍需单独确认。', user: false);
    await _recordAgentEvent('agent_translation_requested', '用户确认由 Agent 启动现有翻译流水线。');
    await widget.onStartTranslation?.call();
  }

  Future<void> _runAiProofread() async {
    if (_sending) return;
    try {
      final projectContext = await _loadContext();
      final findings = projectContext.qualityCandidates(limit: 20);
      if (findings.isEmpty) {
        _addMessage('本地规则没有筛出明显风险文本。可以先运行本地术语检查；没有命中不代表所有译文都完美。', user: false);
        return;
      }
      final approved = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('确认 AI 抽查校对'),
          content: Text('本地规则筛出 ${findings.length} 条可疑译文（最多 20 条）。将只把这些条目的原文、译文和必要上下文发送给当前 AI 模型，不会上传整个项目，也不会自动修改译文。\n\n是否继续？'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('开始校对')),
          ],
        ),
      );
      if (approved != true || !mounted) return;
      setState(() => _sending = true);
      final settingsRepository = ref.read(settingsRepositoryProvider);
      final settings = await settingsRepository.load();
      if (settings.apiKeys.isEmpty) throw StateError('请先配置 AI 模型 API Key。');
      if (settings.provider == 'google_translate' || settings.provider == 'bing_translate') {
        throw StateError('当前免费直译接口不支持 AI 校对，请切换到 AI 模型。');
      }
      final profiles = await settingsRepository.loadProfiles();
      final fallback = profiles
          .where((profile) =>
              profile.settings.apiKeys.isNotEmpty &&
              (profile.settings.provider == 'ai' || profile.settings.provider == 'custom') &&
              (profile.settings.baseUrl != settings.baseUrl ||
                  profile.settings.model != settings.model ||
                  profile.settings.apiKeys.join() != settings.apiKeys.join()))
          .map((profile) => LlmClient(profile.settings.toLlmConfig()))
          .toList();
      final agent = GameTranslationAgent(LlmClient(settings.toLlmConfig(), fallbackClients: fallback));
      final report = await agent.proofread(findings: findings, mode: _mode);
      _callsThisSession++;
      await _recordAgentEvent('agent_ai_proofread', 'AI 抽查校对完成；抽查条数：${findings.length}；模型：${settings.model}。');
      _addMessage('AI 抽查校对结果（仅报告，未修改原文）：\n$report', user: false);
    } catch (error) {
      await _recordAgentEvent('agent_ai_proofread_error', 'AI 抽查校对失败：$error');
      _addMessage('AI 抽查校对失败：$error', user: false, error: true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _runLocalAudit() async {
    if (_sending) return;
    setState(() => _sending = true);
    try {
      final context = await _loadContext();
      final audit = context.glossaryAudit();
      await _recordAgentEvent('agent_glossary_audit', '完成本地术语检查。');
      _addMessage('本地术语检查\n$audit', user: false);
    } catch (error) {
      _addMessage('本地检查失败：$error', user: false, error: true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  void _newChat() {
    setState(() {
      _messages.clear();
      _callsThisSession = 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final session = ref.watch(projectSessionProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('GameTranslator Agent'),
            Text('游戏翻译智能助手', style: TextStyle(fontSize: 11, fontWeight: FontWeight.normal)),
          ],
        ),
        actions: [
          IconButton(
            tooltip: '新会话',
            onPressed: _sending ? null : _newChat,
            icon: const Icon(Icons.add_comment_outlined),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        CircleAvatar(
                          backgroundColor: theme.colorScheme.primaryContainer,
                          child: Icon(Icons.smart_toy_outlined, color: theme.colorScheme.onPrimaryContainer),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('游戏翻译助手', style: TextStyle(fontWeight: FontWeight.w700)),
                              Text(_modelLabel, maxLines: 1, overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                            ],
                          ),
                        ),
                        Chip(label: Text('$_callsThisSession / 30 次')),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(
                      session.project == null
                          ? '尚未选择游戏项目。你仍然可以询问翻译、引擎和术语相关问题。'
                          : '${session.project!.name} · ${session.project!.engineName} · ${session.entries.length} 条文本',
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 10),
                    SegmentedButton<AgentMode>(
                      segments: const [
                        ButtonSegment(value: AgentMode.fast, label: Text('极速')),
                        ButtonSegment(value: AgentMode.assisted, label: Text('辅助')),
                        ButtonSegment(value: AgentMode.deep, label: Text('深度')),
                      ],
                      selected: {_mode},
                      onSelectionChanged: _sending ? null : (value) => setState(() => _mode = value.first),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                ActionChip(
                  avatar: const Icon(Icons.folder_open, size: 17),
                  label: const Text('分析当前项目'),
                  onPressed: _sending ? null : () {
                    _controller.text = '请分析当前项目的引擎、文本数量、翻译进度和潜在风险。';
                    _send();
                  },
                ),
                ActionChip(
                  avatar: const Icon(Icons.play_circle_outline, size: 17),
                  label: const Text('开始翻译当前项目'),
                  onPressed: _sending ? null : _requestTranslation,
                ),
                ActionChip(
                  avatar: const Icon(Icons.fact_check_outlined, size: 17),
                  label: const Text('AI 抽查校对'),
                  onPressed: _sending ? null : _runAiProofread,
                ),
                ActionChip(
                  avatar: const Icon(Icons.spellcheck, size: 17),
                  label: const Text('本地术语检查'),
                  onPressed: _sending ? null : _runLocalAudit,
                ),
                ActionChip(
                  avatar: const Icon(Icons.rule_folder_outlined, size: 17),
                  label: const Text('翻译质量建议'),
                  onPressed: _sending ? null : () {
                    _controller.text = '请根据当前项目样例，检查译文质量、语气、漏译和控制符风险，并给出优先级建议。';
                    _send();
                  },
                ),
              ],
            ),
          ),
          const Divider(height: 12),
          Expanded(
            child: _messages.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(28),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.smart_toy_outlined, size: 52, color: theme.colorScheme.primary),
                          const SizedBox(height: 12),
                          Text('让 Agent 帮你处理游戏翻译', style: theme.textTheme.titleMedium),
                          const SizedBox(height: 8),
                          Text('可以分析项目、解释错误、检查术语和评估译文。当前版本不会擅自修改游戏文件。',
                              textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
                        ],
                      ),
                    ),
                  )
                : ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
                    itemCount: _messages.length + (_sending ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (_sending && index == _messages.length) {
                        return const Padding(
                          padding: EdgeInsets.all(12),
                          child: Row(children: [SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)), SizedBox(width: 10), Text('Agent 正在分析…')]),
                        );
                      }
                      final item = _messages[index];
                      return Align(
                        alignment: item.user ? Alignment.centerRight : Alignment.centerLeft,
                        child: Container(
                          constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .88),
                          margin: const EdgeInsets.symmetric(vertical: 5),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: item.user
                                ? theme.colorScheme.primaryContainer
                                : item.error ? theme.colorScheme.errorContainer : theme.colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: SelectableText(item.text),
                        ),
                      );
                    },
                  ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      minLines: 1,
                      maxLines: 5,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _send(),
                      decoration: const InputDecoration(
                        hintText: '让 Agent 做什么…',
                        border: OutlineInputBorder(),
                        contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    onPressed: _sending ? null : _send,
                    icon: _sending
                        ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.send),
                    iconSize: 24,
                    style: IconButton.styleFrom(padding: const EdgeInsets.all(16)),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AgentMessage {
  const _AgentMessage({required this.text, required this.user, this.error = false});
  final String text;
  final bool user;
  final bool error;
}
,
    ])) {
      _controller.clear();
      _addMessage(message, user: true);
      await _runLocalAudit();
      return;
    }
    if (_isExplicitCommand(message, [
      r'^(请|帮我)?(运行|执行)?(AI)?(抽查)?校对(当前项目)?[。！!]*
      _addMessage('本次 Agent 会话已达到 30 次模型调用上限。请新建会话或稍后继续，避免意外消耗额度。', user: false, error: true);
      return;
    }
    _controller.clear();
    _addMessage(message, user: true);
    setState(() => _sending = true);
    try {
      final settingsRepository = ref.read(settingsRepositoryProvider);
      final settings = await settingsRepository.load();
      if (settings.apiKeys.isEmpty) throw StateError('请先到「设置」配置 AI 模型 API Key。');
      if (settings.provider == 'google_translate' || settings.provider == 'bing_translate') {
        throw StateError('当前选择的是免费直译接口，不支持 Agent 对话。请切换到 DeepSeek、Gemini、Qwen 等 AI 模型配置。');
      }
      final profiles = await settingsRepository.loadProfiles();
      final fallback = profiles
          .where((profile) =>
              profile.settings.apiKeys.isNotEmpty &&
              (profile.settings.provider == 'ai' || profile.settings.provider == 'custom') &&
              (profile.settings.baseUrl != settings.baseUrl ||
                  profile.settings.model != settings.model ||
                  profile.settings.apiKeys.join() != settings.apiKeys.join()))
          .map((profile) => LlmClient(profile.settings.toLlmConfig()))
          .toList();
      final context = await _loadContext();
      final agent = GameTranslationAgent(LlmClient(settings.toLlmConfig(), fallbackClients: fallback));
      final previousMessages = _messages.take(_messages.length - 1).toList();
      final history = previousMessages.skip((previousMessages.length - 8).clamp(0, previousMessages.length)).map((item) {
        final clipped = item.text.length > 1500 ? '${item.text.substring(0, 1500)}…' : item.text;
        return '${item.user ? '用户' : 'Agent'}：$clipped';
      }).toList();
      final response = await agent.respond(message: message, context: context, mode: _mode, conversationHistory: history);
      _callsThisSession++;
      await _recordAgentEvent('agent_chat', 'Agent 对话完成；模式：${_mode.label}；模型：${settings.model}。');
      _addMessage(response, user: false);
    } catch (error) {
      await _recordAgentEvent('agent_error', 'Agent 调用失败：$error');
      _addMessage('Agent 调用失败：$error', user: false, error: true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _requestTranslation() async {
    if (_sending) return;
    final session = ref.read(projectSessionProvider);
    if (session.project == null || session.entries.isEmpty) {
      _addMessage('还没有可翻译的游戏文本。请先到「项目」页面导入游戏并提取文本。', user: false, error: true);
      return;
    }
    final pending = session.entries.where((entry) => entry.target?.trim().isNotEmpty != true).length;
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('确认启动翻译任务'),
        content: Text('项目：${session.project!.name}\n引擎：${session.project!.engineName}\n文本总数：${session.entries.length}\n待翻译：$pending 条\n\n将使用「翻译」页面当前的语言、模型、并发和缓存设置。已完成条目会自动跳过。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('确认并开始')),
        ],
      ),
    );
    if (approved != true || !mounted) return;
    _addMessage('已确认启动翻译任务。我会调用现有翻译流水线；每批结果仍按原有机制保存，写回游戏目录仍需单独确认。', user: false);
    await _recordAgentEvent('agent_translation_requested', '用户确认由 Agent 启动现有翻译流水线。');
    await widget.onStartTranslation?.call();
  }

  Future<void> _runAiProofread() async {
    if (_sending) return;
    try {
      final projectContext = await _loadContext();
      final findings = projectContext.qualityCandidates(limit: 20);
      if (findings.isEmpty) {
        _addMessage('本地规则没有筛出明显风险文本。可以先运行本地术语检查；没有命中不代表所有译文都完美。', user: false);
        return;
      }
      final approved = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('确认 AI 抽查校对'),
          content: Text('本地规则筛出 ${findings.length} 条可疑译文（最多 20 条）。将只把这些条目的原文、译文和必要上下文发送给当前 AI 模型，不会上传整个项目，也不会自动修改译文。\n\n是否继续？'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('开始校对')),
          ],
        ),
      );
      if (approved != true || !mounted) return;
      setState(() => _sending = true);
      final settingsRepository = ref.read(settingsRepositoryProvider);
      final settings = await settingsRepository.load();
      if (settings.apiKeys.isEmpty) throw StateError('请先配置 AI 模型 API Key。');
      if (settings.provider == 'google_translate' || settings.provider == 'bing_translate') {
        throw StateError('当前免费直译接口不支持 AI 校对，请切换到 AI 模型。');
      }
      final profiles = await settingsRepository.loadProfiles();
      final fallback = profiles
          .where((profile) =>
              profile.settings.apiKeys.isNotEmpty &&
              (profile.settings.provider == 'ai' || profile.settings.provider == 'custom') &&
              (profile.settings.baseUrl != settings.baseUrl ||
                  profile.settings.model != settings.model ||
                  profile.settings.apiKeys.join() != settings.apiKeys.join()))
          .map((profile) => LlmClient(profile.settings.toLlmConfig()))
          .toList();
      final agent = GameTranslationAgent(LlmClient(settings.toLlmConfig(), fallbackClients: fallback));
      final report = await agent.proofread(findings: findings, mode: _mode);
      _callsThisSession++;
      await _recordAgentEvent('agent_ai_proofread', 'AI 抽查校对完成；抽查条数：${findings.length}；模型：${settings.model}。');
      _addMessage('AI 抽查校对结果（仅报告，未修改原文）：\n$report', user: false);
    } catch (error) {
      await _recordAgentEvent('agent_ai_proofread_error', 'AI 抽查校对失败：$error');
      _addMessage('AI 抽查校对失败：$error', user: false, error: true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _runLocalAudit() async {
    if (_sending) return;
    setState(() => _sending = true);
    try {
      final context = await _loadContext();
      final audit = context.glossaryAudit();
      await _recordAgentEvent('agent_glossary_audit', '完成本地术语检查。');
      _addMessage('本地术语检查\n$audit', user: false);
    } catch (error) {
      _addMessage('本地检查失败：$error', user: false, error: true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  void _newChat() {
    setState(() {
      _messages.clear();
      _callsThisSession = 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final session = ref.watch(projectSessionProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('GameTranslator Agent'),
            Text('游戏翻译智能助手', style: TextStyle(fontSize: 11, fontWeight: FontWeight.normal)),
          ],
        ),
        actions: [
          IconButton(
            tooltip: '新会话',
            onPressed: _sending ? null : _newChat,
            icon: const Icon(Icons.add_comment_outlined),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        CircleAvatar(
                          backgroundColor: theme.colorScheme.primaryContainer,
                          child: Icon(Icons.smart_toy_outlined, color: theme.colorScheme.onPrimaryContainer),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('游戏翻译助手', style: TextStyle(fontWeight: FontWeight.w700)),
                              Text(_modelLabel, maxLines: 1, overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                            ],
                          ),
                        ),
                        Chip(label: Text('$_callsThisSession / 30 次')),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(
                      session.project == null
                          ? '尚未选择游戏项目。你仍然可以询问翻译、引擎和术语相关问题。'
                          : '${session.project!.name} · ${session.project!.engineName} · ${session.entries.length} 条文本',
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 10),
                    SegmentedButton<AgentMode>(
                      segments: const [
                        ButtonSegment(value: AgentMode.fast, label: Text('极速')),
                        ButtonSegment(value: AgentMode.assisted, label: Text('辅助')),
                        ButtonSegment(value: AgentMode.deep, label: Text('深度')),
                      ],
                      selected: {_mode},
                      onSelectionChanged: _sending ? null : (value) => setState(() => _mode = value.first),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                ActionChip(
                  avatar: const Icon(Icons.folder_open, size: 17),
                  label: const Text('分析当前项目'),
                  onPressed: _sending ? null : () {
                    _controller.text = '请分析当前项目的引擎、文本数量、翻译进度和潜在风险。';
                    _send();
                  },
                ),
                ActionChip(
                  avatar: const Icon(Icons.play_circle_outline, size: 17),
                  label: const Text('开始翻译当前项目'),
                  onPressed: _sending ? null : _requestTranslation,
                ),
                ActionChip(
                  avatar: const Icon(Icons.fact_check_outlined, size: 17),
                  label: const Text('AI 抽查校对'),
                  onPressed: _sending ? null : _runAiProofread,
                ),
                ActionChip(
                  avatar: const Icon(Icons.spellcheck, size: 17),
                  label: const Text('本地术语检查'),
                  onPressed: _sending ? null : _runLocalAudit,
                ),
                ActionChip(
                  avatar: const Icon(Icons.rule_folder_outlined, size: 17),
                  label: const Text('翻译质量建议'),
                  onPressed: _sending ? null : () {
                    _controller.text = '请根据当前项目样例，检查译文质量、语气、漏译和控制符风险，并给出优先级建议。';
                    _send();
                  },
                ),
              ],
            ),
          ),
          const Divider(height: 12),
          Expanded(
            child: _messages.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(28),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.smart_toy_outlined, size: 52, color: theme.colorScheme.primary),
                          const SizedBox(height: 12),
                          Text('让 Agent 帮你处理游戏翻译', style: theme.textTheme.titleMedium),
                          const SizedBox(height: 8),
                          Text('可以分析项目、解释错误、检查术语和评估译文。当前版本不会擅自修改游戏文件。',
                              textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
                        ],
                      ),
                    ),
                  )
                : ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
                    itemCount: _messages.length + (_sending ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (_sending && index == _messages.length) {
                        return const Padding(
                          padding: EdgeInsets.all(12),
                          child: Row(children: [SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)), SizedBox(width: 10), Text('Agent 正在分析…')]),
                        );
                      }
                      final item = _messages[index];
                      return Align(
                        alignment: item.user ? Alignment.centerRight : Alignment.centerLeft,
                        child: Container(
                          constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .88),
                          margin: const EdgeInsets.symmetric(vertical: 5),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: item.user
                                ? theme.colorScheme.primaryContainer
                                : item.error ? theme.colorScheme.errorContainer : theme.colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: SelectableText(item.text),
                        ),
                      );
                    },
                  ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      minLines: 1,
                      maxLines: 5,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _send(),
                      decoration: const InputDecoration(
                        hintText: '让 Agent 做什么…',
                        border: OutlineInputBorder(),
                        contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    onPressed: _sending ? null : _send,
                    icon: _sending
                        ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.send),
                    iconSize: 24,
                    style: IconButton.styleFrom(padding: const EdgeInsets.all(16)),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AgentMessage {
  const _AgentMessage({required this.text, required this.user, this.error = false});
  final String text;
  final bool user;
  final bool error;
}
,
      r'^(请|帮我)?AI抽查校对[。！!]*
      _addMessage('本次 Agent 会话已达到 30 次模型调用上限。请新建会话或稍后继续，避免意外消耗额度。', user: false, error: true);
      return;
    }
    _controller.clear();
    _addMessage(message, user: true);
    setState(() => _sending = true);
    try {
      final settingsRepository = ref.read(settingsRepositoryProvider);
      final settings = await settingsRepository.load();
      if (settings.apiKeys.isEmpty) throw StateError('请先到「设置」配置 AI 模型 API Key。');
      if (settings.provider == 'google_translate' || settings.provider == 'bing_translate') {
        throw StateError('当前选择的是免费直译接口，不支持 Agent 对话。请切换到 DeepSeek、Gemini、Qwen 等 AI 模型配置。');
      }
      final profiles = await settingsRepository.loadProfiles();
      final fallback = profiles
          .where((profile) =>
              profile.settings.apiKeys.isNotEmpty &&
              (profile.settings.provider == 'ai' || profile.settings.provider == 'custom') &&
              (profile.settings.baseUrl != settings.baseUrl ||
                  profile.settings.model != settings.model ||
                  profile.settings.apiKeys.join() != settings.apiKeys.join()))
          .map((profile) => LlmClient(profile.settings.toLlmConfig()))
          .toList();
      final context = await _loadContext();
      final agent = GameTranslationAgent(LlmClient(settings.toLlmConfig(), fallbackClients: fallback));
      final previousMessages = _messages.take(_messages.length - 1).toList();
      final history = previousMessages.skip((previousMessages.length - 8).clamp(0, previousMessages.length)).map((item) {
        final clipped = item.text.length > 1500 ? '${item.text.substring(0, 1500)}…' : item.text;
        return '${item.user ? '用户' : 'Agent'}：$clipped';
      }).toList();
      final response = await agent.respond(message: message, context: context, mode: _mode, conversationHistory: history);
      _callsThisSession++;
      await _recordAgentEvent('agent_chat', 'Agent 对话完成；模式：${_mode.label}；模型：${settings.model}。');
      _addMessage(response, user: false);
    } catch (error) {
      await _recordAgentEvent('agent_error', 'Agent 调用失败：$error');
      _addMessage('Agent 调用失败：$error', user: false, error: true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _requestTranslation() async {
    if (_sending) return;
    final session = ref.read(projectSessionProvider);
    if (session.project == null || session.entries.isEmpty) {
      _addMessage('还没有可翻译的游戏文本。请先到「项目」页面导入游戏并提取文本。', user: false, error: true);
      return;
    }
    final pending = session.entries.where((entry) => entry.target?.trim().isNotEmpty != true).length;
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('确认启动翻译任务'),
        content: Text('项目：${session.project!.name}\n引擎：${session.project!.engineName}\n文本总数：${session.entries.length}\n待翻译：$pending 条\n\n将使用「翻译」页面当前的语言、模型、并发和缓存设置。已完成条目会自动跳过。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('确认并开始')),
        ],
      ),
    );
    if (approved != true || !mounted) return;
    _addMessage('已确认启动翻译任务。我会调用现有翻译流水线；每批结果仍按原有机制保存，写回游戏目录仍需单独确认。', user: false);
    await _recordAgentEvent('agent_translation_requested', '用户确认由 Agent 启动现有翻译流水线。');
    await widget.onStartTranslation?.call();
  }

  Future<void> _runAiProofread() async {
    if (_sending) return;
    try {
      final projectContext = await _loadContext();
      final findings = projectContext.qualityCandidates(limit: 20);
      if (findings.isEmpty) {
        _addMessage('本地规则没有筛出明显风险文本。可以先运行本地术语检查；没有命中不代表所有译文都完美。', user: false);
        return;
      }
      final approved = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('确认 AI 抽查校对'),
          content: Text('本地规则筛出 ${findings.length} 条可疑译文（最多 20 条）。将只把这些条目的原文、译文和必要上下文发送给当前 AI 模型，不会上传整个项目，也不会自动修改译文。\n\n是否继续？'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('开始校对')),
          ],
        ),
      );
      if (approved != true || !mounted) return;
      setState(() => _sending = true);
      final settingsRepository = ref.read(settingsRepositoryProvider);
      final settings = await settingsRepository.load();
      if (settings.apiKeys.isEmpty) throw StateError('请先配置 AI 模型 API Key。');
      if (settings.provider == 'google_translate' || settings.provider == 'bing_translate') {
        throw StateError('当前免费直译接口不支持 AI 校对，请切换到 AI 模型。');
      }
      final profiles = await settingsRepository.loadProfiles();
      final fallback = profiles
          .where((profile) =>
              profile.settings.apiKeys.isNotEmpty &&
              (profile.settings.provider == 'ai' || profile.settings.provider == 'custom') &&
              (profile.settings.baseUrl != settings.baseUrl ||
                  profile.settings.model != settings.model ||
                  profile.settings.apiKeys.join() != settings.apiKeys.join()))
          .map((profile) => LlmClient(profile.settings.toLlmConfig()))
          .toList();
      final agent = GameTranslationAgent(LlmClient(settings.toLlmConfig(), fallbackClients: fallback));
      final report = await agent.proofread(findings: findings, mode: _mode);
      _callsThisSession++;
      await _recordAgentEvent('agent_ai_proofread', 'AI 抽查校对完成；抽查条数：${findings.length}；模型：${settings.model}。');
      _addMessage('AI 抽查校对结果（仅报告，未修改原文）：\n$report', user: false);
    } catch (error) {
      await _recordAgentEvent('agent_ai_proofread_error', 'AI 抽查校对失败：$error');
      _addMessage('AI 抽查校对失败：$error', user: false, error: true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _runLocalAudit() async {
    if (_sending) return;
    setState(() => _sending = true);
    try {
      final context = await _loadContext();
      final audit = context.glossaryAudit();
      await _recordAgentEvent('agent_glossary_audit', '完成本地术语检查。');
      _addMessage('本地术语检查\n$audit', user: false);
    } catch (error) {
      _addMessage('本地检查失败：$error', user: false, error: true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  void _newChat() {
    setState(() {
      _messages.clear();
      _callsThisSession = 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final session = ref.watch(projectSessionProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('GameTranslator Agent'),
            Text('游戏翻译智能助手', style: TextStyle(fontSize: 11, fontWeight: FontWeight.normal)),
          ],
        ),
        actions: [
          IconButton(
            tooltip: '新会话',
            onPressed: _sending ? null : _newChat,
            icon: const Icon(Icons.add_comment_outlined),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        CircleAvatar(
                          backgroundColor: theme.colorScheme.primaryContainer,
                          child: Icon(Icons.smart_toy_outlined, color: theme.colorScheme.onPrimaryContainer),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('游戏翻译助手', style: TextStyle(fontWeight: FontWeight.w700)),
                              Text(_modelLabel, maxLines: 1, overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                            ],
                          ),
                        ),
                        Chip(label: Text('$_callsThisSession / 30 次')),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(
                      session.project == null
                          ? '尚未选择游戏项目。你仍然可以询问翻译、引擎和术语相关问题。'
                          : '${session.project!.name} · ${session.project!.engineName} · ${session.entries.length} 条文本',
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 10),
                    SegmentedButton<AgentMode>(
                      segments: const [
                        ButtonSegment(value: AgentMode.fast, label: Text('极速')),
                        ButtonSegment(value: AgentMode.assisted, label: Text('辅助')),
                        ButtonSegment(value: AgentMode.deep, label: Text('深度')),
                      ],
                      selected: {_mode},
                      onSelectionChanged: _sending ? null : (value) => setState(() => _mode = value.first),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                ActionChip(
                  avatar: const Icon(Icons.folder_open, size: 17),
                  label: const Text('分析当前项目'),
                  onPressed: _sending ? null : () {
                    _controller.text = '请分析当前项目的引擎、文本数量、翻译进度和潜在风险。';
                    _send();
                  },
                ),
                ActionChip(
                  avatar: const Icon(Icons.play_circle_outline, size: 17),
                  label: const Text('开始翻译当前项目'),
                  onPressed: _sending ? null : _requestTranslation,
                ),
                ActionChip(
                  avatar: const Icon(Icons.fact_check_outlined, size: 17),
                  label: const Text('AI 抽查校对'),
                  onPressed: _sending ? null : _runAiProofread,
                ),
                ActionChip(
                  avatar: const Icon(Icons.spellcheck, size: 17),
                  label: const Text('本地术语检查'),
                  onPressed: _sending ? null : _runLocalAudit,
                ),
                ActionChip(
                  avatar: const Icon(Icons.rule_folder_outlined, size: 17),
                  label: const Text('翻译质量建议'),
                  onPressed: _sending ? null : () {
                    _controller.text = '请根据当前项目样例，检查译文质量、语气、漏译和控制符风险，并给出优先级建议。';
                    _send();
                  },
                ),
              ],
            ),
          ),
          const Divider(height: 12),
          Expanded(
            child: _messages.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(28),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.smart_toy_outlined, size: 52, color: theme.colorScheme.primary),
                          const SizedBox(height: 12),
                          Text('让 Agent 帮你处理游戏翻译', style: theme.textTheme.titleMedium),
                          const SizedBox(height: 8),
                          Text('可以分析项目、解释错误、检查术语和评估译文。当前版本不会擅自修改游戏文件。',
                              textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
                        ],
                      ),
                    ),
                  )
                : ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
                    itemCount: _messages.length + (_sending ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (_sending && index == _messages.length) {
                        return const Padding(
                          padding: EdgeInsets.all(12),
                          child: Row(children: [SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)), SizedBox(width: 10), Text('Agent 正在分析…')]),
                        );
                      }
                      final item = _messages[index];
                      return Align(
                        alignment: item.user ? Alignment.centerRight : Alignment.centerLeft,
                        child: Container(
                          constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .88),
                          margin: const EdgeInsets.symmetric(vertical: 5),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: item.user
                                ? theme.colorScheme.primaryContainer
                                : item.error ? theme.colorScheme.errorContainer : theme.colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: SelectableText(item.text),
                        ),
                      );
                    },
                  ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      minLines: 1,
                      maxLines: 5,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _send(),
                      decoration: const InputDecoration(
                        hintText: '让 Agent 做什么…',
                        border: OutlineInputBorder(),
                        contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    onPressed: _sending ? null : _send,
                    icon: _sending
                        ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.send),
                    iconSize: 24,
                    style: IconButton.styleFrom(padding: const EdgeInsets.all(16)),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AgentMessage {
  const _AgentMessage({required this.text, required this.user, this.error = false});
  final String text;
  final bool user;
  final bool error;
}
,
    ])) {
      _controller.clear();
      _addMessage(message, user: true);
      await _runAiProofread();
      return;
    }
    if (_callsThisSession >= 30) {
      _addMessage('本次 Agent 会话已达到 30 次模型调用上限。请新建会话或稍后继续，避免意外消耗额度。', user: false, error: true);
      return;
    }
    _controller.clear();
    _addMessage(message, user: true);
    setState(() => _sending = true);
    try {
      final settingsRepository = ref.read(settingsRepositoryProvider);
      final settings = await settingsRepository.load();
      if (settings.apiKeys.isEmpty) throw StateError('请先到「设置」配置 AI 模型 API Key。');
      if (settings.provider == 'google_translate' || settings.provider == 'bing_translate') {
        throw StateError('当前选择的是免费直译接口，不支持 Agent 对话。请切换到 DeepSeek、Gemini、Qwen 等 AI 模型配置。');
      }
      final profiles = await settingsRepository.loadProfiles();
      final fallback = profiles
          .where((profile) =>
              profile.settings.apiKeys.isNotEmpty &&
              (profile.settings.provider == 'ai' || profile.settings.provider == 'custom') &&
              (profile.settings.baseUrl != settings.baseUrl ||
                  profile.settings.model != settings.model ||
                  profile.settings.apiKeys.join() != settings.apiKeys.join()))
          .map((profile) => LlmClient(profile.settings.toLlmConfig()))
          .toList();
      final context = await _loadContext();
      final agent = GameTranslationAgent(LlmClient(settings.toLlmConfig(), fallbackClients: fallback));
      final previousMessages = _messages.take(_messages.length - 1).toList();
      final history = previousMessages.skip((previousMessages.length - 8).clamp(0, previousMessages.length)).map((item) {
        final clipped = item.text.length > 1500 ? '${item.text.substring(0, 1500)}…' : item.text;
        return '${item.user ? '用户' : 'Agent'}：$clipped';
      }).toList();
      final response = await agent.respond(message: message, context: context, mode: _mode, conversationHistory: history);
      _callsThisSession++;
      await _recordAgentEvent('agent_chat', 'Agent 对话完成；模式：${_mode.label}；模型：${settings.model}。');
      _addMessage(response, user: false);
    } catch (error) {
      await _recordAgentEvent('agent_error', 'Agent 调用失败：$error');
      _addMessage('Agent 调用失败：$error', user: false, error: true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _requestTranslation() async {
    if (_sending) return;
    final session = ref.read(projectSessionProvider);
    if (session.project == null || session.entries.isEmpty) {
      _addMessage('还没有可翻译的游戏文本。请先到「项目」页面导入游戏并提取文本。', user: false, error: true);
      return;
    }
    final pending = session.entries.where((entry) => entry.target?.trim().isNotEmpty != true).length;
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('确认启动翻译任务'),
        content: Text('项目：${session.project!.name}\n引擎：${session.project!.engineName}\n文本总数：${session.entries.length}\n待翻译：$pending 条\n\n将使用「翻译」页面当前的语言、模型、并发和缓存设置。已完成条目会自动跳过。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('确认并开始')),
        ],
      ),
    );
    if (approved != true || !mounted) return;
    _addMessage('已确认启动翻译任务。我会调用现有翻译流水线；每批结果仍按原有机制保存，写回游戏目录仍需单独确认。', user: false);
    await _recordAgentEvent('agent_translation_requested', '用户确认由 Agent 启动现有翻译流水线。');
    await widget.onStartTranslation?.call();
  }

  Future<void> _runAiProofread() async {
    if (_sending) return;
    try {
      final projectContext = await _loadContext();
      final findings = projectContext.qualityCandidates(limit: 20);
      if (findings.isEmpty) {
        _addMessage('本地规则没有筛出明显风险文本。可以先运行本地术语检查；没有命中不代表所有译文都完美。', user: false);
        return;
      }
      final approved = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('确认 AI 抽查校对'),
          content: Text('本地规则筛出 ${findings.length} 条可疑译文（最多 20 条）。将只把这些条目的原文、译文和必要上下文发送给当前 AI 模型，不会上传整个项目，也不会自动修改译文。\n\n是否继续？'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('开始校对')),
          ],
        ),
      );
      if (approved != true || !mounted) return;
      setState(() => _sending = true);
      final settingsRepository = ref.read(settingsRepositoryProvider);
      final settings = await settingsRepository.load();
      if (settings.apiKeys.isEmpty) throw StateError('请先配置 AI 模型 API Key。');
      if (settings.provider == 'google_translate' || settings.provider == 'bing_translate') {
        throw StateError('当前免费直译接口不支持 AI 校对，请切换到 AI 模型。');
      }
      final profiles = await settingsRepository.loadProfiles();
      final fallback = profiles
          .where((profile) =>
              profile.settings.apiKeys.isNotEmpty &&
              (profile.settings.provider == 'ai' || profile.settings.provider == 'custom') &&
              (profile.settings.baseUrl != settings.baseUrl ||
                  profile.settings.model != settings.model ||
                  profile.settings.apiKeys.join() != settings.apiKeys.join()))
          .map((profile) => LlmClient(profile.settings.toLlmConfig()))
          .toList();
      final agent = GameTranslationAgent(LlmClient(settings.toLlmConfig(), fallbackClients: fallback));
      final report = await agent.proofread(findings: findings, mode: _mode);
      _callsThisSession++;
      await _recordAgentEvent('agent_ai_proofread', 'AI 抽查校对完成；抽查条数：${findings.length}；模型：${settings.model}。');
      _addMessage('AI 抽查校对结果（仅报告，未修改原文）：\n$report', user: false);
    } catch (error) {
      await _recordAgentEvent('agent_ai_proofread_error', 'AI 抽查校对失败：$error');
      _addMessage('AI 抽查校对失败：$error', user: false, error: true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _runLocalAudit() async {
    if (_sending) return;
    setState(() => _sending = true);
    try {
      final context = await _loadContext();
      final audit = context.glossaryAudit();
      await _recordAgentEvent('agent_glossary_audit', '完成本地术语检查。');
      _addMessage('本地术语检查\n$audit', user: false);
    } catch (error) {
      _addMessage('本地检查失败：$error', user: false, error: true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  void _newChat() {
    setState(() {
      _messages.clear();
      _callsThisSession = 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final session = ref.watch(projectSessionProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('GameTranslator Agent'),
            Text('游戏翻译智能助手', style: TextStyle(fontSize: 11, fontWeight: FontWeight.normal)),
          ],
        ),
        actions: [
          IconButton(
            tooltip: '新会话',
            onPressed: _sending ? null : _newChat,
            icon: const Icon(Icons.add_comment_outlined),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        CircleAvatar(
                          backgroundColor: theme.colorScheme.primaryContainer,
                          child: Icon(Icons.smart_toy_outlined, color: theme.colorScheme.onPrimaryContainer),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('游戏翻译助手', style: TextStyle(fontWeight: FontWeight.w700)),
                              Text(_modelLabel, maxLines: 1, overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                            ],
                          ),
                        ),
                        Chip(label: Text('$_callsThisSession / 30 次')),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(
                      session.project == null
                          ? '尚未选择游戏项目。你仍然可以询问翻译、引擎和术语相关问题。'
                          : '${session.project!.name} · ${session.project!.engineName} · ${session.entries.length} 条文本',
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 10),
                    SegmentedButton<AgentMode>(
                      segments: const [
                        ButtonSegment(value: AgentMode.fast, label: Text('极速')),
                        ButtonSegment(value: AgentMode.assisted, label: Text('辅助')),
                        ButtonSegment(value: AgentMode.deep, label: Text('深度')),
                      ],
                      selected: {_mode},
                      onSelectionChanged: _sending ? null : (value) => setState(() => _mode = value.first),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                ActionChip(
                  avatar: const Icon(Icons.folder_open, size: 17),
                  label: const Text('分析当前项目'),
                  onPressed: _sending ? null : () {
                    _controller.text = '请分析当前项目的引擎、文本数量、翻译进度和潜在风险。';
                    _send();
                  },
                ),
                ActionChip(
                  avatar: const Icon(Icons.play_circle_outline, size: 17),
                  label: const Text('开始翻译当前项目'),
                  onPressed: _sending ? null : _requestTranslation,
                ),
                ActionChip(
                  avatar: const Icon(Icons.fact_check_outlined, size: 17),
                  label: const Text('AI 抽查校对'),
                  onPressed: _sending ? null : _runAiProofread,
                ),
                ActionChip(
                  avatar: const Icon(Icons.spellcheck, size: 17),
                  label: const Text('本地术语检查'),
                  onPressed: _sending ? null : _runLocalAudit,
                ),
                ActionChip(
                  avatar: const Icon(Icons.rule_folder_outlined, size: 17),
                  label: const Text('翻译质量建议'),
                  onPressed: _sending ? null : () {
                    _controller.text = '请根据当前项目样例，检查译文质量、语气、漏译和控制符风险，并给出优先级建议。';
                    _send();
                  },
                ),
              ],
            ),
          ),
          const Divider(height: 12),
          Expanded(
            child: _messages.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(28),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.smart_toy_outlined, size: 52, color: theme.colorScheme.primary),
                          const SizedBox(height: 12),
                          Text('让 Agent 帮你处理游戏翻译', style: theme.textTheme.titleMedium),
                          const SizedBox(height: 8),
                          Text('可以分析项目、解释错误、检查术语和评估译文。当前版本不会擅自修改游戏文件。',
                              textAlign: TextAlign.center, style: theme.textTheme.bodySmall),
                        ],
                      ),
                    ),
                  )
                : ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
                    itemCount: _messages.length + (_sending ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (_sending && index == _messages.length) {
                        return const Padding(
                          padding: EdgeInsets.all(12),
                          child: Row(children: [SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)), SizedBox(width: 10), Text('Agent 正在分析…')]),
                        );
                      }
                      final item = _messages[index];
                      return Align(
                        alignment: item.user ? Alignment.centerRight : Alignment.centerLeft,
                        child: Container(
                          constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .88),
                          margin: const EdgeInsets.symmetric(vertical: 5),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: item.user
                                ? theme.colorScheme.primaryContainer
                                : item.error ? theme.colorScheme.errorContainer : theme.colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: SelectableText(item.text),
                        ),
                      );
                    },
                  ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      minLines: 1,
                      maxLines: 5,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _send(),
                      decoration: const InputDecoration(
                        hintText: '让 Agent 做什么…',
                        border: OutlineInputBorder(),
                        contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    onPressed: _sending ? null : _send,
                    icon: _sending
                        ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.send),
                    iconSize: 24,
                    style: IconButton.styleFrom(padding: const EdgeInsets.all(16)),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AgentMessage {
  const _AgentMessage({required this.text, required this.user, this.error = false});
  final String text;
  final bool user;
  final bool error;
}

import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/agent/game_translation_agent.dart';
import '../../core/agent/agent_tool_protocol.dart';
import '../../core/models/entry.dart';
import '../../core/translation/translation_eligibility.dart';
import '../../core/storage/storage_providers.dart';
import '../../core/storage/settings_repository.dart';
import '../../core/storage/translation_export_service.dart';
import '../../core/translation/llm_client.dart';
import '../projects/project_session.dart';

class AgentPage extends ConsumerStatefulWidget {
  const AgentPage({super.key, this.onStartTranslation, this.onWriteBackGame});
  final Future<void> Function(bool deferWriteBack)? onStartTranslation;
  final Future<bool> Function()? onWriteBackGame;

  @override
  AgentPageState createState() => AgentPageState();
}

class AgentPageState extends ConsumerState<AgentPage> {
  Future<void> runAutoPipelineFromTranslation() => _runAutoPipeline();
  final _controller = TextEditingController();
  final _scrollController = ScrollController();
  final List<_AgentMessage> _messages = [];
  AgentMode _mode = AgentMode.assisted;
  bool _sending = false;
  bool _allowStylePolish = true;
  int _proofreadConcurrency = 3;
  int _proofreadBatchSize = 10;
  bool _hasCustomBatchSize = false;
  int _callsToday = 0;
  final String _agentTaskId = 'agent-${DateTime.now().microsecondsSinceEpoch}';
  String _modelLabel = '读取模型配置中…';
  String _conversationId = 'agent-${DateTime.now().microsecondsSinceEpoch}';
  String _conversationTitle = '新对话';
  Future<void> _persistQueue = Future<void>.value();
  AgentRunControl? _activeRunControl;
  String? _activeToolLabel;
  bool _hasPendingCheckpoint = false;
  bool _lastProofreadAppliedChanges = false;
  int _activeTaskStep = 0;
  final List<_AgentTaskEvent> _taskEvents = [];
  final Map<String, TranslationEntry> _agentUndoEntries = {};

  @override
  void initState() {
    super.initState();
    _loadModelLabel();
    _restoreLatestConversation();
    _loadDailyUsage();
  }

  @override
  void dispose() {
    _controller.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _loadDailyUsage() async {
    try {
      final count = await ref.read(settingsRepositoryProvider).loadAgentDailyCalls();
      if (mounted) setState(() => _callsToday = count);
    } catch (_) {}
  }

  Future<void> _recordDailyUsage() async {
    try {
      final count = await ref.read(settingsRepositoryProvider).recordAgentDailyCall();
      if (mounted) setState(() => _callsToday = count);
    } catch (_) {}
  }

  Future<void> _restoreLatestConversation() async {
    try {
      final restoreConversationId = _conversationId;
      final items = await ref.read(settingsRepositoryProvider).loadAgentConversations();
      if (!mounted || items.isEmpty || _messages.isNotEmpty ||
          _conversationId != restoreConversationId) return;
      final latest = items.first;
      setState(() {
        _conversationId = latest.id;
        _conversationTitle = latest.title;
        _messages
          ..clear()
          ..addAll(latest.messages.map((item) => _AgentMessage(
            text: item['text'] as String? ?? '',
            user: item['user'] == true,
            error: item['error'] == true,
          )));
      });
      final checkpoint = await ref.read(settingsRepositoryProvider).loadAgentTaskCheckpoint(latest.id);
      if (mounted && _conversationId == latest.id) setState(() => _hasPendingCheckpoint = checkpoint != null);
    } catch (_) {
      // A damaged history must not prevent Agent from opening.
    }
  }

  Future<void> _persistConversation() {
    final snapshot = AgentConversation(
      id: _conversationId,
      title: _conversationTitle,
      messages: _messages.map((item) => {'text':item.text,'user':item.user,'error':item.error}).toList(),
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    final repository = ref.read(settingsRepositoryProvider);
    _persistQueue = _persistQueue.then((_) async {
      Object? lastError;
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          await repository.saveAgentConversation(snapshot);
          lastError = null;
          break;
        } catch (error) {
          lastError = error;
          if (attempt == 0) {
            await Future<void>.delayed(const Duration(milliseconds: 250));
          }
        }
      }
      if (lastError != null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Agent 历史对话保存失败，当前内容仍保留在页面中：$lastError'),
          duration: const Duration(seconds: 5),
        ));
      }
    });
    return _persistQueue;
  }

  Future<void> _showConversationHistory() async {
    await _persistQueue;
    var items = await ref.read(settingsRepositoryProvider).loadAgentConversations();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, refreshSheet) => SafeArea(
          child: SizedBox(
            height: MediaQuery.sizeOf(sheetContext).height * .72,
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Row(children: [
                  Expanded(child: Text('历史对话', style: Theme.of(sheetContext).textTheme.titleLarge)),
                  TextButton.icon(
                    onPressed: () {
                      Navigator.pop(sheetContext);
                      _newChat();
                    },
                    icon: const Icon(Icons.add),
                    label: const Text('新建'),
                  ),
                ]),
              ),
              Expanded(child: items.isEmpty
                ? const Center(child: Text('还没有保存的对话'))
                : ListView.builder(
                    itemCount: items.length,
                    itemBuilder: (context, index) {
                      final item = items[index];
                      return ListTile(
                        leading: Icon(item.id == _conversationId ? Icons.chat : Icons.chat_bubble_outline),
                        title: Text(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(item.messages.isEmpty ? '空对话' : (item.messages.last['text'] as String? ?? ''), maxLines: 1, overflow: TextOverflow.ellipsis),
                        onTap: () async {
                          await _persistQueue;
                          if (!mounted) return;
                          setState(() {
                            _conversationId = item.id;
                            _conversationTitle = item.title;
                            _messages
                              ..clear()
                              ..addAll(item.messages.map((message) => _AgentMessage(
                                text: message['text'] as String? ?? '',
                                user: message['user'] == true,
                                error: message['error'] == true,
                              )));
                            _hasPendingCheckpoint = false;
                            _activeTaskStep = 0;
                            _activeToolLabel = null;
                            _taskEvents.clear();
                          });
                          final checkpoint = await ref.read(settingsRepositoryProvider)
                              .loadAgentTaskCheckpoint(item.id);
                          if (mounted && _conversationId == item.id) {
                            setState(() => _hasPendingCheckpoint = checkpoint != null);
                          }
                          Navigator.pop(sheetContext);
                        },
                        trailing: PopupMenuButton<String>(
                          onSelected: (action) async {
                            if (action == 'rename') {
                              final controller = TextEditingController(text: item.title);
                              final name = await showDialog<String>(
                                context: context,
                                builder: (dialogContext) => AlertDialog(
                                  title: const Text('重命名对话'),
                                  content: TextField(controller: controller, autofocus: true, decoration: const InputDecoration(labelText: '对话名称')),
                                  actions: [
                                    TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('取消')),
                                    FilledButton(onPressed: () => Navigator.pop(dialogContext, controller.text.trim()), child: const Text('保存')),
                                  ],
                                ),
                              );
                              if (name != null && name.isNotEmpty) {
                                final updated = AgentConversation(id:item.id,title:name,messages:item.messages,updatedAt:DateTime.now().millisecondsSinceEpoch);
                                await ref.read(settingsRepositoryProvider).saveAgentConversation(updated);
                                if (item.id == _conversationId) setState(() => _conversationTitle = name);
                                items = await ref.read(settingsRepositoryProvider).loadAgentConversations();
                                refreshSheet(() {});
                              }
                            } else if (action == 'delete') {
                              await ref.read(settingsRepositoryProvider).deleteAgentConversation(item.id);
                              if (item.id == _conversationId) await _newChat(persistCurrent: false);
                              items = await ref.read(settingsRepositoryProvider).loadAgentConversations();
                              refreshSheet(() {});
                            }
                          },
                          itemBuilder: (_) => const [
                            PopupMenuItem(value: 'rename', child: Text('重命名')),
                            PopupMenuItem(value: 'delete', child: Text('删除')),
                          ],
                        ),
                      );
                    },
                  )),
            ]),
          ),
        ),
      ),
    );
  }

  /// Refresh the selected model label and its remembered QA concurrency
  /// when the user returns from Settings while this IndexedStack page stays mounted.
  void refreshModelSettings() {
    if (_sending) return;
    unawaited(_loadModelLabel());
  }

  Future<void> _loadModelLabel() async {
    try {
      final settings = await ref.read(settingsRepositoryProvider).loadAgentModel();
      if (!mounted) return;
      setState(() {
        _modelLabel = '${settings.model} · ${settings.provider}';
        _proofreadConcurrency = settings.currentModelProofreadConcurrency;
        _hasCustomBatchSize = settings.hasCustomProofreadBatchSize;
        _proofreadBatchSize = settings.currentModelProofreadBatchSize;
      });
    } catch (_) {
      if (mounted) setState(() => _modelLabel = '模型配置不可用');
    }
  }

  Future<void> _setProofreadBatchSize(int value) async {
    final next = value.clamp(1, 20).toInt();
    setState(() {
      _proofreadBatchSize = next;
      _hasCustomBatchSize = true;
    });
    try {
      final repository = ref.read(settingsRepositoryProvider);
      final current = await repository.loadAgentModel();
      final byModel = Map<String, int>.from(current.proofreadBatchSizeByModel)
        ..[current.proofreadConcurrencyKey] = next;
      await repository.saveAgentModel(AgentModelSettings(
        provider: current.provider,
        model: current.model,
        apiKey: current.apiKey,
        baseUrl: current.baseUrl,
        proofreadConcurrency: current.proofreadConcurrency,
        proofreadConcurrencyByModel: current.proofreadConcurrencyByModel,
        proofreadBatchSize: current.proofreadBatchSize,
        proofreadBatchSizeByModel: byModel,
      ));
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('保存 Agent 每批条数失败：$error')),
        );
      }
    }
  }

  Future<void> _setProofreadConcurrency(int value) async {
    final next = value.clamp(1, 10).toInt();
    if (next != _proofreadConcurrency) setState(() => _proofreadConcurrency = next);
    try {
      final repository = ref.read(settingsRepositoryProvider);
      final current = await repository.loadAgentModel();
      final concurrencyByModel = Map<String, int>.from(
        current.proofreadConcurrencyByModel,
      )..[current.proofreadConcurrencyKey] = next;
      await repository.saveAgentModel(AgentModelSettings(
        provider: current.provider,
        model: current.model,
        apiKey: current.apiKey,
        baseUrl: current.baseUrl,
        proofreadConcurrency: current.proofreadConcurrency,
        proofreadConcurrencyByModel: concurrencyByModel,
        // Preserve the batch-size preference instead of resetting it.
        proofreadBatchSize: current.proofreadBatchSize,
        proofreadBatchSizeByModel: current.proofreadBatchSizeByModel,
      ));
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('保存校对并发设置失败：$error')),
        );
      }
    }
  }

  Future<AgentProjectContext> _loadContext() async {
    final session = ref.read(projectSessionProvider);
    final glossaryRepository = ref.read(glossaryRepositoryProvider);
    await glossaryRepository.ensureBuiltInTerms();
    final project = session.project;
    final entries = session.entries.isNotEmpty || project == null
        ? session.entries
        : await ref.read(entryRepositoryProvider).loadEntries(
            ref.read(entryRepositoryProvider).projectIdFor(project.rootUri),
          );
    return AgentProjectContext(
      projectName: project?.name,
      engineName: project?.engineName,
      entries: entries,
      glossary: await glossaryRepository.load(),
    );
  }

  void _addMessage(String text, {required bool user, bool error = false}) {
    if (user && _conversationTitle == '新对话') {
      _conversationTitle = text.trim().split('\n').first;
      if (_conversationTitle.length > 28) _conversationTitle = '${_conversationTitle.substring(0, 28)}…';
    }
    setState(() => _messages.add(_AgentMessage(text: text, user: user, error: error)));
    unawaited(_persistConversation());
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

  TranslationEntry? _findAgentEntry(List<TranslationEntry> entries, String id) {
    for (final entry in entries) {
      if (entry.id == id) return entry;
    }
    return null;
  }

  Future<Map<String,dynamic>> _executeAgentTool(String name, Map<String,dynamic> args) async {
    final session=ref.read(projectSessionProvider);
    final project=session.project;
    final entries=session.entries.isNotEmpty || project==null
        ? session.entries
        : await ref.read(entryRepositoryProvider).loadEntries(
            ref.read(entryRepositoryProvider).projectIdFor(project.rootUri),
          );
    switch(name) {
      case 'read_project_info':
        if(project==null) return {'selected':false,'message':'尚未选择项目'};
        final translated=entries.where((e)=>e.target?.trim().isNotEmpty==true).length;
        return {'selected':true,'name':project.name,'engine':project.engineName,'engineId':project.engineId,
          'fileCount':project.fileCount,'entryCount':entries.length,'translated':translated,'pending':entries.length-translated};
      case 'read_text_entry':
      case 'compare_translation':
        if(project==null) throw StateError('请先选择项目');
        final id=args['entry_id'] as String;
        final entry=_findAgentEntry(entries,id);
        if(entry==null) throw StateError('找不到条目 ID：$id');
        final result=<String,dynamic>{'id':entry.id,'file':entry.file,'locator':entry.locator,'speaker':entry.speaker,
          'source':entry.source,'translation':entry.target,'context':entry.context};
        if(name=='compare_translation') {
          final tokens=RegExp(r'\\{[^{}]+\\}|%[A-Za-z0-9_]+%|<[^>]+>|\\\\[A-Za-z_]+');
          final numbers=RegExp(r'\\d+(?:[.,]\\d+)?');
          result['sourceTokens']=tokens.allMatches(entry.source).map((m)=>m.group(0)).toList();
          result['targetTokens']=tokens.allMatches(entry.target??'').map((m)=>m.group(0)).toList();
          result['sourceNumbers']=numbers.allMatches(entry.source).map((m)=>m.group(0)).toList();
          result['targetNumbers']=numbers.allMatches(entry.target??'').map((m)=>m.group(0)).toList();
          result['identical']=entry.source==entry.target;
        }
        return result;
      case 'search_glossary':
        final query=(args['query'] as String).trim().toLowerCase();
        final limit=(args['limit'] as int?)??15;
        final terms=await ref.read(glossaryRepositoryProvider).load();
        final matches=terms.where((term)=>term.enabled &&
          (term.source.toLowerCase().contains(query)||term.target.toLowerCase().contains(query)|| (term.note??'').toLowerCase().contains(query)))
          .take(limit).map((term)=>{'source':term.source,'target':term.target,'category':term.category,'note':term.note,'protected':term.protect}).toList();
        return {'query':query,'count':matches.length,'terms':matches};
      case 'save_translation':
        if(project==null) throw StateError('请先选择项目');
        final id=args['entry_id'] as String;
        final translation=args['translation'] as String;
        final entry=entries.where((e)=>e.id==id).firstOrNull;
        if(entry==null) throw StateError('找不到条目 ID：$id');
        final approved=await showDialog<bool>(
          context:context,
          builder:(dialogContext)=>AlertDialog(
            title:const Text('确认保存 Agent 译文'),
            content:Text('文件：${entry.file}\n位置：${entry.locator}\n\n原文：${entry.source}\n\n当前译文：${entry.target??'（空）'}\n\n新译文：$translation\n\n只保存到 App 内译文数据库，不修改游戏原文件。'),
            actions:[TextButton(onPressed:()=>Navigator.pop(dialogContext,false),child:const Text('取消')),
              FilledButton(onPressed:()=>Navigator.pop(dialogContext,true),child:const Text('确认保存'))],
          ),
        );
        if(approved!=true) return {'saved':false,'cancelled':true,'message':'用户取消了保存'};
        final projectId=ref.read(entryRepositoryProvider).projectIdFor(project.rootUri);
        await ref.read(settingsRepositoryProvider).saveAgentUndoSnapshot(id, {
          'projectId': projectId,
          'id': entry.id,
          'file': entry.file,
          'locator': entry.locator,
          'source': entry.source,
          'speaker': entry.speaker,
          'target': entry.target,
          'context': entry.context,
          'status': entry.status.name,
          'savedAt': DateTime.now().millisecondsSinceEpoch,
        });
        _agentUndoEntries[id]=entry;
        final updated=entry.copyWith(target:translation,status:EntryStatus.edited);
        await ref.read(entryRepositoryProvider).saveEntries(projectId,[updated]);
        ref.read(projectSessionProvider.notifier).updateEntries(entries.map((e)=>e.id==id?updated:e).toList());
        if(mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content:const Text('译文已保存到 App 数据库'),
          action:SnackBarAction(label:'撤销',onPressed:()=>_undoAgentTranslation(id)),
        ));
        return {'saved':true,'entryId':id,'backupTranslation':entry.target,'message':'译文已保存；游戏原文件未修改，可使用撤销恢复旧译文'};
      case 'supplement_untranslated':
        if (project == null) throw StateError('请先选择项目');
        final pendingCount = entries.where((entry) =>
          !TranslationEligibility.isDone(entry.source, entry.target)
        ).length;
        if (pendingCount == 0) return {'started': false, 'pending': 0, 'message': '当前项目没有待补充翻译的条目。'};
        final approved = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('确认补全未翻译条目'),
            content: Text('项目：${project.name}\\n待补充：$pendingCount 条\\n\\n只翻译原文非空且译文为空的条目，已有译文和人工编辑不会被覆盖。结果保存到当前项目；不会自动写回游戏原文件。'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
              FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('开始补全')),
            ],
          ),
        );
        if (approved != true) return {'started': false, 'cancelled': true, 'pending': pendingCount};
        final start = widget.onStartTranslation;
        if (start == null) throw StateError('当前页面未连接翻译任务入口。');
        await start(true);
        return {'started': true, 'pendingBefore': pendingCount, 'message': '补全任务已完成或已按任务结果停止；请读取项目进度确认剩余条目。'};
      case 'export_file':
        if(project==null) throw StateError('请先选择项目');
        final approved=await showDialog<bool>(
          context:context,
          builder:(dialogContext)=>AlertDialog(
            title:const Text('确认导出译文'),
            content:Text('将导出项目「${project.name}」的 App 内译文数据为独立 JSON 文件。不会覆盖游戏原文件。'),
            actions:[TextButton(onPressed:()=>Navigator.pop(dialogContext,false),child:const Text('取消')),
              FilledButton(onPressed:()=>Navigator.pop(dialogContext,true),child:const Text('确认导出'))],
          ),
        );
        if(approved!=true) return {'exported':false,'cancelled':true};
        final result=await TranslationExportService().save(
          projectName:project.name,engineId:project.engineId,engineName:project.engineName,
          sourceLanguage:'auto',targetLanguage:'zh-CN',entries:entries,
        );
        return {'exported':true,'directory':result.directoryPath,'resultFile':result.resultFilePath,
          'guideFile':result.guideFilePath,'translatedCount':result.translatedCount};
      default:
        throw StateError('未实现的 Agent 工具：$name');
    }
  }

  Future<void> _undoAgentTranslation(String id) async {
    final project=ref.read(projectSessionProvider).project;
    if(project==null) return;
    final projectId=ref.read(entryRepositoryProvider).projectIdFor(project.rootUri);
    final repository=ref.read(settingsRepositoryProvider);
    final snapshot=await repository.loadAgentUndoSnapshot(id);
    final previous=_agentUndoEntries[id] ?? (snapshot==null ? null : TranslationEntry(
      id: snapshot['id'] as String,
      file: snapshot['file'] as String,
      locator: snapshot['locator'] as String,
      source: snapshot['source'] as String,
      speaker: snapshot['speaker'] as String?,
      target: snapshot['target'] as String?,
      context: snapshot['context'] as String?,
      status: EntryStatus.values.firstWhere(
        (value)=>value.name==(snapshot['status'] as String? ?? 'fresh'),
        orElse:()=>EntryStatus.fresh,
      ),
    ));
    if(previous==null) {
      if(mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('没有找到可恢复的 Agent 备份')));
      return;
    }
    if(snapshot!=null && snapshot['projectId']!=projectId) {
      if(mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('当前项目与备份项目不一致，已阻止撤销')));
      return;
    }
    await ref.read(entryRepositoryProvider).saveEntries(projectId,[previous]);
    await repository.deleteAgentUndoSnapshot(id);
    _agentUndoEntries.remove(id);
    final current=ref.read(projectSessionProvider);
    ref.read(projectSessionProvider.notifier).updateEntries(current.entries.map((e)=>e.id==id?previous:e).toList());
    if(mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('已撤销 Agent 译文保存')));
  }

  Future<void> _stopAgentRun() async {
    _activeRunControl?.cancel();
    if(mounted) setState(()=>_activeToolLabel='正在停止…');
  }

  Future<void> _resumeAgentTask() async {
    if (_sending) return;
    final repository = ref.read(settingsRepositoryProvider);
    final checkpoint = await repository.loadAgentTaskCheckpoint(_conversationId);
    if (checkpoint == null) {
      if (mounted) setState(() => _hasPendingCheckpoint = false);
      return;
    }
    final project = ref.read(projectSessionProvider).project;
    final projectId = project == null ? null : ref.read(entryRepositoryProvider).projectIdFor(project.rootUri);
    if (checkpoint['projectId'] != projectId) {
      if (mounted) _addMessage('检测到上次任务属于其他项目。为避免跨项目操作，已阻止恢复。', user: false, error: true);
      return;
    }
    final rawMessages = checkpoint['messages'];
    if (rawMessages is! List) {
      if (mounted) _addMessage('任务检查点格式无效，无法恢复。', user: false, error: true);
      return;
    }
    final transcript = rawMessages.whereType<Map>().map((item) => Map<String, dynamic>.from(item)).toList();
    final settings = await repository.loadAgentModel();
    if (settings.apiKey.trim().isEmpty) {
      if (mounted) _addMessage('请先配置 Agent API Key，再恢复任务。', user: false, error: true);
      return;
    }
    setState(() {
      _sending = true;
      _activeToolLabel = '正在恢复上次 Agent 任务…';
    });
    final control = AgentRunControl();
    _activeRunControl = control;
    var completed = false;
    try {
      final client = LlmClient(settings.toLlmConfig());
      final loop = AgentToolLoop(client, maxSteps: 10, maxInvalidArgumentRetries: 3);
      final savedStep = (checkpoint['step'] as num?)?.toInt() ?? 0;
      final result = await loop.run(
        messages: transcript,
        control: control,
        executeTool: _executeAgentTool,
        startStep: savedStep + 1,
        onProgress: (tool, step) {
          if (mounted) setState(() {
            _activeTaskStep = step;
            _activeToolLabel = '恢复 · 第 $step 步 · 正在调用：$tool';
            _taskEvents.add(_AgentTaskEvent(step: step, tool: tool, status: '执行中', detail: '恢复任务中'));
            if (_taskEvents.length > 20) _taskEvents.removeAt(0);
          });
        },
        onToolResult: (tool, step, result, error) {
          final summary = error != null ? error.toString() : (result == null ? '完成' : jsonEncode(result));
          if (mounted) setState(() {
            final event = _taskEvents.lastWhere(
              (item) => item.step == step && item.tool == tool && item.status == '执行中',
              orElse: () => _AgentTaskEvent(step: step, tool: tool, status: '执行中', detail: ''),
            );
            event.status = error == null ? '已完成' : '失败';
            event.detail = summary.length > 260 ? '${summary.substring(0, 260)}…' : summary;
            _activeToolLabel = '恢复 · 第 $step 步 · $tool ${error == null ? '已完成' : '失败'}';
          });
        },
        onCheckpoint: (step, messages) => repository.saveAgentTaskCheckpoint(_conversationId, {
          ...checkpoint,
          'step': step,
          'messages': messages,
          'updatedAt': DateTime.now().millisecondsSinceEpoch,
          'status': 'checkpointed',
        }),
      );
      await repository.clearAgentTaskCheckpoint(_conversationId);
      completed = true;
      if (mounted) {
        setState(() => _hasPendingCheckpoint = false);
        _addMessage(result.text.isEmpty ? 'Agent 已恢复并完成剩余步骤。' : result.text, user: false);
      }
    } catch (error) {
      if (mounted) _addMessage('恢复 Agent 任务失败：$error', user: false, error: true);
    } finally {
      _activeRunControl = null;
      if (mounted) setState(() {
        _sending = false;
        _activeToolLabel = null;
        _hasPendingCheckpoint = !completed;
      });
    }
  }

  Future<void> _testAgentTools() async {
    if (_sending) return;
    setState(() {
      _sending = true;
      _activeToolLabel = '正在测试模型的 Function Calling 能力…';
    });
    try {
      final settings = await ref.read(settingsRepositoryProvider).loadAgentModel();
      if (settings.apiKey.trim().isEmpty) {
        throw StateError('请先在「设置 → Agent 模型」配置 API Key。');
      }
      final client = LlmClient(settings.toLlmConfig());
      final response = await client.completeWithTools(
        tools: AgentToolProtocol.openAiTools,
        messages: [
          {'role': 'system', 'content': '你正在执行工具调用能力测试。必须调用 read_project_info 工具，不要只用文字回答。'},
          {'role': 'user', 'content': '请调用 read_project_info，读取当前项目基本信息。'},
        ],
      );
      if (!response.hasToolCalls) {
        throw StateError('模型没有返回 tool_calls。它可能不支持 Function Calling，或没有遵循工具调用要求。');
      }
      final call = response.toolCalls.first;
      if (call.name != 'read_project_info') {
        throw StateError('模型调用了意外工具「${call.name}」，预期 read_project_info。');
      }
      final definition = AgentToolProtocol.byName[call.name]!;
      const validator = AgentToolArgumentValidator();
      final args = validator.decodeAndValidate(definition, call.arguments);
      final result = await _executeAgentTool(call.name, args);
      await _recordAgentEvent('agent_tool_test', 'Function Calling 测试成功；工具：${call.name}；结果：${jsonEncode(result)}');
      if (mounted) {
        _addMessage('Agent 工具测试成功。模型已正确返回 tool_calls，并成功执行 read_project_info。实际线路：${client.lastSuccessfulRoute ?? settings.model}', user: false);
      }
    } catch (error) {
      await _recordAgentEvent('agent_tool_test_failed', 'Function Calling 测试失败：$error');
      if (mounted) _addMessage('Agent 工具测试失败：$error', user: false, error: true);
    } finally {
      if (mounted) setState(() {
        _sending = false;
        _activeToolLabel = null;
      });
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
    _controller.clear();
    _addMessage(message, user: true);
    setState(() {
      _sending = true;
      _activeTaskStep = 0;
      _taskEvents.clear();
      _activeToolLabel = '正在准备 Agent 任务…';
    });
    try {
      final settingsRepository = ref.read(settingsRepositoryProvider);
      final settings = await settingsRepository.loadAgentModel();
      if (settings.apiKey.trim().isEmpty) throw StateError('请先到「设置 → Agent 模型」单独配置 Agent API Key。');
      final llmClient = LlmClient(settings.toLlmConfig());
      final previousMessages = _messages.take(_messages.length - 1).toList();
      final rawHistory = previousMessages.map((item) {
        final clipped = item.text.length > 6000 ? '${item.text.substring(0, 6000)}…' : item.text;
        return '${item.user ? '用户' : 'Agent'}：$clipped';
      }).toList();
      const contextWindow = AgentContextWindow();
      final history = contextWindow.compactHistory(rawHistory);
      final historyText = history.join('\n---\n');
      await _recordAgentEvent(
        'agent_context_compacted',
        '对话历史：${previousMessages.length} 条；压缩后：${history.length} 段；估算 Token：${contextWindow.estimateTokens(historyText)}。',
      );
      final control=AgentRunControl();
      _activeRunControl=control;
      final transcript=<Map<String,dynamic>>[
        {'role':'system','content':GameTranslationAgent.systemPrompt+'\n你可以调用工具读取当前项目数据。所有写入工具都会要求用户确认。'},
        ...history.map((line)=>{'role':'user','content':line}),
        {'role':'user','content':message},
      ];
      final loop=AgentToolLoop(llmClient,maxSteps:10,maxInvalidArgumentRetries:3);
      final activeProject=ref.read(projectSessionProvider).project;
      final activeProjectId=activeProject==null ? null : ref.read(entryRepositoryProvider).projectIdFor(activeProject.rootUri);
      await settingsRepository.saveAgentTaskCheckpoint(_conversationId, {
        'conversationId':_conversationId,
        'projectId':activeProjectId,
        'step':0,
        'messages':transcript,
        'updatedAt':DateTime.now().millisecondsSinceEpoch,
        'status':'running',
      });
      final result=await loop.run(
        messages:transcript,
        control:control,
        executeTool:_executeAgentTool,
        onProgress:(tool,step){
          if(mounted) setState(() {
            _activeTaskStep = step;
            _activeToolLabel = '第 $step 步 · 正在调用：$tool';
            _taskEvents.add(_AgentTaskEvent(step: step, tool: tool, status: '执行中', detail: '正在等待工具结果'));
            if (_taskEvents.length > 20) _taskEvents.removeAt(0);
          });
          unawaited(_recordAgentEvent('agent_tool_call','第 $step 步调用工具：$tool'));
        },
        onToolResult:(tool,step,result,error){
          final summary = error != null
              ? error.toString()
              : (result == null ? '完成' : jsonEncode(result));
          if(mounted) setState(() {
            final event = _taskEvents.lastWhere(
              (item) => item.step == step && item.tool == tool && item.status == '执行中',
              orElse: () => _AgentTaskEvent(step: step, tool: tool, status: '执行中', detail: ''),
            );
            event.status = error == null ? '已完成' : '失败';
            event.detail = summary.length > 260 ? '${summary.substring(0, 260)}…' : summary;
            _activeToolLabel = error == null ? '第 $step 步 · $tool 已完成' : '第 $step 步 · $tool 执行失败';
          });
          unawaited(_recordAgentEvent(
            error == null ? 'agent_tool_result' : 'agent_tool_error',
            '第 $step 步 · $tool · ${error == null ? '完成' : '失败'}：${summary.length > 500 ? summary.substring(0, 500) : summary}',
          ));
        },
        onCheckpoint:(step,checkpointMessages) async {
          final activeProject=ref.read(projectSessionProvider).project;
          final activeProjectId=activeProject==null ? null : ref.read(entryRepositoryProvider).projectIdFor(activeProject.rootUri);
          await settingsRepository.saveAgentTaskCheckpoint(_conversationId, {
            'conversationId':_conversationId,
            'projectId':activeProjectId,
            'step':step,
            'messages':checkpointMessages,
            'updatedAt':DateTime.now().millisecondsSinceEpoch,
            'status':'checkpointed',
          });
        },
      );
      await settingsRepository.clearAgentTaskCheckpoint(_conversationId);
      await _recordDailyUsage();
      final route=llmClient.lastSuccessfulRoute ?? '${settings.provider} · ${settings.model}';
      if(mounted) setState(()=>_modelLabel='实际使用：$route');
      await _recordAgentEvent('agent_tool_loop','Agent 工具循环结束；步骤：${result.steps}；工具调用：${result.toolCalls}；线路：$route');
      _addMessage(result.text.isEmpty?'Agent 已完成工具处理。':result.text,user:false);
    } catch (error) {
      await _recordAgentEvent('agent_error', 'Agent 调用失败：$error');
      _addMessage('Agent 调用失败：$error', user: false, error: true);
    } finally {
      _activeRunControl=null;
      if (mounted) setState(() { _sending = false; _activeToolLabel=null; });
    }
  }

  Future<void> _requestTranslation() async {
    if (_sending) return;
    final session = ref.read(projectSessionProvider);
    if (session.project == null || session.entries.isEmpty) {
      _addMessage('还没有可翻译的游戏文本。请先到「项目」页面导入游戏并提取文本。', user: false, error: true);
      return;
    }
    final pending = session.entries.where((entry) => !TranslationEligibility.isDone(entry.source, entry.target)).length;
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
    await widget.onStartTranslation?.call(false);
  }

  Future<bool> _runAiProofread({bool autoApply = false, bool rethrowOnError = false, bool includeAllTranslated = false}) async {
    if (_sending) return false;
    final projectRootAtStart = ref.read(projectSessionProvider).project?.rootUri;
    // Freeze run settings and checkpoint identity for the whole async job. The
    // user may switch chats or adjust preferences while requests are in flight.
    final qaConversationId = _conversationId;
    final qaConcurrency = _proofreadConcurrency.clamp(1, 10).toInt();
    final qaMode = _mode;
    final qaAllowStylePolish = _allowStylePolish;
    if (projectRootAtStart == null) {
      _addMessage('请先选择一个游戏项目，再运行 AI 校对。', user: false, error: true);
      return false;
    }
    final qaControl = AgentRunControl();
    _activeRunControl = qaControl;
    setState(() { _sending = true; _activeToolLabel = '正在准备 AI 校对…'; });
    _lastProofreadAppliedChanges = false;
    try {
      final projectContext = await _loadContext();
      if (qaControl.isCancelled) throw StateError('AI 校对任务已取消');
      final currentEntries = projectContext.entries;
      final projectEntryCount = currentEntries.length;
      // Deep mode checks translated rows directly so fluency issues are not
      // limited to entries already caught by local heuristics.
      final findings = includeAllTranslated
          ? currentEntries
              .where((entry) =>
                  entry.status != EntryStatus.edited &&
                  entry.status != EntryStatus.skipped &&
                  entry.target?.trim().isNotEmpty == true)
              .take(5000)
              .map((entry) => AgentQualityFinding(
                    entry: entry,
                    reasons: const ['完整语言质量检查：语义、自然度、语病、翻译腔与术语一致性'],
                  ))
              .toList()
          : await projectContext.qualityCandidates(
              limit: includeAllTranslated ? 5000 : 200,
              scanLimit: projectEntryCount,
            );
      if (qaControl.isCancelled) throw StateError('AI 校对任务已取消');
      if (findings.isEmpty) {
        _addMessage('本地规则没有筛出明显风险文本。没有命中不代表所有译文都完美。', user: false);
        return true;
      }
      if (qaControl.isCancelled) throw StateError('AI 校对任务已取消');
      final approved = autoApply ? true : await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('确认 AI 抽查校对'),
          content: Text(includeAllTranslated ? '将对最多 5000 条已有译文执行完整 AI 语言检查，覆盖语义、自然度、语病、翻译腔和术语一致性；跳过人工编辑锁定的条目。按每批 20 条调用模型，只发送当前批次的文本和必要上下文，不会上传整个项目。\\n\\n是否继续？' : '本地规则从项目文本中筛出 ${findings.length} 条可疑译文。将按每批 10 条调用模型，只发送候选条目的原文、译文和必要上下文，不会上传整个项目。辅助模式最多处理 200 条候选。\\n\\n是否继续？'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('开始校对')),
          ],
        ),
      );
      if (approved != true || !mounted) return false;
      final settingsRepository = ref.read(settingsRepositoryProvider);
      final settings = await settingsRepository.loadAgentModel();
      if (settings.apiKey.trim().isEmpty) throw StateError('请先到「设置 → Agent 模型」配置独立 API Key。');
      final llmClient = LlmClient(settings.toLlmConfig());
      final agent = GameTranslationAgent(llmClient);
      final suggestions = <AgentProofreadSuggestion>[];
      final assessments = <AgentQualityAssessment>[];
      final findingById = {for (final finding in findings) finding.entry.id: finding.entry};
      // Batch size per mode. The agent's proofread request accepts up to 20
      // entries (GameTranslationAgent.proofread takes .take(20)), but the UI
      // was feeding it 5 at a time, so most of each request's capacity sat
      // idle and every run took 4x as many round trips. Deep mode does the
      // full-corpus pass, so it uses the full 20; assisted mode checks only
      // risk candidates and uses 10 to keep JSON responses small.
      // Manual per-model batch size (1..20). When the user has never adjusted
      // it for this model, keep the original per-mode defaults: deep=20,
      // assisted=10. Once adjusted, the manual value always wins.
      final qaBatchSize = (_hasCustomBatchSize
              ? _proofreadBatchSize
              : (qaMode == AgentMode.deep ? 20 : 10))
          .clamp(1, 20)
          .toInt();
      final fingerprint = jsonEncode({
        'projectRoot': projectRootAtStart,
        'qaBatchSize': qaBatchSize,
        'qaPromptVersion': 2,
        'entries': findings.map((finding) => [
          finding.entry.id,
          finding.entry.file,
          finding.entry.locator,
          finding.entry.speaker,
          finding.entry.source,
          finding.entry.target,
          finding.entry.context,
        ]).toList(),
        'mode': qaMode.name,
        'includeAllTranslated': includeAllTranslated,
        'allowStylePolish': qaAllowStylePolish,
        'provider': settings.provider,
        'model': settings.model,
        'glossary': projectContext.glossary.map((term) => [
          term.source, term.target, term.note, term.category, term.lang, term.protect, term.enabled,
        ]).toList(),
      });
      final savedCheckpoint = await settingsRepository.loadAgentTaskCheckpoint('qa-$qaConversationId');
      final totalQaBatches = (findings.length + qaBatchSize - 1) ~/ qaBatchSize;
      final checkpointValid = savedCheckpoint != null &&
          savedCheckpoint['fingerprint'] == fingerprint &&
          savedCheckpoint['suggestions'] is List &&
          savedCheckpoint['assessments'] is List &&
          savedCheckpoint['completedBatchEntryIds'] is Map;
      final completedBatches = <int>{};
      if (checkpointValid && savedCheckpoint['completedBatches'] is List) {
        final savedBatchEntries = Map<String, dynamic>.from(
          savedCheckpoint['completedBatchEntryIds'] as Map,
        );
        for (final rawIndex in savedCheckpoint['completedBatches'] as List) {
          if (rawIndex is! num) continue;
          final batchIndex = rawIndex.toInt();
          if (batchIndex < 0 || batchIndex >= totalQaBatches) continue;
          final start = batchIndex * qaBatchSize;
          final end = (start + qaBatchSize).clamp(0, findings.length).toInt();
          final expectedIds = findings.sublist(start, end).map((item) => item.entry.id).toSet();
          final rawIds = savedBatchEntries['$batchIndex'];
          if (rawIds is! List) continue;
          final storedIds = rawIds.whereType<String>().toSet();
          if (storedIds.length == expectedIds.length && storedIds.containsAll(expectedIds)) {
            completedBatches.add(batchIndex);
          }
        }
      }
      if (checkpointValid) {
        final rawAssessments = savedCheckpoint['assessments'];
        if (rawAssessments is List) {
          for (final raw in rawAssessments) {
            if (raw is! Map) continue;
            final entry = findingById[raw['id']?.toString()];
            if (entry == null) continue;
            assessments.add(AgentQualityAssessment(
              entry: entry,
              score: (raw['score'] as num?)?.toInt() ?? 0,
              semanticScore: (raw['semanticScore'] as num?)?.toInt() ?? 0,
              naturalnessScore: (raw['naturalnessScore'] as num?)?.toInt() ?? 0,
              contextScore: (raw['contextScore'] as num?)?.toInt() ?? 0,
              terminologyScore: (raw['terminologyScore'] as num?)?.toInt() ?? 0,
              expressionScore: (raw['expressionScore'] as num?)?.toInt() ?? 0,
              summary: raw['summary']?.toString() ?? '',
            ));
          }
        }
        for (final raw in savedCheckpoint['suggestions'] as List) {
          if (raw is! Map) continue;
          final entry = findingById[raw['id']?.toString()];
          if (entry == null) continue;
          suggestions.add(AgentProofreadSuggestion(
            entry: entry,
            suggestedTranslation: raw['suggestedTranslation']?.toString() ?? '',
            issue: raw['issue']?.toString() ?? '译文质量',
            explanation: raw['explanation']?.toString() ?? '',
            severity: raw['severity']?.toString() ?? '一般',
            category: raw['category']?.toString() ?? '表达质量',
            score: (raw['score'] as num?)?.toInt() ?? 0,
            semanticScore: (raw['semanticScore'] as num?)?.toInt() ?? 0,
            naturalnessScore: (raw['naturalnessScore'] as num?)?.toInt() ?? 0,
            contextScore: (raw['contextScore'] as num?)?.toInt() ?? 0,
            terminologyScore: (raw['terminologyScore'] as num?)?.toInt() ?? 0,
            expressionScore: (raw['expressionScore'] as num?)?.toInt() ?? 0,
          ));
        }
        final restoredAssessmentIds = assessments.map((item) => item.entry.id).toSet();
        completedBatches.removeWhere((batchIndex) {
          final start = batchIndex * qaBatchSize;
          final end = (start + qaBatchSize).clamp(0, findings.length).toInt();
          final expectedIds = findings.sublist(start, end).map((item) => item.entry.id).toSet();
          return !restoredAssessmentIds.containsAll(expectedIds);
        });
        await _recordAgentEvent('agent_qa_checkpoint_restored',
          '恢复校对进度：已完成 ${completedBatches.length} / ${(findings.length + qaBatchSize - 1) ~/ qaBatchSize} 批；已恢复 ${suggestions.length} 条候选建议。');
      } else if (savedCheckpoint != null) {
        await settingsRepository.clearAgentTaskCheckpoint('qa-$qaConversationId');
      }
      var completedEntriesInWindow = 0;
      var activeQaConcurrency = qaConcurrency;
      Future<Map<String, Object?>> processQaBatch(int offset) async {
        final batchIndex = offset ~/ qaBatchSize;
        final end = (offset + qaBatchSize).clamp(0, findings.length).toInt();
        final batch = findings.sublist(offset, end);
        final batchSuggestions = <AgentProofreadSuggestion>[];
        final batchAssessments = <AgentQualityAssessment>[];
        Object? batchError;
        for (var attempt = 0; attempt < 3; attempt++) {
          // Each retry is a fresh attempt. Never retain partial findings from
          // a response that failed while parsing or validating its JSON.
          batchSuggestions.clear();
          batchAssessments.clear();
          try {
            batchSuggestions.addAll(await agent.proofread(
              findings: batch,
              mode: qaMode,
              allowStylePolish: qaAllowStylePolish,
              glossary: projectContext.glossary,
              contextEntries: projectContext.entries,
              assessments: batchAssessments,
              cancelToken: qaControl.cancelToken,
              batchLimit: qaBatchSize,
            ));
            batchError = null;
            completedEntriesInWindow += batch.length;
            if (mounted && !qaControl.isCancelled) {
              setState(() => _activeToolLabel =
                  '并发 AI 校对中 ${completedBatches.length * qaBatchSize + completedEntriesInWindow} / ${findings.length}（当前并发 $activeQaConcurrency）');
            }
            break;
          } catch (error) {
            batchError = error;
            final message = error.toString().toLowerCase();
            final retryable = error is FormatException ||
                message.contains('unexpected end of input') ||
                message.contains('质量评分不完整') ||
                message.contains('校对模型返回格式错误') ||
                message.contains('429') ||
                message.contains('rate limit') ||
                message.contains('502') ||
                message.contains('503') ||
                message.contains('504') ||
                message.contains('timeout') ||
                message.contains('socketexception') ||
                message.contains('connection reset') ||
                message.contains('temporarily unavailable');
            if (qaControl.isCancelled || !retryable || attempt == 2) break;
            await _recordAgentEvent(
              'agent_proofread_batch_retry',
              '第 ${batchIndex + 1} 批校对遇到临时网络/API错误，准备第 ${attempt + 2} 次尝试：$error',
            );
            if (mounted) {
              setState(() => _activeToolLabel = '第 ${batchIndex + 1} 批暂时失败，正在重试（${attempt + 2}/3）');
            }
            await Future<void>.delayed(Duration(seconds: attempt + 1));
          }
        }
        if (qaControl.isCancelled) throw StateError('AI 校对任务已取消');
        return {
          'index': batchIndex,
          'suggestions': batchSuggestions,
          'assessments': batchAssessments,
          'error': batchError,
        };
      }

      Future<void> saveQaCheckpoint({
        String? verificationFingerprint,
        Set<int>? verificationCompletedBatches,
        Set<String>? approvedSuggestionIds,
      }) async {
        await settingsRepository.saveAgentTaskCheckpoint('qa-$qaConversationId', {
          'type': 'agent_qa',
          'fingerprint': fingerprint,
          'projectRoot': projectRootAtStart,
          'totalBatches': (findings.length + qaBatchSize - 1) ~/ qaBatchSize,
          'completedBatches': completedBatches.toList()..sort(),
          'completedBatchEntryIds': {
            for (final batchIndex in completedBatches)
              '$batchIndex': findings
                  .skip(batchIndex * qaBatchSize)
                  .take(qaBatchSize)
                  .map((item) => item.entry.id)
                  .toList(),
          },
          'assessments': assessments.map((item) => {
            'id': item.entry.id,
            'score': item.score,
            'semanticScore': item.semanticScore,
            'naturalnessScore': item.naturalnessScore,
            'contextScore': item.contextScore,
            'terminologyScore': item.terminologyScore,
            'expressionScore': item.expressionScore,
            'summary': item.summary,
          }).toList(),
          'suggestions': suggestions.map((item) => {
            'id': item.entry.id,
            'suggestedTranslation': item.suggestedTranslation,
            'issue': item.issue,
            'explanation': item.explanation,
            'severity': item.severity,
            'category': item.category,
            'score': item.score,
            'semanticScore': item.semanticScore,
            'naturalnessScore': item.naturalnessScore,
            'contextScore': item.contextScore,
            'terminologyScore': item.terminologyScore,
            'expressionScore': item.expressionScore,
          }).toList(),
          if (verificationFingerprint != null) 'verificationFingerprint': verificationFingerprint,
          if (verificationCompletedBatches != null) 'verificationCompletedBatches': verificationCompletedBatches.toList()..sort(),
          if (verificationCompletedBatches != null && verificationFingerprint != null)
            'verificationBatchEntryIds': {
              for (final batchIndex in verificationCompletedBatches)
                '$batchIndex': suggestions
                    .skip(batchIndex * qaBatchSize)
                    .take(qaBatchSize)
                    .map((item) => item.entry.id)
                    .toList(),
            },
          if (approvedSuggestionIds != null) 'approvedSuggestionIds': approvedSuggestionIds.toList()..sort(),
          'updatedAt': DateTime.now().toIso8601String(),
        });
      }

      // Keep each request small; independently schedule a configurable
      // number of batches so QA throughput does not depend on translation concurrency.
      var offset = 0;
      var rateLimitRecoveryAttempts = 0;
      while (offset < findings.length) {
        if (!mounted || qaControl.isCancelled) throw StateError('AI 校对任务已取消');
        final windowConcurrency = activeQaConcurrency;
        final windowSize = windowConcurrency * qaBatchSize;
        final remainingBatches = ((findings.length - offset) / qaBatchSize).ceil();
        final offsets = List<int>.generate(
          remainingBatches.clamp(0, windowConcurrency).toInt(),
          (index) => offset + index * qaBatchSize,
        ).where((value) => !completedBatches.contains(value ~/ qaBatchSize)).toList();
        if (offsets.isEmpty) {
          offset += windowSize;
          continue;
        }
        var rateLimitHitInWindow = false;
        final doneBefore = completedBatches.length * qaBatchSize;
        setState(() => _activeToolLabel =
            '并发 AI 校对中 $doneBefore / ${findings.length}（当前并发 $windowConcurrency）');
        final results = await Future.wait(offsets.map(processQaBatch));
        if (qaControl.isCancelled) throw StateError('AI 校对任务已取消');
        Object? firstBatchError;
        for (final result in results) {
          final batchIndex = result['index'] as int;
          final error = result['error'];
          if (error == null) {
            suggestions.addAll(result['suggestions'] as List<AgentProofreadSuggestion>);
            assessments.addAll(result['assessments'] as List<AgentQualityAssessment>);
            completedBatches.add(batchIndex);
          } else {
            final message = error.toString().toLowerCase();
            if (message.contains('429') || message.contains('rate limit') ||
                message.contains('too many requests')) {
              rateLimitHitInWindow = true;
            }
            firstBatchError ??= error;
          }
        }
        await saveQaCheckpoint();
        if (firstBatchError != null) {
          if (rateLimitHitInWindow && rateLimitRecoveryAttempts < 2 && !qaControl.isCancelled) {
            rateLimitRecoveryAttempts++;
            activeQaConcurrency = activeQaConcurrency > 1
                ? (activeQaConcurrency / 2).floor()
                : 1;
            if (mounted) {
              setState(() => _activeToolLabel =
                  '服务商触发限流，已将校对并发降至 $activeQaConcurrency，正在恢复失败批次…');
            }
            await Future<void>.delayed(Duration(seconds: 2 * rateLimitRecoveryAttempts));
            continue; // Successful batches are checkpointed; only failed batches rerun.
          }
          throw firstBatchError;
        }
        rateLimitRecoveryAttempts = 0;
        completedEntriesInWindow = 0;
        offset += windowSize;
        if (activeQaConcurrency < qaConcurrency) activeQaConcurrency++;
      }
      if (autoApply && suggestions.isNotEmpty) {
        setState(() => _activeToolLabel = '正在进行第二轮独立语义与格式复核（并发 $qaConcurrency）');
        final beforeVerification = suggestions.length;
        // Verification has its own fingerprint and per-batch checkpoint. A
        // changed candidate set invalidates only the second-pass progress.
        final verificationFingerprint = jsonEncode(suggestions.map((item) => [
          item.entry.id,
          item.entry.source,
          item.entry.target,
          item.suggestedTranslation,
          item.issue,
          item.explanation,
        ]).toList());
        final totalVerificationBatches = (suggestions.length + qaBatchSize - 1) ~/ qaBatchSize;
        final verificationStateValid = checkpointValid &&
            savedCheckpoint['verificationFingerprint'] == verificationFingerprint &&
            savedCheckpoint['verificationBatchEntryIds'] is Map;
        final verificationCompletedBatches = <int>{};
        final currentSuggestionIds = suggestions.map((item) => item.entry.id).toSet();
        final approvedSuggestionIds = <String>{
          if (verificationStateValid && savedCheckpoint['approvedSuggestionIds'] is List)
            ...(savedCheckpoint['approvedSuggestionIds'] as List)
                .whereType<String>()
                .where(currentSuggestionIds.contains),
        };
        if (verificationStateValid && savedCheckpoint['verificationCompletedBatches'] is List) {
          final savedVerificationEntries = Map<String, dynamic>.from(
            savedCheckpoint['verificationBatchEntryIds'] as Map,
          );
          for (final rawIndex in savedCheckpoint['verificationCompletedBatches'] as List) {
            if (rawIndex is! num) continue;
            final batchIndex = rawIndex.toInt();
            if (batchIndex < 0 || batchIndex >= totalVerificationBatches) continue;
            final start = batchIndex * qaBatchSize;
            final end = (start + qaBatchSize).clamp(0, suggestions.length).toInt();
            final expectedIds = suggestions.sublist(start, end).map((item) => item.entry.id).toSet();
            final rawIds = savedVerificationEntries['$batchIndex'];
            if (rawIds is! List) continue;
            final storedIds = rawIds.whereType<String>().toSet();
            if (storedIds.length == expectedIds.length && storedIds.containsAll(expectedIds)) {
              verificationCompletedBatches.add(batchIndex);
            }
          }
        }
        Future<Map<String, Object?>> processVerificationBatch(int offset) async {
          if (qaControl.isCancelled) throw StateError('AI 校对任务已取消');
          final batchIndex = offset ~/ qaBatchSize;
          final end = (offset + qaBatchSize).clamp(0, suggestions.length).toInt();
          try {
            final approvedIds = await agent.verifyProofreadSuggestions(
              suggestions: suggestions.sublist(offset, end),
              glossary: projectContext.glossary,
              cancelToken: qaControl.cancelToken,
              batchLimit: qaBatchSize,
            );
            return {'index': batchIndex, 'approved': approvedIds, 'error': null};
          } catch (error) {
            return {'index': batchIndex, 'approved': <String>{}, 'error': error};
          }
        }

        var verificationOffset = 0;
        var verificationRecoveryAttempts = 0;
        while (verificationOffset < suggestions.length) {
          if (!mounted || qaControl.isCancelled) throw StateError('AI 校对任务已取消');
          final windowConcurrency = activeQaConcurrency;
          final windowSize = windowConcurrency * qaBatchSize;
          final remainingBatches = ((suggestions.length - verificationOffset) / qaBatchSize).ceil();
          final offsets = List<int>.generate(
            remainingBatches.clamp(0, windowConcurrency),
            (index) => verificationOffset + index * qaBatchSize,
          ).where((value) => !verificationCompletedBatches.contains(value ~/ qaBatchSize)).toList();
          if (offsets.isEmpty) {
            verificationOffset += windowSize;
            continue;
          }
          final results = await Future.wait(offsets.map(processVerificationBatch));
          if (qaControl.isCancelled) throw StateError('AI 校对任务已取消');
          Object? firstVerificationError;
          var verificationRateLimitHit = false;
          for (final result in results) {
            final batchIndex = result['index'] as int;
            final error = result['error'];
            if (error == null) {
              approvedSuggestionIds.addAll(result['approved'] as Set<String>);
              verificationCompletedBatches.add(batchIndex);
            } else {
              final message = error.toString().toLowerCase();
              if (message.contains('429') || message.contains('rate limit') ||
                  message.contains('too many requests')) {
                verificationRateLimitHit = true;
              }
              firstVerificationError ??= error;
            }
          }
          await saveQaCheckpoint(
            verificationFingerprint: verificationFingerprint,
            verificationCompletedBatches: verificationCompletedBatches,
            approvedSuggestionIds: approvedSuggestionIds,
          );
          if (firstVerificationError != null) {
            if (verificationRateLimitHit && verificationRecoveryAttempts < 2 &&
                !qaControl.isCancelled) {
              verificationRecoveryAttempts++;
              activeQaConcurrency = activeQaConcurrency > 1
                  ? (activeQaConcurrency / 2).floor()
                  : 1;
              if (mounted) {
                setState(() => _activeToolLabel =
                    '二次复核触发限流，已将并发降至 $activeQaConcurrency，正在重试失败批次…');
              }
              await Future<void>.delayed(Duration(seconds: 2 * verificationRecoveryAttempts));
              continue;
            }
            throw firstVerificationError;
          }
          verificationRecoveryAttempts = 0;
          verificationOffset += windowSize;
          if (activeQaConcurrency < qaConcurrency) activeQaConcurrency++;
        }
        suggestions.removeWhere((item) => !approvedSuggestionIds.contains(item.entry.id));
        await _recordAgentEvent(
          'agent_proofread_second_pass',
          '二次复核完成；候选建议：$beforeVerification；通过：${suggestions.length}；拒绝或未获批准：${beforeVerification - suggestions.length}。',
        );
      }
      final route = llmClient.lastSuccessfulRoute ?? '${settings.provider} · ${settings.model}';
      if (mounted) setState(() => _modelLabel = '实际使用：$route');
      await _recordAgentEvent('agent_ai_proofread', 'AI 抽查校对完成；候选：${findings.length}；有效建议：${suggestions.length}；实际线路：$route；尝试线路：${llmClient.lastAttemptedRoutes.join(' → ')}。');
      final severityCounts = <String, int>{
        for (final severity in ['严重', '重要', '一般', '可选'])
          severity: suggestions.where((item) => item.severity == severity).length,
      };
      final averageScore = assessments.isEmpty
          ? 0
          : (assessments.fold<int>(0, (sum, item) => sum + item.score) / assessments.length).round();
      final scoreBands = <String, int>{
        '优秀（90-100）': assessments.where((item) => item.score >= 90).length,
        '良好（80-89）': assessments.where((item) => item.score >= 80 && item.score < 90).length,
        '合格（60-79）': assessments.where((item) => item.score >= 60 && item.score < 80).length,
        '待改进（0-59）': assessments.where((item) => item.score < 60).length,
      };
      final assessmentCoverage = assessments.map((item) => item.entry.id).toSet().length;
      int dimensionAverage(int Function(AgentQualityAssessment) value) =>
          assessments.isEmpty
              ? 0
              : (assessments.fold<int>(0, (sum, item) => sum + value(item)) /
                      assessments.length)
                  .round();
      final dimensionSummary = [
        '语义 ${dimensionAverage((item) => item.semanticScore)}/30',
        '自然度 ${dimensionAverage((item) => item.naturalnessScore)}/25',
        '上下文 ${dimensionAverage((item) => item.contextScore)}/20',
        '术语格式 ${dimensionAverage((item) => item.terminologyScore)}/15',
        '表达情绪 ${dimensionAverage((item) => item.expressionScore)}/10',
      ].join(' · ');
      final lowestAssessments = [...assessments]
        ..sort((a, b) => a.score.compareTo(b.score));
      final needsReviewSummary = lowestAssessments.take(10).map((item) =>
        '${item.score}分｜${item.entry.file}｜${item.entry.locator}｜${item.summary}'
      ).join('\\n');
      final manualLockedCount = currentEntries.where((entry) => entry.status == EntryStatus.edited).length;
      final report = [
        'Agent 校对质量报告',
        '本次检查条目：${findings.length}（完整语言检查最多 5000 条）',
        '人工编辑保护：跳过 $manualLockedCount 条',
        '已获得质量评分：$assessmentCoverage / ${findings.length} 条',
        '全体已评分译文平均分：$averageScore / 100',
        '维度平均分：$dimensionSummary',
        '质量分布：${scoreBands.entries.map((item) => '${item.key} ${item.value} 条').join(' · ')}',
        '通过安全检查的修改建议：${suggestions.length}',
        '建议严重度：严重 ${severityCounts['严重']} · 重要 ${severityCounts['重要']} · 一般 ${severityCounts['一般']} · 可选 ${severityCounts['可选']}',
        '评分维度：语义 30 · 自然度 25 · 上下文 20 · 术语格式 15 · 表达情绪 10',
        '模型线路：$route',
        if (needsReviewSummary.isNotEmpty) '优先复查的低分条目（最多 10 条）：\\n$needsReviewSummary',
      ].join('\n');
      await _recordAgentEvent('agent_quality_report', report);
      String? qualityReportUri;
      try {
        final projectName = ref.read(projectSessionProvider).project?.name ?? 'GameTranslator';
        qualityReportUri = await TranslationExportService().saveQualityReport(
          projectName: projectName,
          reportText: report,
          assessments: assessments.map((item) => <String, Object?>{
            'entryId': item.entry.id,
            'file': item.entry.file,
            'locator': item.entry.locator,
            'speaker': item.entry.speaker,
            'source': item.entry.source,
            'translation': item.entry.target,
            'score': item.score,
            'semanticScore': item.semanticScore,
            'naturalnessScore': item.naturalnessScore,
            'contextScore': item.contextScore,
            'terminologyScore': item.terminologyScore,
            'expressionScore': item.expressionScore,
            'summary': item.summary,
          }).toList(),
          suggestions: suggestions.map((item) => <String, Object?>{
            'entryId': item.entry.id,
            'file': item.entry.file,
            'locator': item.entry.locator,
            'source': item.entry.source,
            'currentTranslation': item.entry.target,
            'suggestedTranslation': item.suggestedTranslation,
            'issue': item.issue,
            'explanation': item.explanation,
            'severity': item.severity,
            'category': item.category,
            'score': item.calculatedScore,
          }).toList(),
        );
      } catch (error) {
        await _recordAgentEvent('agent_quality_report_export_failed', error.toString());
      }
      _addMessage(
        qualityReportUri == null
            ? report
            : '$report\\n\\n质量报告已导出：$qualityReportUri',
        user: false,
      );

      if (suggestions.isEmpty) {
        await settingsRepository.clearAgentTaskCheckpoint('qa-$qaConversationId');
        _addMessage('没有返回通过安全检查的修改建议，没有改动任何译文。', user: false);
        return true;
      }
      final selectedIds = suggestions.map((item) => item.entry.id).toSet();
      final selected = autoApply ? selectedIds : await showDialog<Set<String>>(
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
                          title: Text('${suggestion.severity} · ${suggestion.issue} · ${suggestion.score}/100 · ${suggestion.entry.file}'),
                          subtitle: Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('原文：${suggestion.entry.source}'),
                                Text('当前：${suggestion.entry.target ?? ''}'),
                                Text('建议：${suggestion.suggestedTranslation}', style: const TextStyle(fontWeight: FontWeight.w600)),
                                Text('问题维度：${suggestion.category}'),
                                Text('分项评分：语义 ${suggestion.semanticScore}/30 · 自然度 ${suggestion.naturalnessScore}/25 · 上下文 ${suggestion.contextScore}/20 · 术语格式 ${suggestion.terminologyScore}/15 · 表达情绪 ${suggestion.expressionScore}/10'),
                                if (suggestion.explanation.isNotEmpty) Text('修改理由：${suggestion.explanation}'),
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
        return false;
      }
      final session = ref.read(projectSessionProvider);
      final project = session.project;
      if (project == null || project.rootUri != projectRootAtStart) throw StateError('当前项目已切换，无法应用这批建议。');
      final suggestionById = {for (final item in suggestions) item.entry.id: item};
      final updates = <TranslationEntry>[];
      final updatedSessionEntries = session.entries.map((entry) {
        if (!selected.contains(entry.id)) return entry;
        final suggestion = suggestionById[entry.id];
        if (entry.status == EntryStatus.edited ||
            suggestion == null ||
            entry.source != suggestion.entry.source ||
            entry.target != suggestion.entry.target) {
          return entry;
        }
        // AI-applied text is not a user-authored manual edit. Keep it
        // eligible for future QA passes; EntryStatus.edited is reserved for
        // translations explicitly edited by the user.
        final updated = entry.copyWith(
          target: suggestion.suggestedTranslation,
          status: EntryStatus.translated,
        );
        updates.add(updated);
        return updated;
      }).toList();
      if (updates.isEmpty) {
        _addMessage('项目内容在校对期间发生变化，未应用过期建议。请重新运行校对。', user: false, error: true);
        return false;
      }
      final repository = ref.read(entryRepositoryProvider);
      final projectId = repository.projectIdFor(project.rootUri);
      await repository.saveEntries(projectId, updates);
      ref.read(projectSessionProvider.notifier).updateEntries(updatedSessionEntries);
      _lastProofreadAppliedChanges = true;
      await _recordAgentEvent('agent_proofread_applied', '用户确认应用 AI 校对建议；已更新 ${updates.length} 条应用内译文记录。');
      await settingsRepository.clearAgentTaskCheckpoint('qa-$qaConversationId');
      _addMessage('已应用 ${updates.length} 条校对建议到应用内译文记录。游戏原文件没有被覆盖；如需生成游戏文件，请到翻译/导出流程继续操作。', user: false);
      return true;
    } catch (error) {
      await _recordAgentEvent('agent_ai_proofread_error', 'AI 抽查校对失败：$error');
      _addMessage('AI 抽查校对失败：$error', user: false, error: true);
      if (rethrowOnError) rethrow;
      return false;
    } finally {
      if (identical(_activeRunControl, qaControl)) _activeRunControl = null;
      if (mounted) setState(() { _sending = false; _activeToolLabel = null; });
    }
  }

  Future<void> _runAutoPipeline() async {
    if (_sending) return;
    final initial = ref.read(projectSessionProvider);
    final project = initial.project;
    if (project == null || initial.entries.isEmpty) {
      _addMessage('请先选择游戏项目并完成文本提取。', user: false, error: true);
      return;
    }
    final mode = _mode;
    final pending = initial.entries.where((e) => !TranslationEligibility.isDone(e.source, e.target)).length;
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('启动全自动翻译'),
        content: Text('项目：${project.name}\n引擎：${project.engineName}\n文本总数：${initial.entries.length}\n待翻译：$pending 条\n模式：${mode.label}\n\n将调用现有翻译任务，完成后执行本地检查；辅助和深度模式还会调用 Agent 模型校对。最终只导出独立译文文件，不覆盖游戏原文件。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('开始流水线')),
        ],
      ),
    );
    if (approved != true || !mounted) return;
    setState(() { _sending = true; _activeTaskStep = 1; _activeToolLabel = '正在启动翻译'; _taskEvents.clear(); });
    var translatedCount = 0;
    var pendingReview = 0;
    try {
      await _recordAgentEvent('agent_pipeline_started', '全自动流水线启动；模式：${mode.label}；待翻译：$pending。');
      final startTranslation = widget.onStartTranslation;
      if (startTranslation == null) throw StateError('当前页面未连接翻译任务入口，无法启动流水线。');
      await startTranslation(true);
      if (!mounted) return;
      setState(() { _activeTaskStep = 2; _activeToolLabel = '正在执行本地检查'; });
      final repo = ref.read(entryRepositoryProvider);
      final projectId = repo.projectIdFor(project.rootUri);
      var entries = await repo.loadEntries(projectId);
      translatedCount = entries.where((e) => e.target?.trim().isNotEmpty == true).length;
      final glossary = await ref.read(glossaryRepositoryProvider).load();
      var qualityContext = AgentProjectContext(projectName: project.name, engineName: project.engineName, entries: entries, glossary: glossary);
      var findings = await qualityContext.qualityCandidates(limit: entries.length.clamp(1, 50000), scanLimit: entries.length);
      pendingReview = findings.length;
      await _recordAgentEvent('agent_pipeline_local_check', '本地规则检查完成；已译：$translatedCount；风险条目：$pendingReview。');
      // Deep mode is a full language pass and must run even when local rules found no risks.
      if (mode == AgentMode.deep || (mode == AgentMode.assisted && findings.isNotEmpty)) {
        setState(() { _activeTaskStep = 3; _activeToolLabel = 'Agent 正在校对风险条目'; });
        // Let the shared proofread action own its busy state while it runs.
        if (mounted) setState(() => _sending = false);
        final proofreadCompleted = await _runAiProofread(
          autoApply: mode != AgentMode.fast,
          includeAllTranslated: mode == AgentMode.deep,
          rethrowOnError: true,
        );
        if (!proofreadCompleted) {
          throw StateError('AI 校对未完成或已取消，流水线已暂停；不会跳过校对继续导出。');
        }
        if (mounted) setState(() => _sending = true);
        entries = await repo.loadEntries(projectId);
        qualityContext = AgentProjectContext(projectName: project.name, engineName: project.engineName, entries: entries, glossary: glossary);
        findings = await qualityContext.qualityCandidates(limit: entries.length.clamp(1, 50000), scanLimit: entries.length);
        pendingReview = findings.length;
        if (mode != AgentMode.fast && _lastProofreadAppliedChanges && widget.onWriteBackGame != null) {
          final shouldWriteBack = await showDialog<bool>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: const Text('AI 校对已应用，是否写回游戏？'),
              content: const Text('通过第二轮独立安全复核的修改已保存到项目译文。现在可以先备份原文件，再把最新译文写回游戏目录。人工编辑内容不会被覆盖。'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('稍后')),
                FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('备份并写回')),
              ],
            ),
          );
          if (shouldWriteBack == true && mounted) {
            setState(() { _activeTaskStep = 4; _activeToolLabel = '正在备份并写回游戏文件'; _sending = false; });
            final writeBackCompleted = await widget.onWriteBackGame!.call();
            if (mounted) setState(() => _sending = true);
            if (!writeBackCompleted) {
              _addMessage('游戏写回没有完成或已取消。应用内校对结果和导出文件仍已保留，你可以稍后在「翻译任务」中再次写回。', user: false);
            }
          }
        }
      }
      setState(() { _activeTaskStep = 4; _activeToolLabel = '正在生成独立译文文件'; });
      entries = await repo.loadEntries(projectId);
      final result = await TranslationExportService().save(
        projectName: project.name, engineId: project.engineId, engineName: project.engineName,
        sourceLanguage: 'auto', targetLanguage: 'zh-CN', entries: entries,
      );
      final skipped = entries.where((e) => !TranslationEligibility.isDone(e.source, e.target)).length;
      final translated = entries.length - skipped;
      final manualLocked = entries.where((e) => e.status == EntryStatus.edited).length;
      final hasOutstanding = pendingReview > 0 || skipped > 0;
      final outcome = hasOutstanding ? 'completed_with_review' : 'completed_clean';
      await _recordAgentEvent(
        'agent_pipeline_$outcome',
        '流水线处理结束；已译：$translated/${entries.length}；待人工确认：$pendingReview；未翻译：$skipped；人工编辑锁定：$manualLocked；导出：${result.resultFilePath}。',
      );
      _addMessage(
        hasOutstanding
            ? '流水线已处理结束，但还有条目不能视为合格。\n已译：$translated / ${entries.length}\n待人工确认：$pendingReview\n未翻译：$skipped\n人工编辑锁定：$manualLocked（不会被 Agent 覆盖）\n输出文件：${result.resultFilePath}\n\n请先处理待确认和未翻译条目。文件为独立输出，没有修改游戏原文件。'
            : '全自动流水线完成，当前没有待确认或未翻译条目。\n已译：$translated / ${entries.length}\n输出文件：${result.resultFilePath}\n\n文件为独立输出，没有修改游戏原文件。',
        user: false,
      );
    } catch (error) {
      await _recordAgentEvent('agent_pipeline_failed', '流水线中断：$error');
      _addMessage('全自动流水线中断：$error\n已完成批次由原翻译任务保存；可重新启动继续未完成条目。', user: false, error: true);
    } finally {
      if (mounted) setState(() { _sending = false; _activeToolLabel = null; });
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

  Future<void> _newChat({bool persistCurrent = true}) async {
    await _persistQueue;
    if (persistCurrent) await _persistConversation();
    if (!mounted) return;
    setState(() {
      _messages.clear();
      _conversationId = 'agent-${DateTime.now().microsecondsSinceEpoch}';
      _conversationTitle = '新对话';
      _hasPendingCheckpoint = false;
      _activeTaskStep = 0;
      _activeToolLabel = null;
      _taskEvents.clear();
      _lastProofreadAppliedChanges = false;
    });
  }

  String get _modeSummary => switch (_mode) {
    AgentMode.fast => '快速响应 · 低成本 · 适合简单问答和明确指令',
    AgentMode.assisted => '速度与分析兼顾 · 中等成本 · 关键操作会请求确认',
    AgentMode.deep => '更充分分析 · 成本较高 · 重要修改建议必须人工确认',
  };

  String get _modeDetails => switch (_mode) {
    AgentMode.fast => '速度：本地规则优先，不调用额外 AI 校对请求；不擅自改写译文。游戏写回仍需确认。',
    AgentMode.assisted => '速度：只校对本地规则筛出的风险条目；候选修改经过第二轮独立复核后自动应用，写回游戏前仍需确认。',
    AgentMode.deep => '速度：完整检查已翻译条目，并进行第二轮独立复核；安全通过的修改自动应用，写回游戏前仍需确认。',
  };

  Future<void> _showTools() async {
    final hasProject = ref.read(projectSessionProvider).project != null;
    await showModalBottomSheet<void>(
      context: context, showDragHandle: true,
      builder: (sheetContext) => SafeArea(child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Agent 工具', style: Theme.of(sheetContext).textTheme.titleLarge),
          const SizedBox(height: 8),
          ListTile(
            leading: const Icon(Icons.auto_awesome),
            title: const Text('全自动翻译'),
            subtitle: const Text('翻译 → 本地检查 → AI 校对（按模式）→ 独立导出'),
            enabled: hasProject && !_sending,
            onTap: () { Navigator.pop(sheetContext); _runAutoPipeline(); },
          ),
          const Divider(),
          ExpansionTile(
            title: const Text('单步工具'),
            children: [
              ListTile(leading: const Icon(Icons.folder_open), title: const Text('分析当前项目'),
                enabled: hasProject && !_sending,
                onTap: () { Navigator.pop(sheetContext); _controller.text = '请分析当前项目的引擎、文本数量、翻译进度和潜在风险。'; _send(); }),
              ListTile(leading: const Icon(Icons.play_circle_outline), title: const Text('开始翻译当前项目'),
                enabled: hasProject && !_sending,
                onTap: () { Navigator.pop(sheetContext); _requestTranslation(); }),
              ListTile(leading: const Icon(Icons.fact_check_outlined), title: const Text('质量检查'),
                subtitle: const Text('本地规则筛查并由 AI 检查可疑译文'),
                enabled: hasProject && !_sending,
                onTap: () { Navigator.pop(sheetContext); _runAiProofread(); }),
              ListTile(leading: const Icon(Icons.spellcheck), title: const Text('本地术语检查'),
                enabled: hasProject && !_sending,
                onTap: () { Navigator.pop(sheetContext); _runLocalAudit(); }),
            ],
          ),
          if (!hasProject) const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text('请先选择游戏项目'),
          ),
        ]),
      )),
    );
  }

  Widget _buildTaskWorkbench(ThemeData theme) {
    final completed = _taskEvents.where((item) => item.status == '已完成').length;
    final failed = _taskEvents.where((item) => item.status == '失败').length;
    final recent = _taskEvents.reversed.take(4).toList();
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 4),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Icon(Icons.account_tree_outlined, color: theme.colorScheme.primary, size: 19),
              const SizedBox(width: 8),
              Expanded(child: Text('Agent 任务工作台', style: theme.textTheme.titleSmall)),
              Text('步骤 $_activeTaskStep / 10', style: theme.textTheme.labelSmall),
              if (_sending) ...[
                const SizedBox(width: 8),
                IconButton(
                  tooltip: '中断任务',
                  visualDensity: VisualDensity.compact,
                  onPressed: _stopAgentRun,
                  icon: const Icon(Icons.stop_circle_outlined),
                ),
              ],
            ]),
            Row(children: [
              Text('工具完成 $completed', style: theme.textTheme.labelSmall),
              const SizedBox(width: 12),
              Text('失败 $failed', style: theme.textTheme.labelSmall?.copyWith(
                color: failed > 0 ? theme.colorScheme.error : null,
              )),
              const Spacer(),
              Text(_sending ? (_activeToolLabel ?? '执行中') : '最近一次执行记录', style: theme.textTheme.labelSmall),
            ]),
            const SizedBox(height: 6),
            for (final item in recent)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      item.status == '执行中' ? Icons.pending_outlined
                        : item.status == '失败' ? Icons.error_outline : Icons.check_circle_outline,
                      size: 17,
                      color: item.status == '失败' ? theme.colorScheme.error
                        : item.status == '已完成' ? theme.colorScheme.primary
                        : theme.colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 7),
                    Expanded(child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('第 ${item.step} 步 · ${item.tool} · ${item.status}', style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600)),
                        if (item.detail.isNotEmpty)
                          Text(item.detail, maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                      ],
                    )),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildAgentHeader(ThemeData theme, ProjectSession session) {
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 25,
                  backgroundColor: theme.colorScheme.primaryContainer,
                  child: Icon(Icons.smart_toy_outlined, color: theme.colorScheme.onPrimaryContainer, size: 27),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _conversationTitle == '新对话' ? '游戏翻译助手' : _conversationTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 4),
                      Text(_modelLabel, maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                Chip(
                  avatar: const Icon(Icons.bolt_outlined, size: 17),
                  label: Text('今日已调用 $_callsToday 次'),
                  visualDensity: VisualDensity.comfortable,
                ),
                const Chip(label: Text('自备 Key 不限次'), visualDensity: VisualDensity.comfortable),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  Icon(Icons.folder_outlined, color: theme.colorScheme.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      session.project == null
                        ? '尚未选择游戏项目'
                        : '${session.project!.name}  ·  ${session.project!.engineName}\n${session.entries.length} 条文本',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            SegmentedButton<AgentMode>(
              segments: const [
                ButtonSegment(value: AgentMode.fast, label: Text('极速')),
                ButtonSegment(value: AgentMode.assisted, label: Text('辅助')),
                ButtonSegment(value: AgentMode.deep, label: Text('深度')),
              ],
              selected: {_mode},
              onSelectionChanged: _sending ? null : (value) => setState(() => _mode = value.first),
            ),
            const SizedBox(height: 12),
            Text(_modeSummary, style: theme.textTheme.bodyMedium),
            const SizedBox(height: 6),
            Theme(
              data: theme.copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(bottom: 8),
                title: const Text('查看执行与确认规则'),
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(_modeDetails, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildWelcome(ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 38, 8, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(Icons.smart_toy_outlined, size: 68, color: theme.colorScheme.primary),
          const SizedBox(height: 22),
          Text('让 Agent 帮你处理游戏翻译',
            textAlign: TextAlign.center,
            style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(height: 14),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Text(
              '可以分析项目、解释错误、检查术语和评估译文。涉及保存、导出或启动任务时，会先征求确认。',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(height: 1.65, color: theme.colorScheme.onSurfaceVariant),
            ),
          ),
          const SizedBox(height: 28),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 12,
            runSpacing: 12,
            children: [
              ActionChip(
                avatar: const Icon(Icons.folder_open, size: 19),
                label: const Text('分析当前项目'),
                onPressed: _sending ? null : () {
                  _controller.text = '请分析当前项目的引擎、文本数量、翻译进度和潜在风险。';
                  _send();
                },
              ),
              ActionChip(
                avatar: const Icon(Icons.spellcheck, size: 19),
                label: const Text('检查术语'),
                onPressed: _sending ? null : _runLocalAudit,
              ),
              ActionChip(
                avatar: const Icon(Icons.fact_check_outlined, size: 19),
                label: const Text('抽查译文'),
                onPressed: _sending ? null : _runAiProofread,
              ),
              ActionChip(
                avatar: const Icon(Icons.build_outlined, size: 19),
                label: const Text('全部工具'),
                onPressed: _sending ? null : _showTools,
              ),
            ],
          ),
        ],
      ),
    );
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
          if (_hasPendingCheckpoint)
            IconButton(
              tooltip: '恢复上次 Agent 任务',
              onPressed: _sending ? null : _resumeAgentTask,
              icon: const Icon(Icons.restore),
            ),
          IconButton(
            tooltip: '测试 Agent',
            onPressed: _sending ? null : _testAgentTools,
            icon: const Icon(Icons.science_outlined),
          ),
          IconButton(
            tooltip: '历史对话',
            onPressed: _sending ? null : _showConversationHistory,
            icon: const Icon(Icons.history),
          ),
          IconButton(
            tooltip: '新会话',
            onPressed: _sending ? null : _newChat,
            icon: const Icon(Icons.add_comment_outlined),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 24),
              children: [
                _buildAgentHeader(theme, session),
                Card(
                  margin: const EdgeInsets.only(top: 8),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          const Icon(Icons.speed, size: 19),
                          const SizedBox(width: 8),
                          const Expanded(child: Text('Agent 校对并发')),
                          Text('$_proofreadConcurrency 路', style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                        ]),
                        Slider(
                          value: _proofreadConcurrency.toDouble(),
                          min: 1,
                          max: 10,
                          divisions: 9,
                          label: '$_proofreadConcurrency',
                          onChanged: _sending ? null : (value) => setState(() => _proofreadConcurrency = value.round()),
                          onChangeEnd: _sending ? null : (value) => _setProofreadConcurrency(value.round()),
                        ),
                        Text('独立控制 AI 校对与二次复核的同时请求数，不影响普通翻译并发。免费模型建议 1–2；稳定付费接口可尝试 3–10。并发越高越容易触发服务商限流。',
                          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                        const SizedBox(height: 10),
                        Row(children: [
                          const Icon(Icons.view_list_outlined, size: 19),
                          const SizedBox(width: 8),
                          const Expanded(child: Text('Agent 每批文本条数')),
                          Text('$_proofreadBatchSize 条', style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                        ]),
                        Slider(
                          value: _proofreadBatchSize.toDouble().clamp(1, 20),
                          min: 1,
                          max: 20,
                          divisions: 19,
                          label: '$_proofreadBatchSize 条',
                          onChanged: _sending ? null : (value) => setState(() => _proofreadBatchSize = value.round()),
                          onChangeEnd: _sending ? null : (value) => _setProofreadBatchSize(value.round()),
                        ),
                        Text('手动控制每次 AI 校对/复核请求的条目数（1–20）。批量大更快但更容易触发限流或返回被截断；批量小更稳但请求次数多。默认辅助 10、深度 20。',
                          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                      ],
                    ),
                  ),
                ),
                Card(
                  child: SwitchListTile.adaptive(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14),
                    value: _allowStylePolish,
                    onChanged: _sending ? null : (value) => setState(() => _allowStylePolish = value),
                    title: const Text('允许中文风格润色'),
                    subtitle: Text(_allowStylePolish ? '忠实原意前提下改善自然度；正确译文不会为了换说法而改写。' : '仅修复明确错误和明显生硬表达，不做纯风格改写。'),
                  ),
                ),
                if (_taskEvents.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  _buildTaskWorkbench(theme),
                ],
                const SizedBox(height: 12),
                if (_messages.isEmpty)
                  _buildWelcome(theme)
                else ...[
                  for (final item in _messages)
                    Align(
                      alignment: item.user ? Alignment.centerRight : Alignment.centerLeft,
                      child: Container(
                        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .88),
                        margin: const EdgeInsets.symmetric(vertical: 7),
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: item.user
                            ? theme.colorScheme.primaryContainer
                            : item.error ? theme.colorScheme.errorContainer : theme.colorScheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: SelectableText(item.text),
                      ),
                    ),
                ],
                if (_sending)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 20),
                    child: Row(
                      children: [
                        const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                        const SizedBox(width: 12),
                        Expanded(child: Text(_activeToolLabel ?? 'Agent 正在分析…', style: theme.textTheme.bodyMedium)),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  IconButton(
                    tooltip: '工具',
                    onPressed: _sending ? null : _showTools,
                    icon: const Icon(Icons.build_outlined),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: TextField(
                      controller: _controller,
                      minLines: 1,
                      maxLines: 4,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _send(),
                      decoration: const InputDecoration(
                        hintText: '让 Agent 做什么…',
                        border: OutlineInputBorder(),
                        contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 15),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  IconButton.filled(
                    onPressed: _sending ? _stopAgentRun : _send,
                    icon: _sending
                      ? const Icon(Icons.stop)
                      : const Icon(Icons.send),
                    iconSize: 25,
                    style: IconButton.styleFrom(
                      padding: const EdgeInsets.all(17),
                      minimumSize: const Size(56, 56),
                    ),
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

class _AgentTaskEvent {
  _AgentTaskEvent({required this.step, required this.tool, required this.status, required this.detail});
  final int step;
  final String tool;
  String status;
  String detail;
}

class _AgentMessage {
  const _AgentMessage({required this.text, required this.user, this.error = false});
  final String text;
  final bool user;
  final bool error;
}

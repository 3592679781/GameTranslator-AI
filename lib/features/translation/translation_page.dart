import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:open_filex/open_filex.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/storage/storage_providers.dart';
import '../../core/storage/glossary_repository.dart';
import '../../core/storage/translation_export_service.dart';
import '../../core/background/foreground_translation_service.dart';
import '../../core/models/entry.dart';
import '../../core/translation/translation_eligibility.dart';
import '../../core/translation/llm_client.dart';
import '../../core/translation/api_error_formatter.dart';
import '../../core/translation/translation_service.dart';
import '../../core/translation/translation_service.dart' as translation;
import '../projects/project_session.dart';
import '../projects/project_providers.dart';

class TranslationPage extends ConsumerStatefulWidget {
  const TranslationPage({super.key, this.onRunAgentPipeline});
  final Future<void> Function()? onRunAgentPipeline;
  @override ConsumerState<TranslationPage> createState() => TranslationPageState();
}

class TranslationPageState extends ConsumerState<TranslationPage> {

  static const MethodChannel _filesChannel = MethodChannel('game_translator_ai/files');
  static const String _customLanguage = '__custom_language__';
  static const List<String> _commonLanguages = [
    'English',
    '简体中文',
    '繁體中文',
    '日本語',
    '한국어',
    'Français',
    'Deutsch',
    'Español',
    'Português (Brasil)',
    'Русский',
    'Italiano',
    'ไทย',
    'Tiếng Việt',
    'Bahasa Indonesia',
    'Türkçe',
    'العربية',
    'हिन्दी',
  ];
  static const List<String> _sourceLanguageOptions = [
    'auto',
    ..._commonLanguages,
    _customLanguage,
  ];
  static const List<String> _targetLanguageOptions = [
    ..._commonLanguages,
    _customLanguage,
  ];

  String sourceLanguage = 'English';
  String targetLanguage = '简体中文';
  bool running = false;
  bool useAgentPipeline = false;
  Completer<bool>? _activeRunCompleter;
  bool paused = false;
  translation.TranslationTaskControl? _control;
  bool writingBack = false;
  bool _lastRunSucceeded = false;
  bool _showTaskHistory = false;
  int completed = 0;
  int total = 0;
  int _glossaryHits = 0;
  int _cacheHits = 0;
  int _deduplicatedHits = 0;
  int _requestBatches = 0;
  int _cacheWrites = 0;
  int _cacheWriteFailures = 0;
  int _cacheWriteSkipped = 0;
  int _skippedUntranslatable = 0;
  String? _cacheWriteError;
  DateTime? _translationStartedAt;
  List<int> _failedEntryIndexes = [];
  String? message;
  bool? messageOk;
  String? _activeTaskId;
  String? _activeProjectId;
  String? _activeProjectName;
  TranslationExport? _lastExport;

  // Throttle UI refresh: with large text volumes the translation pipeline
  // reports stats/progress on every batch and every API request. Rebuilding the
  // whole page that often blocked the main isolate and caused visible stutter.
  DateTime? _lastUiRefresh;
  bool _uiRefreshScheduled = false;
  static const _uiRefreshInterval = Duration(milliseconds: 80);

  void _scheduleUiRefresh() {
    if (!mounted) return;
    final now = DateTime.now();
    final last = _lastUiRefresh;
    if (last == null || now.difference(last) >= _uiRefreshInterval) {
      _lastUiRefresh = now;
      setState(() {});
      return;
    }
    if (_uiRefreshScheduled) return;
    _uiRefreshScheduled = true;
    final wait = _uiRefreshInterval - now.difference(last);
    Future<void>.delayed(wait).then((_) {
      if (!mounted) return;
      _uiRefreshScheduled = false;
      _lastUiRefresh = DateTime.now();
      setState(() {});
    });
  }

  Future<void> _recordTaskEvent({
    required String taskId,
    required String projectId,
    required String projectName,
    required String event,
    required String message,
    int? completed,
    int? total,
  }) async {
    try {
      await ref.read(taskLogRepositoryProvider).add(
        taskId: taskId,
        projectId: projectId,
        projectName: projectName,
        event: event,
        message: message,
        completed: completed,
        total: total,
      );
      if (mounted) ref.invalidate(taskLogsProvider(projectId));
    } catch (_) {
      // Logging is best-effort and must never interrupt a translation batch.
    }
  }

  void _recordActiveTaskEvent({
    required String event,
    required String message,
  }) {
    final taskId = _activeTaskId;
    final projectId = _activeProjectId;
    final projectName = _activeProjectName;
    if (taskId == null || projectId == null || projectName == null) return;
    unawaited(_recordTaskEvent(
      taskId: taskId,
      projectId: projectId,
      projectName: projectName,
      event: event,
      message: message,
      completed: completed,
      total: total,
    ));
  }

  String _taskEventTitle(String event) => switch (event) {
    'started' => '任务已启动',
    'batch_saved' => '批次已保存',
    'paused' => '已暂停',
    'resumed' => '已继续',
    'stop_requested' => '正在停止',
    'cancelled' => '任务已停止',
    'completed' => '任务已完成',
    'failed' => '任务失败',
    _ => event,
  };

  IconData _taskEventIcon(String event) => switch (event) {
    'completed' => Icons.check_circle_outline,
    'failed' => Icons.error_outline,
    'paused' => Icons.pause_circle_outline,
    'cancelled' || 'stop_requested' => Icons.stop_circle_outlined,
    'batch_saved' => Icons.save_outlined,
    _ => Icons.history,
  };

  String _formatTaskLogTime(int timestamp) {
    final date = DateTime.fromMillisecondsSinceEpoch(timestamp);
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    final hour = date.hour.toString().padLeft(2, '0');
    final minute = date.minute.toString().padLeft(2, '0');
    return '$month-$day $hour:$minute';
  }

  String _languageLabel(String value) {
    if (value == 'auto') return '自动检测';
    if (value == _customLanguage) return '其他 / 自定义…';
    return value;
  }

  Future<void> _editCustomLanguage({
    required String title,
    required String currentValue,
    required ValueChanged<String> onSaved,
  }) async {
    final controller = TextEditingController(
      text: (_commonLanguages.contains(currentValue) || currentValue == 'auto') ? '' : currentValue,
    );
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          textInputAction: TextInputAction.done,
          decoration: const InputDecoration(
            labelText: '语言名称',
            hintText: '例如：波兰语、乌克兰语',
          ),
          onSubmitted: (value) => Navigator.pop(dialogContext, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (result != null && result.trim().isNotEmpty) {
      onSaved(result.trim());
    }
  }

  Widget _languagePicker({
    required String label,
    required String currentValue,
    required List<String> options,
    required ValueChanged<String> onSelected,
  }) {
    final selectedValue = options.contains(currentValue)
        ? currentValue
        : _customLanguage;
    final selectedLabel = selectedValue == _customLanguage
        ? '自定义：$currentValue'
        : _languageLabel(selectedValue);

    return Expanded(
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
          contentPadding: const EdgeInsets.fromLTRB(10, 5, 8, 5),
        ),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            value: selectedValue,
            isExpanded: true,
            selectedItemBuilder: (context) => options.map((option) {
              return Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  option == _customLanguage ? selectedLabel : _languageLabel(option),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              );
            }).toList(),
            items: options.map((option) => DropdownMenuItem<String>(
              value: option,
              child: Text(_languageLabel(option), maxLines: 1, overflow: TextOverflow.ellipsis),
            )).toList(),
            onChanged: running ? null : (value) {
              if (value == null) return;
              if (value == _customLanguage) {
                unawaited(_editCustomLanguage(
                  title: '设置$label',
                  currentValue: currentValue,
                  onSaved: onSelected,
                ));
              } else {
                onSelected(value);
              }
            },
          ),
        ),
      ),
    );
  }

  String _estimatedRemaining() {
    if (!running || _translationStartedAt == null || completed <= 0 || total <= completed) return '正在计算预计剩余时间…';
    final elapsed = DateTime.now().difference(_translationStartedAt!).inSeconds;
    if (elapsed <= 0) return '正在计算预计剩余时间…';
    final remaining = ((elapsed / completed) * (total - completed)).ceil();
    if (remaining < 60) return '预计还需 $remaining 秒';
    final minutes = remaining ~/ 60;
    final seconds = remaining % 60;
    if (minutes < 60) return '预计还需 $minutes 分 $seconds 秒';
    return '预计还需 ${minutes ~/ 60} 小时 ${minutes % 60} 分钟';
  }

  Future<void> _openBackgroundPowerSettings() async {
    try {
      final ignored = await ForegroundTranslationService.isBatteryOptimizationIgnored();
      if (ignored) {
        if (mounted) setState(() { message = '应用已不受系统电池优化限制；不同手机仍可能有额外的后台管理策略。'; messageOk = true; });
        return;
      }
      final opened = await ForegroundTranslationService.openBatteryOptimizationSettings();
      if (mounted) setState(() {
        message = opened
            ? '已打开系统电池优化设置。可将 GameTranslator AI 设为不受限制；这是可选设置。'
            : '无法打开电池优化设置，请在系统设置中搜索“电池优化”或“后台耗电管理”。';
        messageOk = opened;
      });
    } catch (error) {
      if (mounted) setState(() { message = '打开后台保活设置失败：$error'; messageOk = false; });
    }
  }

  /// Starts the existing translation pipeline after explicit Agent confirmation.
  bool _deferWriteBackForAgent = false;

  /// Explicit standalone action for filling only untranslated entries.
  Future<bool> supplementUntranslatedEntries() => startFromAgent(deferWriteBack: true);

  Future<bool> startFromAgent({bool deferWriteBack = false}) async {
    _deferWriteBackForAgent = deferWriteBack;
    try {
      return await _startWithRecovery();
    } finally {
      _deferWriteBackForAgent = false;
    }
  }

  Future<bool> writeBackFromAgent() async {
    if (mounted) setState(() => messageOk = null);
    await _writeBack(confirm: true);
    return messageOk == true;
  }

  /// Rows whose source is only punctuation/control codes can never be
  /// translated by a model. Mark them skipped (target = source) once, so they
  /// stop being counted as "pending" and can never stall the task.
  Future<void> _markUntranslatableSkipped() async {
    final session = ref.read(projectSessionProvider);
    if (session.project == null || session.entries.isEmpty) return;
    final updated = [...session.entries];
    var changed = false;
    for (var i = 0; i < updated.length; i++) {
      final entry = updated[i];
      if (TranslationEligibility.hasTranslation(entry.target)) continue;
      if (TranslationEligibility.isTranslatable(entry.source)) continue;
      updated[i] = entry.copyWith(target: entry.source, status: EntryStatus.skipped);
      changed = true;
    }
    if (!changed) return;
    try {
      final repository = ref.read(entryRepositoryProvider);
      final projectId = repository.projectIdFor(session.project!.rootUri);
      await repository.saveEntries(projectId, updated);
      ref.read(projectSessionProvider.notifier).updateEntries(updated);
    } catch (_) {
      // Best effort: a failed skip-mark must not block the translation run.
    }
  }

  Future<bool> _startWithRecovery({int maxAttempts = 3}) async {
    if (running) return await (_activeRunCompleter?.future ?? Future<bool>.value(false));
    _lastRunSucceeded = false;
    // Guard before the "scanning" message: without a project the scan loop has
    // zero entries and returned true, leaving the UI stuck on "正在扫描…".
    final sessionAtStart = ref.read(projectSessionProvider);
    if (sessionAtStart.project == null || sessionAtStart.entries.isEmpty) {
      if (mounted) setState(() {
        message = '请先在「项目」页面导入游戏并提取文本，再开始翻译。';
        messageOk = false;
      });
      return false;
    }
    await _markUntranslatableSkipped();
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      final current = ref.read(projectSessionProvider).entries;
      final pending = <int>{};
      if (mounted && attempt == 0) {
        setState(() {
          message = '正在扫描待翻译条目…';
          messageOk = null;
        });
      }
      await Future<void>.delayed(Duration.zero);
      for (var i = 0; i < current.length; i++) {
        final entry = current[i];
        if (!TranslationEligibility.isDone(entry.source, entry.target)) {
          pending.add(i);
        }
        if (i > 0 && i % 400 == 0) {
          await Future<void>.delayed(Duration.zero);
        }
      }
      if (pending.isEmpty) {
        // Nothing left to send. Clear the "正在扫描…" status so the page does
        // not look stuck when every row is already translated or skipped.
        if (mounted) setState(() {
          message = '没有待翻译条目：已全部完成或无需翻译。';
          messageOk = true;
        });
        _lastRunSucceeded = true;
        return true;
      }
      if (mounted && attempt > 0) {
        setState(() {
          message = '检测到 ${pending.length} 条未完成文本，正在自动续跑（第 ${attempt + 1}/$maxAttempts 次）…';
          messageOk = null;
        });
      }
      await _start(retryOnly: pending);
      if (_lastRunSucceeded) return true;
      if (!mounted) return false;
    }
    final remaining = ref.read(projectSessionProvider).entries.where((entry) =>
      !TranslationEligibility.isDone(entry.source, entry.target)
    ).length;
    if (mounted) setState(() {
      message = '自动续跑已达到安全重试上限，仍有 $remaining 条未完成。已完成批次已保存；请检查 API 错误后再次启动。';
      messageOk = false;
    });
    return false;
  }

  Future<void> _startSelectedWorkflow() async {
    if (useAgentPipeline) {
      final run = widget.onRunAgentPipeline;
      if (run == null) {
        setState(() { message = 'Agent 流水线入口尚未连接，请更新应用后重试。'; messageOk = false; });
        return;
      }
      await run();
      return;
    }
    await _startWithRecovery();
  }

  Future<void> _start({Set<int>? retryOnly}) async {
    _lastRunSucceeded = false;
    final session = ref.read(projectSessionProvider);
    final project = session.project;
    if (project == null || session.entries.isEmpty) {
      setState(() { message = '请先在「项目」页面导入游戏并提取文本'; messageOk = false; });
      return;
    }
    final entryIndexes = <int>[];
    if (retryOnly == null) {
      if (mounted) {
        setState(() {
          message = '正在扫描待翻译条目…';
          messageOk = null;
        });
      }
      await Future<void>.delayed(Duration.zero);
      for (var index = 0; index < session.entries.length; index++) {
        final entry = session.entries[index];
        if (!TranslationEligibility.isDone(entry.source, entry.target)) {
          entryIndexes.add(index);
        }
        if (index > 0 && index % 400 == 0) {
          await Future<void>.delayed(Duration.zero);
        }
      }
    } else {
      entryIndexes.addAll(
        retryOnly.where((index) => index >= 0 && index < session.entries.length),
      );
      entryIndexes.sort();
    }
    final entriesToTranslate = entryIndexes.map((index) => session.entries[index]).toList();
    final repository = ref.read(entryRepositoryProvider);
    final projectId = repository.projectIdFor(project.rootUri);
    if (entriesToTranslate.isEmpty) {
      if (retryOnly == null) {
        // Backfill existing project translations even when no API work remains.
        try {
          final settings = await ref.read(settingsRepositoryProvider).load();
          final cacheRepository = ref.read(translationMemoryRepositoryProvider);
          await cacheRepository.activateProject(projectId);
          final completedEntries = session.entries.where((entry) =>
            entry.source.trim().isNotEmpty && entry.target?.trim().isNotEmpty == true
          ).toList();
          final policyAllowsWrites = await cacheRepository.canWrite();
          if (policyAllowsWrites && completedEntries.isNotEmpty) {
            await cacheRepository.saveMany(
              completedEntries.map((entry) => translation.TranslationCacheWrite(
                source: entry.source, target: entry.target!,
                locked: entry.status == EntryStatus.edited,
              )).toList(),
              sourceLanguage: sourceLanguage.trim().isEmpty ? 'auto' : sourceLanguage.trim(),
              targetLanguage: targetLanguage.trim().isEmpty ? '简体中文' : targetLanguage.trim(),
              model: settings.model.isEmpty ? 'imported-project' : settings.model,
            );
          }
          if (mounted) setState(() {
            message = policyAllowsWrites
              ? '当前没有待翻译条目。已将 ${completedEntries.length} 条现有译文补入缓存；不会重复调用 API。'
              : '当前缓存策略为“不保存”，现有译文未写入缓存；已有缓存不会被清理。';
            messageOk = true;
          });
        } catch (error) {
          if (mounted) setState(() { message = '没有待翻译条目，但补写缓存失败：$error'; messageOk = false; });
        }
      } else {
        setState(() { message = '没有可重新翻译的失败条目。'; messageOk = true; });
      }
      _lastRunSucceeded = retryOnly == null && mounted && messageOk == true;
      return;
    }
    final control = translation.TranslationTaskControl();
    final taskId = DateTime.now().microsecondsSinceEpoch.toString();
    _activeTaskId = taskId;
    _activeProjectId = projectId;
    _activeProjectName = project.name;
    var foregroundStarted = false;
    _control = control;
    _activeRunCompleter = Completer<bool>();
    _translationStartedAt = DateTime.now();
    if (retryOnly == null) _failedEntryIndexes = [];
    setState(() { running = true; paused = false; completed = 0; total = entriesToTranslate.length; _glossaryHits = 0; _cacheHits = 0; _deduplicatedHits = 0; _requestBatches = 0; _cacheWrites = 0; _cacheWriteFailures = 0; _cacheWriteSkipped = 0; _skippedUntranslatable = 0; _cacheWriteError = null; message = retryOnly == null ? '正在准备翻译…' : '正在重新翻译 ${entriesToTranslate.length} 条失败文本…'; messageOk = null; });
    try {
      await _recordTaskEvent(
        taskId: taskId,
        projectId: projectId,
        projectName: project.name,
        event: 'started',
        message: retryOnly == null ? '开始翻译，共 ${session.entries.length} 条文本。' : '重新翻译 ${entriesToTranslate.length} 条失败文本。',
        completed: completed,
        total: total,
      );
      final settingsRepository = ref.read(settingsRepositoryProvider);
      final settings = await settingsRepository.load();
      if (settings.apiKeys.isEmpty) throw StateError('请先在「设置」页面配置 API Key');
      final profiles = await settingsRepository.loadProfiles();
      final alternateClients = profiles
          .where((profile) =>
              profile.settings.apiKeys.isNotEmpty &&
              (profile.settings.provider == 'ai' || profile.settings.provider == 'custom') &&
              (profile.settings.baseUrl != settings.baseUrl ||
                  profile.settings.model != settings.model ||
                  profile.settings.apiKeys.join() != settings.apiKeys.join()))
          .map((profile) => LlmClient(profile.settings.toLlmConfig()))
          .toList();
      await ForegroundTranslationService.start();
      foregroundStarted = true;
      await ForegroundTranslationService.updateStatus('GameTranslator AI 正在翻译', '任务已启动，已完成批次会自动保存');
      final glossaryRepository = ref.read(glossaryRepositoryProvider);
      await glossaryRepository.ensureBuiltInTerms();
      final glossaryTerms = await glossaryRepository.load();
      final glossary = GlossaryRepository.selectPromptTerms(
        glossaryTerms,
        session.entries.map((entry) => entry.source),
        sourceLanguage.trim().isEmpty ? 'auto' : sourceLanguage.trim(),
      );
      final cacheRepository = ref.read(translationMemoryRepositoryProvider);
      await cacheRepository.activateProject(projectId);
      // Also seed the cache with translations that were already complete before
      // this run. Edited rows are locked so later model output cannot replace them.
      final existingCompleted = session.entries.where((entry) =>
        entry.source.trim().isNotEmpty && entry.target?.trim().isNotEmpty == true
      ).toList();
      if (existingCompleted.isNotEmpty && await cacheRepository.canWrite()) {
        await cacheRepository.saveMany(
          existingCompleted.map((entry) => translation.TranslationCacheWrite(
            source: entry.source,
            target: entry.target!,
            locked: entry.status == EntryStatus.edited,
          )).toList(),
          sourceLanguage: sourceLanguage.trim().isEmpty ? 'auto' : sourceLanguage.trim(),
          targetLanguage: targetLanguage.trim().isEmpty ? '简体中文' : targetLanguage.trim(),
          model: settings.model.isEmpty ? 'imported-project' : settings.model,
        );
      }
      final service = TranslationService(
        LlmClient(settings.toLlmConfig(), fallbackClients: alternateClients),
        cache: cacheRepository,
      );
      final entryIndexById = <String, int>{
        for (var i = 0; i < entryIndexes.length; i++) entriesToTranslate[i].id: entryIndexes[i],
      };
      final pendingUiUpdates = <String, TranslationEntry>{};
      var uiBatchSaveCount = 0;
      if (mounted) setState(() { message = '正在建立批次与缓存索引…'; messageOk = null; });
      await Future<void>.delayed(Duration.zero);
      final result = await service.translate(
        entries: entriesToTranslate,
        sourceLanguage: sourceLanguage.trim().isEmpty ? 'auto' : sourceLanguage.trim(),
        targetLanguage: targetLanguage.trim().isEmpty ? '简体中文' : targetLanguage.trim(),
        glossary: glossary,
        batchSize: settings.batchSize,
        maxRetries: settings.maxRetries,
        maxConcurrentBatches: settings.maxConcurrentBatches,
        filterGlossaryPerBatch: settings.filterGlossaryPerBatch,
        onStats: (stats) {
          _glossaryHits = stats.glossaryHits;
          _cacheHits = stats.cacheHits;
          _deduplicatedHits = stats.deduplicatedHits;
          _requestBatches = stats.apiRequests;
          _cacheWrites = stats.cacheWrites;
          _cacheWriteFailures = stats.cacheWriteFailures;
          _cacheWriteSkipped = stats.cacheWriteSkipped;
          _cacheWriteError = stats.cacheWriteError;
          _skippedUntranslatable = stats.skippedUntranslatable;
          _scheduleUiRefresh();
        },
        onProgress: (done, count) {
          completed = done;
          total = count;
          _scheduleUiRefresh();
          unawaited(ForegroundTranslationService.updateProgress(done, count).catchError((_) {}));
        },
        onBatchCompleted: (updated) async {
          // Persist every completed batch immediately, but avoid rebuilding the
          // entire in-memory project list on every tiny batch. Progress remains
          // live; visible row data is flushed to Riverpod every five saves.
          if (updated.isEmpty) return;
          await repository.saveEntries(projectId, updated);
          for (final candidate in updated) {
            pendingUiUpdates[candidate.id] = candidate;
          }
          uiBatchSaveCount++;
          if (uiBatchSaveCount % 5 == 0) {
            final latest = ref.read(projectSessionProvider).entries;
            final merged = [...latest];
            for (final item in pendingUiUpdates.values) {
              final targetIndex = entryIndexById[item.id];
              if (targetIndex == null || targetIndex < 0 || targetIndex >= merged.length) continue;
              final previous = merged[targetIndex];
              // Preserve a newer in-memory edit if another view changed the row.
              if (previous.status == EntryStatus.edited) continue;
              merged[targetIndex] = item;
            }
            ref.read(projectSessionProvider.notifier).updateEntries(merged);
            pendingUiUpdates.clear();
          }
          await _recordTaskEvent(
            taskId: taskId,
            projectId: projectId,
            projectName: project.name,
            event: 'batch_saved',
            message: '已增量保存本批 ${updated.length} 条变化译文。',
            completed: completed,
            total: total,
          );
        },
        control: control,
      );
      final mergedResult = [...ref.read(projectSessionProvider).entries];
      for (var i = 0; i < result.length && i < entryIndexes.length; i++) {
        mergedResult[entryIndexes[i]] = result[i];
      }
      ref.read(projectSessionProvider.notifier).updateEntries(mergedResult);
      _failedEntryIndexes = [];
      final export = await TranslationExportService().save(
        projectName: project.name,
        engineId: project.engineId,
        engineName: project.engineName,
        sourceLanguage: sourceLanguage,
        targetLanguage: targetLanguage,
        entries: mergedResult,
      );
      if (mounted) setState(() => _lastExport = export);
      await _recordTaskEvent(
        taskId: taskId,
        projectId: projectId,
        projectName: project.name,
        event: 'completed',
        message: '翻译完成：${mergedResult.where((entry) => entry.target?.isNotEmpty == true).length} / ${mergedResult.length} 条。',
        completed: mergedResult.where((entry) => entry.target?.isNotEmpty == true).length,
        total: mergedResult.length,
      );
      await ForegroundTranslationService.showResult(
        'GameTranslator AI 翻译完成',
        '已完成 ${mergedResult.where((e) => e.target?.isNotEmpty == true).length} / ${mergedResult.length} 条，结果已保存。',
      );
      if (foregroundStarted) {
        try { await ForegroundTranslationService.updateStatus('GameTranslator AI 翻译完成', '已完成 ${mergedResult.where((e) => e.target?.isNotEmpty == true).length} / ${mergedResult.length} 条，结果已保存'); } catch (_) {}
      }
      _lastRunSucceeded = mergedResult.every((entry) => TranslationEligibility.isDone(entry.source, entry.target));
      if (mounted) setState(() { message = '翻译完成：${mergedResult.where((e) => e.target?.isNotEmpty == true).length} / ${mergedResult.length} 条；结果已导出'; messageOk = true; });
      if (mounted && export.translatedCount > 0 && !_deferWriteBackForAgent) {
        final shouldReplace = await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('翻译已完成，要替换游戏文件吗？'),
            content: Text('译文已保存到应用导出目录。是否现在将译文写回「${project.engineName}」游戏目录？写回前会先备份原文件。你也可以稍后再操作。'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('暂不替换')),
              FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('备份并替换')),
            ],
          ),
        );
        if (shouldReplace == true && mounted) await _writeBack(confirm: false);
      }
    } catch (error) {
      _lastRunSucceeded = false;
      final wasCancelled = error is TranslationCancelledException;
      if (error is TranslationBatchException) {
        _failedEntryIndexes = error.entryIndexes
            .where((index) => index >= 0 && index < entryIndexes.length)
            .map((index) => entryIndexes[index]).toSet().toList()..sort();
      }
      final cause = error is TranslationBatchException ? error.cause : error;
      final diagnostic = cause is DioException
          ? ApiErrorFormatter.format(cause, modelId: '当前翻译接口')
          : error.toString();
      await ForegroundTranslationService.showResult(
        wasCancelled ? 'GameTranslator AI 已停止' : 'GameTranslator AI 翻译失败',
        wasCancelled ? '已保存已完成批次，可稍后继续。' : '任务中断：$diagnostic',
      );
      if (foregroundStarted) {
        try {
          await ForegroundTranslationService.updateStatus(
            wasCancelled ? 'GameTranslator AI 已停止' : 'GameTranslator AI 翻译失败',
            wasCancelled ? '已保存已完成批次，可稍后继续。' : '任务中断：$diagnostic',
          );
        } catch (_) {}
      }
      await _recordTaskEvent(
        taskId: taskId,
        projectId: projectId,
        projectName: project.name,
        event: wasCancelled ? 'cancelled' : 'failed',
        message: wasCancelled
            ? '任务已停止，已完成批次已保存，可继续翻译剩余文本。'
            : '翻译失败：$diagnostic。已完成批次已保存。',
        completed: completed,
        total: total,
      );
      if (mounted) setState(() {
        message = wasCancelled
            ? '任务已停止，已完成批次已保存，可再次开始续翻。'
            : '翻译中断：$diagnostic。已完成批次已保存。${_failedEntryIndexes.isNotEmpty ? '失败条目 ${_failedEntryIndexes.length} 条，可单独重试。' : '可继续翻译剩余文本。'}';
        messageOk = !wasCancelled;
      });
    } finally {
      if (foregroundStarted) {
        try { await ForegroundTranslationService.stop(); } catch (_) {}
      }
      _control = null;
      _activeTaskId = null;
      _activeProjectId = null;
      _activeProjectName = null;
      _translationStartedAt = null;
      if (mounted) setState(() { running = false; paused = false; });
      final completer = _activeRunCompleter;
      _activeRunCompleter = null;
      if (completer != null && !completer.isCompleted) completer.complete(_lastRunSucceeded);
    }
  }

  Future<void> _openExportFile(String uri, String mimeType) async {
    try {
      if (uri.startsWith('content://')) {
        await _filesChannel.invokeMethod<bool>('openDownloadFile', {
          'uri': uri,
          'mimeType': mimeType,
        });
      } else {
        final result = await OpenFilex.open(uri);
        if (result.type != ResultType.done && mounted) {
          setState(() { message = '无法直接打开文件，请从保存目录查看。'; messageOk = false; });
        }
      }
    } catch (error) {
      if (mounted) setState(() { message = '打开文件失败：$error'; messageOk = false; });
    }
  }

  Future<void> _openDownloadsFolder() async {
    try {
      await _filesChannel.invokeMethod<bool>('openDownloadsFolder');
    } catch (error) {
      if (mounted) setState(() { message = '无法打开下载目录：$error'; messageOk = false; });
    }
  }

  Future<void> _editTranslation(TranslationEntry entry) async {
    final controller = TextEditingController(text: entry.target ?? '');
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('校对译文'),
        content: TextField(controller: controller, autofocus: true, minLines: 2, maxLines: 8),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('保存')),
        ],
      ),
    );
    if (approved == true) {
      final session = ref.read(projectSessionProvider);
      final updated = [...session.entries];
      final index = updated.indexWhere((item) => item.id == entry.id);
      if (index >= 0) {
        updated[index] = entry.copyWith(target: controller.text, status: EntryStatus.edited);
        ref.read(projectSessionProvider.notifier).updateEntries(updated);
        final project = session.project;
        if (project != null) {
          final repository = ref.read(entryRepositoryProvider);
          final projectId = repository.projectIdFor(project.rootUri);
          await repository.saveEntries(projectId, updated);
          final cacheRepository = ref.read(translationMemoryRepositoryProvider);
          await cacheRepository.activateProject(projectId);
          await cacheRepository.saveLocked(entry.source, controller.text, sourceLanguage.trim().isEmpty ? 'auto' : sourceLanguage.trim(), targetLanguage.trim().isEmpty ? '简体中文' : targetLanguage.trim(), 'manual');
        }
      }
    }
    controller.dispose();
  }

  Future<void> _copyMessage(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('报错已复制到剪贴板')),
    );
  }

  Future<void> _showMessageDialog() async {
    final text = message;
    if (text == null || text.trim().isEmpty) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('完整报错'),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(child: SelectableText(text, style: const TextStyle(fontSize: 12))),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('关闭')),
          FilledButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: text));
              if (!dialogContext.mounted) return;
              Navigator.pop(dialogContext);
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('报错已复制到剪贴板')),
              );
            },
            icon: const Icon(Icons.copy, size: 18),
            label: const Text('复制全部'),
          ),
        ],
      ),
    );
  }

  Future<void> _writeBack({bool confirm = true}) async {
    final session = ref.read(projectSessionProvider);
    final project = session.project;
    if (project == null || session.entries.every((e) => e.target?.isNotEmpty != true)) return;
    final approved = confirm ? await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('写回游戏文件？'),
      content: const Text('应用会先为所有将要修改的原文件创建备份，再写入译文。建议先关闭正在运行的游戏。\n\nWOLF 封包游戏：译文会重新打包回 Data.wolf 并替换原封包，原封包备份为 Data.wolf.game-translator-<时间戳>.bak（不删除）。要恢复原版，把备份改回原名即可。'),
      actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')), FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('备份并写回'))],
    )) : true;
    if (approved != true) return;
    setState(() { writingBack = true; message = '正在备份并写回…'; messageOk = null; });
    try {
      await ref.read(safGameProjectServiceProvider).writeBack(project, session.entries, targetLanguage: targetLanguage);
      if (mounted) setState(() { message = '写回完成。原文件备份已保存在游戏目录中。'; messageOk = true; });
    } catch (error) {
      if (mounted) setState(() { message = '写回失败：$error。请检查文件夹授权和备份文件。'; messageOk = false; });
    } finally { if (mounted) setState(() => writingBack = false); }
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(projectSessionProvider);
    final entries = session.entries;
    final translated = entries.where((e) => e.target?.isNotEmpty == true).length;
    final projectId = session.project == null
        ? null
        : ref.read(entryRepositoryProvider).projectIdFor(session.project!.rootUri);
    final taskLogAsync = projectId == null
        ? null
        : ref.watch(taskLogsProvider(projectId));
    return ListView(padding: const EdgeInsets.all(20), children: [
      Text('翻译任务', style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
      const SizedBox(height: 6), const Text('统一管理多种游戏引擎的文本提取、AI 翻译与译文导出。'),
      const SizedBox(height: 18),
      Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [const Icon(Icons.folder_open_outlined), const SizedBox(width: 8), Expanded(child: Text(session.project?.name ?? '尚未选择项目', style: const TextStyle(fontWeight: FontWeight.w700))) ]),
        const SizedBox(height: 5), Text(session.project?.engineName ?? '先到「项目」页面选择游戏文件夹', style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 14),
        Row(children: [
          _languagePicker(
            label: '原文语言',
            currentValue: sourceLanguage,
            options: _sourceLanguageOptions,
            onSelected: (value) => setState(() => sourceLanguage = value),
          ),
          const SizedBox(width: 10),
          _languagePicker(
            label: '目标语言',
            currentValue: targetLanguage,
            options: _targetLanguageOptions,
            onSelected: (value) => setState(() => targetLanguage = value),
          ),
        ]),
        const SizedBox(height: 14),
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [const Text('翻译进度'), Text('$translated / ${entries.length} 条')]),
        const SizedBox(height: 8), LinearProgressIndicator(value: running ? (total == 0 ? null : completed / total) : (entries.isEmpty ? 0 : translated / entries.length)),
        if (running) Padding(padding: const EdgeInsets.only(top: 6), child: Text(_estimatedRemaining(), style: Theme.of(context).textTheme.bodySmall)),
        const SizedBox(height: 8),
        Wrap(spacing: 14, runSpacing: 4, children: [
          Text('术语命中 $_glossaryHits', style: Theme.of(context).textTheme.bodySmall),
          Text('缓存命中 $_cacheHits', style: Theme.of(context).textTheme.bodySmall),
          Text('去重复用 $_deduplicatedHits', style: Theme.of(context).textTheme.bodySmall),
          Text('实际 API 请求 $_requestBatches', style: Theme.of(context).textTheme.bodySmall),
          Text('缓存写入 $_cacheWrites', style: Theme.of(context).textTheme.bodySmall),
          if (_cacheWriteFailures > 0)
            Text('缓存失败 $_cacheWriteFailures', style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
          if (_cacheWriteSkipped > 0)
            Text('缓存跳过 $_cacheWriteSkipped（当前模式不保存）', style: Theme.of(context).textTheme.bodySmall),
          if (_skippedUntranslatable > 0)
            Text('跳过不可翻译 $_skippedUntranslatable 条（纯符号/控制码）', style: Theme.of(context).textTheme.bodySmall),
        ]),
        if (!running && _cacheHits == 0 && _cacheWrites > 0)
          Padding(padding: const EdgeInsets.only(top: 4), child: Text('提示：本次没有复用到任务开始前已存在的缓存；本次新翻译已写入缓存，后续重复翻译时才会计入缓存命中。术语命中单独统计。', style: Theme.of(context).textTheme.bodySmall)),
        if (_cacheWriteError != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text('最近一次缓存错误：$_cacheWriteError', style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error)),
          ),
        const SizedBox(height: 6),
        Align(alignment: Alignment.centerLeft, child: TextButton.icon(
          onPressed: _openBackgroundPowerSettings,
          icon: const Icon(Icons.battery_saver_outlined),
          label: const Text('后台保活 / 电池优化设置'),
        )),
        const SizedBox(height: 8),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          value: useAgentPipeline,
          onChanged: running || writingBack ? null : (value) => setState(() => useAgentPipeline = value),
          title: const Text('使用 Agent 全自动流水线'),
          subtitle: const Text('开启后由 Agent 统一启动翻译、检查、校对和导出；不要再单独启动第二个任务。'),
        ),
        const SizedBox(height: 6), SizedBox(width: double.infinity, child: FilledButton.icon(onPressed: running || writingBack ? null : _startSelectedWorkflow, icon: Icon(running ? Icons.hourglass_top : useAgentPipeline ? Icons.auto_awesome : Icons.play_arrow), label: Text(running ? '翻译进行中…' : useAgentPipeline ? '启动 Agent 全自动流水线' : translated > 0 ? '继续 / 翻译剩余条目' : '开始 AI 翻译'))),
        const SizedBox(height: 8),
        SizedBox(width: double.infinity, child: OutlinedButton.icon(
          onPressed: running || writingBack ? null : supplementUntranslatedEntries,
          icon: const Icon(Icons.playlist_add_check),
          label: const Text('单独补全未翻译条目（不覆盖已有译文）'),
        )),
        if (!running && !writingBack && _failedEntryIndexes.isNotEmpty) ...[
          const SizedBox(height: 8),
          SizedBox(width: double.infinity, child: OutlinedButton.icon(
            onPressed: () => _start(retryOnly: _failedEntryIndexes.toSet()),
            icon: const Icon(Icons.refresh),
            label: Text('仅重新翻译失败的 ${_failedEntryIndexes.length} 条文本'),
          )),
        ],
        if (running) ...[
          const SizedBox(height: 8),
          SizedBox(width: double.infinity, child: OutlinedButton.icon(
            onPressed: _control == null ? null : () {
              setState(() {
                if (paused) {
                  _control!.resume();
                  unawaited(ForegroundTranslationService.updateStatus('GameTranslator AI 正在翻译', '任务已恢复，当前进度 $completed / $total').catchError((_) {}));
                  paused = false;
                  _recordActiveTaskEvent(event: 'resumed', message: '用户继续了翻译任务。');
                } else {
                  _control!.pause();
                  unawaited(ForegroundTranslationService.updateStatus('GameTranslator AI 已暂停', '已完成 $completed / $total 条；等待你继续').catchError((_) {}));
                  paused = true;
                  _recordActiveTaskEvent(event: 'paused', message: '用户请求暂停；当前批次结束后暂停。');
                }
              });
            },
            icon: Icon(paused ? Icons.play_arrow : Icons.pause),
            label: Text(paused ? '继续翻译' : '暂停翻译（完成当前批次后暂停）'),
          )),
          const SizedBox(height: 8),
          SizedBox(width: double.infinity, child: OutlinedButton.icon(
            onPressed: _control == null ? null : () {
              _control!.cancel();
              unawaited(ForegroundTranslationService.updateStatus('GameTranslator AI 正在停止', '正在保存当前批次，请稍候…').catchError((_) {}));
              _recordActiveTaskEvent(event: 'stop_requested', message: '用户请求安全停止，当前批次结束后退出。');
              setState(() { paused = false; message = '正在停止任务，当前批次结束后会安全退出…'; messageOk = null; });
            },
            icon: const Icon(Icons.stop_circle_outlined),
            label: const Text('停止任务并保存进度'),
          )),
        ],
        if (translated > 0) ...[const SizedBox(height: 8), SizedBox(width: double.infinity, child: OutlinedButton.icon(onPressed: running || writingBack ? null : _writeBack, icon: Icon(writingBack ? Icons.hourglass_top : Icons.save_alt), label: Text(writingBack ? '正在写回…' : '备份并写回游戏文件')))],
        if (_lastExport != null) ...[
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Row(children: [Icon(Icons.task_alt), SizedBox(width: 8), Expanded(child: Text('翻译结果已保存', style: TextStyle(fontWeight: FontWeight.w700)))]),
              const SizedBox(height: 6),
              Text('保存位置：${_lastExport!.directoryPath}', style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 8, children: [
                OutlinedButton.icon(
                  onPressed: () async {
                    await _openExportFile(_lastExport!.resultFilePath, 'application/json');
                  },
                  icon: const Icon(Icons.open_in_new),
                  label: const Text('打开翻译结果'),
                ),
                OutlinedButton.icon(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: _lastExport!.directoryPath));
                    if (mounted) setState(() { message = '保存路径已复制'; messageOk = true; });
                  },
                  icon: const Icon(Icons.copy),
                  label: const Text('复制保存路径'),
                ),
                OutlinedButton.icon(
                  onPressed: _openDownloadsFolder,
                  icon: const Icon(Icons.folder_open),
                  label: const Text('打开 Download 文件夹'),
                ),
                OutlinedButton.icon(
                  onPressed: () async {
                    await _openExportFile(_lastExport!.guideFilePath, 'text/plain');
                  },
                  icon: const Icon(Icons.menu_book_outlined),
                  label: const Text('查看本引擎替换说明'),
                ),
              ]),
            ]),
          ),
        ),
      ],
      if (message != null) Padding(padding: const EdgeInsets.only(top: 10), child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: InkWell(
            onTap: message!.length > 60 ? _showMessageDialog : null,
            child: Text(message!, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: messageOk == false ? Theme.of(context).colorScheme.error : messageOk == true ? Colors.green : Theme.of(context).colorScheme.onSurfaceVariant))),
          ),
          IconButton(
            tooltip: '复制报错',
            icon: const Icon(Icons.copy, size: 18),
            onPressed: message!.trim().isEmpty ? null : () => _copyMessage(message!),
          ),
        ],
      )),
      ]))),

      if (taskLogAsync != null) ...[
        const SizedBox(height: 18),
        const SizedBox(height: 8),
        taskLogAsync.when(
          loading: () => const LinearProgressIndicator(),
          error: (error, stack) => Text('任务记录读取失败：$error', style: Theme.of(context).textTheme.bodySmall),
          data: (items) {
            if (items.isEmpty) {
              return const Card(child: ListTile(
                leading: Icon(Icons.history),
                title: Text('暂无任务记录'),
                subtitle: Text('开始翻译后，会在这里保留最近任务状态。'),
              ));
            }
            final latestEvent = items.first.event;
            final mayHaveBeenInterrupted = !running && const {
              'started', 'batch_saved', 'paused', 'resumed', 'stop_requested',
            }.contains(latestEvent);
            return Card(
              child: ExpansionTile(
                initiallyExpanded: _showTaskHistory,
                onExpansionChanged: (expanded) => setState(() => _showTaskHistory = expanded),
                leading: const Icon(Icons.history),
                title: const Text('最近任务记录'),
                subtitle: Text('最近 ${items.length} 条记录 · 默认收起'),
                children: [
                  if (mayHaveBeenInterrupted)
                    const ListTile(
                      leading: Icon(Icons.info_outline),
                      title: Text('上次任务可能意外中断'),
                      subtitle: Text('已保存的翻译批次仍在本地。再次开始翻译即可跳过已完成条目，继续剩余内容。'),
                    ),
                  ...items.map((item) => ListTile(
                    dense: true,
                    leading: Icon(_taskEventIcon(item.event)),
                    title: Text(_taskEventTitle(item.event)),
                    subtitle: Text(item.message, maxLines: 2, overflow: TextOverflow.ellipsis),
                    trailing: Text(
                      _formatTaskLogTime(item.createdAt),
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                  )),
                ],
              ),
            );
          },
        ),
      ],
      const SizedBox(height: 18),
      Text('翻译预览', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
      const SizedBox(height: 8),
      if (entries.isEmpty) const Card(child: ListTile(leading: Icon(Icons.text_snippet_outlined), title: Text('暂无待翻译文本'), subtitle: Text('导入项目并完成文本提取后，这里会显示原文和译文。')))
      else ...entries.take(8).map((entry) => Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(entry.speaker?.isNotEmpty == true ? entry.speaker! : entry.file.split('/').last, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: Theme.of(context).colorScheme.primary)),
        const SizedBox(height: 5), Text(entry.source),
        const Divider(height: 16),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: Text(entry.target ?? '等待翻译…', style: TextStyle(color: entry.target == null ? Theme.of(context).colorScheme.onSurfaceVariant : null))),
          IconButton(tooltip: '校对译文', onPressed: () => _editTranslation(entry), icon: const Icon(Icons.edit_note)),
        ]),
      ])))),
    ]);
  }
}

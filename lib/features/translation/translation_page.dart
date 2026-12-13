import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/storage/storage_providers.dart';
import '../../core/background/foreground_translation_service.dart';
import '../../core/models/entry.dart';
import '../../core/translation/llm_client.dart';
import '../../core/translation/translation_service.dart';
import '../projects/project_session.dart';
import '../projects/project_providers.dart';

class TranslationPage extends ConsumerStatefulWidget {
  const TranslationPage({super.key});
  @override ConsumerState<TranslationPage> createState() => _TranslationPageState();
}

class _TranslationPageState extends ConsumerState<TranslationPage> {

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
  bool paused = false;
  TranslationTaskControl? _control;
  bool writingBack = false;
  int completed = 0;
  int total = 0;
  String? message;
  bool? messageOk;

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

  Future<void> _start() async {
    final session = ref.read(projectSessionProvider);
    final project = session.project;
    if (project == null || session.entries.isEmpty) {
      setState(() { message = '请先在「项目」页面导入游戏并提取文本'; messageOk = false; });
      return;
    }
    final control = TranslationTaskControl();
    var foregroundStarted = false;
    _control = control;
    setState(() { running = true; paused = false; completed = session.entries.where((e) => e.target?.isNotEmpty == true).length; total = session.entries.length; message = '正在准备翻译…'; messageOk = null; });
    try {
      final settings = await ref.read(settingsRepositoryProvider).load();
      if (settings.apiKeys.isEmpty) throw StateError('请先在「设置」页面配置 API Key');
      await ForegroundTranslationService.start();
      foregroundStarted = true;
      final repository = ref.read(entryRepositoryProvider);
      final glossaryTerms = await ref.read(glossaryRepositoryProvider).load();
      final glossary = {for (final term in glossaryTerms) term.source: term.target};
      final projectId = repository.projectIdFor(project.rootUri);
      final service = TranslationService(LlmClient(settings.toLlmConfig()));
      final result = await service.translate(
        entries: session.entries,
        sourceLanguage: sourceLanguage.trim().isEmpty ? 'auto' : sourceLanguage.trim(),
        targetLanguage: targetLanguage.trim().isEmpty ? '简体中文' : targetLanguage.trim(),
        glossary: glossary,
        onProgress: (done, count) {
          if (mounted) setState(() { completed = done; total = count; });
          unawaited(ForegroundTranslationService.updateProgress(done, count));
        },
        onBatchCompleted: (updated) async {
          ref.read(projectSessionProvider.notifier).updateEntries(updated);
          await repository.saveEntries(projectId, updated);
        },
        control: control,
      );
      ref.read(projectSessionProvider.notifier).updateEntries(result);
      if (mounted) setState(() { message = '翻译完成：${result.where((e) => e.target?.isNotEmpty == true).length} / ${result.length} 条'; messageOk = true; });
    } catch (error) {
      if (mounted) setState(() { message = '翻译中断：$error。已完成批次已保存，可再次开始续翻。'; messageOk = false; });
    } finally {
      if (foregroundStarted) {
        try { await ForegroundTranslationService.stop(); } catch (_) {}
      }
      _control = null;
      if (mounted) setState(() { running = false; paused = false; });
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
          await repository.saveEntries(repository.projectIdFor(project.rootUri), updated);
        }
      }
    }
    controller.dispose();
  }

  Future<void> _writeBack() async {
    final session = ref.read(projectSessionProvider);
    final project = session.project;
    if (project == null || session.entries.every((e) => e.target?.isNotEmpty != true)) return;
    final approved = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('写回游戏文件？'),
      content: const Text('应用会先为所有将要修改的原文件创建备份，再写入译文。建议先关闭正在运行的游戏。'),
      actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')), FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('备份并写回'))],
    ));
    if (approved != true) return;
    setState(() { writingBack = true; message = '正在备份并写回…'; messageOk = null; });
    try {
      await ref.read(safGameProjectServiceProvider).writeBack(project, session.entries);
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
    return ListView(padding: const EdgeInsets.all(20), children: [
      Text('翻译任务', style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
      const SizedBox(height: 6), const Text('三个引擎共用同一套 AI 翻译核心。'),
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
        const SizedBox(height: 14), SizedBox(width: double.infinity, child: FilledButton.icon(onPressed: running || writingBack ? null : _start, icon: Icon(running ? Icons.hourglass_top : Icons.play_arrow), label: Text(running ? '翻译进行中…' : translated > 0 ? '继续 / 翻译剩余条目' : '开始 AI 翻译'))),
        if (running) ...[
          const SizedBox(height: 8),
          SizedBox(width: double.infinity, child: OutlinedButton.icon(
            onPressed: _control == null ? null : () {
              setState(() {
                if (paused) { _control!.resume(); paused = false; }
                else { _control!.pause(); paused = true; }
              });
            },
            icon: Icon(paused ? Icons.play_arrow : Icons.pause),
            label: Text(paused ? '继续翻译' : '暂停翻译（完成当前批次后暂停）'),
          )),
          const SizedBox(height: 8),
          SizedBox(width: double.infinity, child: OutlinedButton.icon(
            onPressed: _control == null ? null : () {
              _control!.cancel();
              setState(() { paused = false; message = '正在停止任务，当前批次结束后会安全退出…'; messageOk = null; });
            },
            icon: const Icon(Icons.stop_circle_outlined),
            label: const Text('停止任务并保存进度'),
          )),
        ],
        if (translated > 0) ...[const SizedBox(height: 8), SizedBox(width: double.infinity, child: OutlinedButton.icon(onPressed: running || writingBack ? null : _writeBack, icon: Icon(writingBack ? Icons.hourglass_top : Icons.save_alt), label: Text(writingBack ? '正在写回…' : '备份并写回游戏文件')))],
        if (message != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(message!, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: messageOk == false ? Theme.of(context).colorScheme.error : messageOk == true ? Colors.green : Theme.of(context).colorScheme.onSurfaceVariant))),
      ]))),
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

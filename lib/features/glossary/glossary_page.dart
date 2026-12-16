import 'dart:convert';
import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/storage/glossary_repository.dart';
import '../../core/storage/storage_providers.dart';
import '../../core/storage/translation_memory_repository.dart';
import '../../core/models/entry.dart';
import '../../core/translation/llm_client.dart';
import '../../core/translation/translation_service.dart';
import '../projects/project_session.dart';

class GlossaryPage extends ConsumerStatefulWidget {
  const GlossaryPage({super.key});
  @override
  ConsumerState<GlossaryPage> createState() => _GlossaryPageState();
}

class _GlossaryPageState extends ConsumerState<GlossaryPage> with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 2, vsync: this);
  final _search = TextEditingController();
  final _cacheSearch = TextEditingController();
  List<GlossaryTerm> terms = [];
  List<TranslationCacheEntry> cacheEntries = [];
  final Set<int> selected = {};
  bool loading = true;
  bool cacheLoading = true;
  bool _cacheImporting = false;
  bool _builtInsEnsured = false;
  String category = '全部';
  int cacheTotal = 0;
  CacheUsage cacheUsage = const CacheUsage(entries: 0, bytes: 0);
  CachePolicy cachePolicy = const CachePolicy();
  int cacheOffset = 0;
  int _cacheLoadGeneration = 0;
  static const int _pageSize = 100;

  @override
  void initState() {
    super.initState();
    unawaited(_loadTerms());
    unawaited(_loadCache(reset: true));
    _tabs.addListener(() { if (mounted) setState(() {}); });
    _search.addListener(() => setState(() {}));
    _cacheSearch.addListener(() => _loadCache(reset: true));
  }

  @override
  void dispose() {
    _tabs.dispose();
    _search.dispose();
    _cacheSearch.dispose();
    super.dispose();
  }

  Future<void> _loadTerms() async {
    try {
      final repo = ref.read(glossaryRepositoryProvider);
      if (!_builtInsEnsured) {
        await repo.ensureBuiltInTerms();
        _builtInsEnsured = true;
      }
      final result = await repo.load();
      if (mounted) setState(() { terms = result; loading = false; });
    } catch (e) {
      if (mounted) setState(() { loading = false; });
      _snack('读取术语表失败：$e');
    }
  }

  Future<void> _loadCache({bool reset = false}) async {
    final generation = ++_cacheLoadGeneration;
    if (reset) { cacheOffset = 0; cacheEntries = []; }
    if (mounted) setState(() => cacheLoading = true);
    try {
      final repo = ref.read(translationMemoryRepositoryProvider);
      final project = ref.read(projectSessionProvider).project;
      final projectId = project == null ? 'global' : ref.read(entryRepositoryProvider).projectIdFor(project.rootUri);
      await repo.activateProject(projectId);
      final total = await repo.count(query: _cacheSearch.text);
      final usage = await repo.usage();
      final policy = await repo.loadPolicy();
      final rows = await repo.list(limit: _pageSize, offset: cacheOffset, query: _cacheSearch.text);
      // A slower initial/global read must never overwrite the newer project-scoped result.
      if (!mounted || generation != _cacheLoadGeneration) return;
      setState(() {
        cacheTotal = total;
        cacheUsage = usage;
        cachePolicy = policy;
        cacheEntries = reset ? rows : [...cacheEntries, ...rows];
        cacheLoading = false;
      });
    } catch (e) {
      if (mounted && generation == _cacheLoadGeneration) {
        setState(() => cacheLoading = false);
        _snack('读取缓存失败：$e');
      }
    }
  }

  void _snack(String text) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _edit({GlossaryTerm? term}) async {
    final source = TextEditingController(text: term?.source ?? '');
    final target = TextEditingController(text: term?.target ?? '');
    final note = TextEditingController(text: term?.note ?? '');
    final categoryController = TextEditingController(text: term?.category ?? '自定义');
    final approved = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: Text(term == null ? '添加术语' : '编辑术语'),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: source, decoration: const InputDecoration(labelText: '原文 / 术语')),
        TextField(controller: target, decoration: const InputDecoration(labelText: '固定译法')),
        TextField(controller: note, decoration: const InputDecoration(labelText: '备注')),
        TextField(controller: categoryController, decoration: const InputDecoration(labelText: '分类')),
      ])),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('保存')),
      ],
    ));
    if (approved == true && source.text.trim().isNotEmpty && target.text.trim().isNotEmpty) {
      final repo = ref.read(glossaryRepositoryProvider);
      await repo.save(id: term?.id, source: source.text, target: target.text, note: note.text,
        category: categoryController.text.trim().isEmpty ? '自定义' : categoryController.text.trim(),
        lang: term?.lang ?? 'all', protect: term?.protect ?? false, enabled: term?.enabled ?? true);
      if (term != null && (term.target != target.text.trim() || term.source != source.text.trim())) {
        final affected = await ref.read(translationMemoryRepositoryProvider).markContainingSourceStale(term.source);
        if (affected > 0 && mounted) {
          _snack('已标记 $affected 条相关缓存为「与术语表不一致」，原译文已保留；可逐条选择按新术语重翻。');
          await _loadCache(reset: true);
        }
      }
      await _loadTerms();
    }
    source.dispose(); target.dispose(); note.dispose(); categoryController.dispose();
  }

  Future<void> _editCache(TranslationCacheEntry entry) async {
    final controller = TextEditingController(text: entry.target);
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('编辑缓存译文'),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('原文：${entry.source}'),
        const SizedBox(height: 8),
        TextField(controller: controller, minLines: 2, maxLines: 8, decoration: const InputDecoration(labelText: '译文')),
      ])),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('保存'))],
    ));
    if (ok == true) {
      await ref.read(translationMemoryRepositoryProvider).updateEntry(entry, controller.text);
      await _loadCache(reset: true);
    }
    controller.dispose();
  }

  Future<void> _retranslateCacheEntry(TranslationCacheEntry entry) async {
    if (entry.isLocked) {
      final approved = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
        title: const Text('覆盖锁定译文？'),
        content: const Text('这条缓存已被手动校对并锁定。明确重翻后会用新译文替换它，并解除锁定。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('确认重翻')),
        ],
      ));
      if (approved != true) return;
    }
    try {
      final settings = await ref.read(settingsRepositoryProvider).load();
      if (settings.apiKeys.isEmpty) throw StateError('请先在设置中配置 API Key');
      final glossaryRepository = ref.read(glossaryRepositoryProvider);
      final terms = await glossaryRepository.load();
      final glossary = GlossaryRepository.selectPromptTerms(terms, [entry.source], entry.sourceLanguage);
      final translated = await TranslationService(LlmClient(settings.toLlmConfig())).translate(
        entries: [TranslationEntry(id: 'cache-retranslate', file: 'cache', locator: 'cache', source: entry.source)],
        sourceLanguage: entry.sourceLanguage,
        targetLanguage: entry.targetLanguage,
        glossary: glossary,
        batchSize: 1,
        maxConcurrentBatches: 1,
        maxRetries: settings.maxRetries,
      );
      final target = translated.single.target;
      if (target == null || target.trim().isEmpty) throw StateError('模型没有返回有效译文');
      await ref.read(translationMemoryRepositoryProvider).replaceAfterRetranslation(entry, target, settings.model);
      await _loadCache(reset: true);
      _snack('已按当前术语表重新翻译并更新缓存');
    } catch (e) {
      _snack('重翻失败，原缓存已保留：$e');
    }
  }

  bool _cacheMismatch(TranslationCacheEntry entry) {
    final applicable = GlossaryRepository.selectPromptTerms(terms, [entry.source], entry.sourceLanguage);
    for (final term in applicable.entries) {
      if (!entry.target.toLowerCase().contains(term.value.toLowerCase())) return true;
    }
    return false;
  }

  Future<void> _editTermCategory() async {
    final controller = TextEditingController();
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('批量修改分类'),
      content: TextField(controller: controller, decoration: const InputDecoration(labelText: '新分类')),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('应用'))],
    ));
    if (ok == true && controller.text.trim().isNotEmpty) {
      await ref.read(glossaryRepositoryProvider).setCategoryMany(selected, controller.text.trim());
      selected.clear(); await _loadTerms();
    }
    controller.dispose();
  }

  Future<void> _deleteSelected() async {
    await ref.read(glossaryRepositoryProvider).deleteMany(selected);
    selected.clear(); await _loadTerms();
  }

  Future<void> _importTerms({String? initialText}) async {
    final controller = TextEditingController(text: initialText ?? '');
    final approved = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('导入术语 JSON'),
      content: SizedBox(width: double.maxFinite, child: TextField(controller: controller, minLines: 6, maxLines: 12,
        decoration: const InputDecoration(hintText: '粘贴术语 JSON 数组', border: OutlineInputBorder()))),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('预览'))],
    ));
    if (approved == true) {
      try {
        final decoded = jsonDecode(controller.text);
        if (decoded is! List) throw const FormatException('术语 JSON 必须是数组');
        final existing = {for (final t in terms) '${t.lang}|${t.source}': t};
        var added = 0, updated = 0, unchanged = 0;
        for (final item in decoded) {
          if (item is! Map) continue;
          final source = item['source']?.toString() ?? '';
          final lang = item['lang']?.toString() ?? 'all';
          final old = existing['$lang|$source'];
          if (old == null) { added++; }
          else if (old.target != item['target']?.toString()) { updated++; }
          else { unchanged++; }
        }
        if (!mounted) return;
        final mode = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
          title: const Text('导入预览'),
          content: Text('新增 $added 条、更新 $updated 条、相同 $unchanged 条。\n\n请选择导入方式。'),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx, 'cancel'), child: const Text('取消')),
            TextButton(onPressed: () => Navigator.pop(ctx, 'merge'), child: const Text('合并')),
            FilledButton(onPressed: () => Navigator.pop(ctx, 'replace'), child: const Text('覆盖'))],
        ));
        if (mode == 'merge' || mode == 'replace') {
          final count = await ref.read(glossaryRepositoryProvider).importJson(controller.text, overwriteConflicts: mode == 'replace');
          final memory = ref.read(translationMemoryRepositoryProvider);
          for (final item in decoded) {
            if (item is Map) {
              final source = item['source']?.toString() ?? '';
              if (source.trim().isNotEmpty) await memory.markContainingSourceStale(source);
            }
          }
          await _loadTerms();
          await _loadCache(reset: true);
          _snack('术语导入完成：写入 $count 条；相关缓存已标记待检查');
        }
      } catch (e) { _snack('术语导入失败：$e'); }
    }
    controller.dispose();
  }

  Future<void> _runCacheImport(String content) async {
    if (_cacheImporting) return;
    setState(() => _cacheImporting = true);
    try {
      final repo = ref.read(translationMemoryRepositoryProvider);
      final preview = await repo.previewImport(content);
      if (!mounted) return;
      final mode = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
        title: const Text('缓存导入预览'),
        content: Text('新增 ${preview.added} 条、更新 ${preview.updated} 条冲突、相同 ${preview.unchanged} 条。\\n\\n合并会保留本机冲突译文；覆盖会用导入文件更新冲突项（本机锁定译文仍受保护）。'),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx, 'cancel'), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(ctx, 'merge'), child: const Text('合并')),
          FilledButton(onPressed: () => Navigator.pop(ctx, 'replace'), child: const Text('覆盖'))],
      ));
      if (mode == 'merge' || mode == 'replace') {
        final changed = await repo.applyImport(preview, overwrite: mode == 'replace');
        await _loadCache(reset: true);
        _snack('缓存导入完成：变更 $changed 条');
      }
    } catch (e) {
      _snack('缓存导入失败：$e');
    } finally {
      if (mounted) setState(() => _cacheImporting = false);
    }
  }

  Future<void> _importCache({String? initialText}) async {
    if (initialText != null) {
      await _runCacheImport(initialText);
      return;
    }
    final controller = TextEditingController();
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('导入翻译缓存'),
      content: SizedBox(width: double.maxFinite, child: TextField(controller: controller, minLines: 6, maxLines: 12,
        decoration: const InputDecoration(hintText: '粘贴缓存 JSON', border: OutlineInputBorder()))),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('预览'))],
    ));
    if (ok == true) await _runCacheImport(controller.text);
    controller.dispose();
  }

  Future<void> _pickImport(bool cache) async {
    final file = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: ['json']);
    if (file == null) return;
    final bytes = await file.readAsBytes();
    final text = await Isolate.run(() => utf8.decode(bytes));
    if (cache) { await _runCacheImport(text); }
    else { await _importTerms(initialText: text); }
  }

  Future<void> _saveFile(String name, String content) async {
    try {
      final path = await FilePicker.saveFile(fileName: name, bytes: Uint8List.fromList(utf8.encode(content)));
      if (path != null) _snack('已保存文件：$path');
    } catch (e) { _snack('保存文件失败：$e'); }
  }

  Future<void> _exportTerms() async {
    final text = await ref.read(glossaryRepositoryProvider).exportJson();
    await _saveFile('game-glossary.json', text);
  }

  Future<void> _exportCache() async {
    final text = await ref.read(translationMemoryRepositoryProvider).exportJson();
    await _saveFile('translation-cache.json', text);
  }

  Future<void> _clearCache() async {
    final scope = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('选择清理范围'),
      content: const Text('清理操作会立即删除所选范围内的缓存；「当前项目全部」和「全部项目」都会删除对应范围内的锁定译文。'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, 'cancel'), child: const Text('取消')),
        TextButton(onPressed: () => Navigator.pop(ctx, 'project'), child: const Text('当前项目全部')),
        TextButton(onPressed: () => Navigator.pop(ctx, 'unlocked'), child: const Text('仅未锁定')),
        TextButton(onPressed: () => Navigator.pop(ctx, 'stale'), child: const Text('仅术语冲突')),
        FilledButton(onPressed: () => Navigator.pop(ctx, 'all'), child: const Text('全部项目')),
      ],
    ));
    if (scope == null || scope == 'cancel') return;
    final repo = ref.read(translationMemoryRepositoryProvider);
    final removed = await switch (scope) {
      'all' => repo.clear(allProjects: true),
      'unlocked' => repo.clear(onlyUnlocked: true),
      'stale' => repo.clear(onlyStale: true),
      _ => repo.clear(),
    };
    await _loadCache(reset: true);
    _snack('已清理 $removed 条缓存');
  }

  Future<void> _editCacheLimits() async {
    final entries = TextEditingController(text: cachePolicy.maxEntries.toString());
    final megabytes = TextEditingController(text: (cachePolicy.maxBytes / (1024 * 1024)).round().toString());
    final approved = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('设置缓存上限'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: entries, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: '最大条数', helperText: '建议 20,000 条')),
        TextField(controller: megabytes, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: '最大占用（MB）', helperText: '建议 50 MB')),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('保存')),
      ],
    ));
    if (approved == true) {
      final maxEntries = int.tryParse(entries.text)?.clamp(100, 1000000).toInt();
      final maxBytes = int.tryParse(megabytes.text)?.clamp(1, 2048).toInt();
      if (maxEntries == null || maxBytes == null) {
        _snack('请输入有效的条数和 MB 数值');
      } else {
        final next = CachePolicy(mode: CacheRetentionMode.bounded, maxEntries: maxEntries, maxBytes: maxBytes * 1024 * 1024);
        await ref.read(translationMemoryRepositoryProvider).savePolicy(next);
        await _loadCache(reset: true);
      }
    }
    entries.dispose();
    megabytes.dispose();
  }

  Future<void> _changeCacheMode(CacheRetentionMode mode) async {
    final next = CachePolicy(mode: mode, maxEntries: cachePolicy.maxEntries, maxBytes: cachePolicy.maxBytes);
    await ref.read(translationMemoryRepositoryProvider).savePolicy(next);
    await _loadCache(reset: true);
  }

  String _cacheModeLabel(CacheRetentionMode mode) => switch (mode) {
    CacheRetentionMode.none => '不保存',
    CacheRetentionMode.session => '仅本次会话',
    CacheRetentionMode.bounded => '${cachePolicy.maxEntries} 条 / ${(cachePolicy.maxBytes / (1024 * 1024)).round()} MB',
    CacheRetentionMode.days7 => '7 天',
    CacheRetentionMode.days30 => '30 天',
    CacheRetentionMode.days90 => '90 天',
    CacheRetentionMode.unlimited => '全部保存',
  };

  @override
  Widget build(BuildContext context) {
    ref.listen<ProjectSession>(projectSessionProvider, (previous, next) {
      if (previous?.project?.rootUri != next.project?.rootUri) {
        unawaited(_loadCache(reset: true));
      }
    });
    final categories = ['全部', ...terms.map((e) => '${e.lang} · ${e.category}').toSet().toList()..sort()];
    final query = _search.text.trim().toLowerCase();
    final filtered = terms.where((t) =>
      (category == '全部' || '${t.lang} · ${t.category}' == category) &&
      (query.isEmpty || t.source.toLowerCase().contains(query) || t.target.toLowerCase().contains(query) || (t.note ?? '').toLowerCase().contains(query))
    ).toList();
    return Scaffold(
      body: Column(children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 12, 8, 4), child: Row(children: [
          Expanded(child: Text('术语与缓存', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800))),
          PopupMenuButton<String>(tooltip: '导入 / 导出', position: PopupMenuPosition.under, icon: const Icon(Icons.more_vert), onSelected: (v) {
            switch(v) {
              case 'term_import': _pickImport(false);
              case 'term_export': _exportTerms();
              case 'cache_import': _pickImport(true);
              case 'cache_export': _exportCache();
              case 'paste_term': _importTerms();
              case 'paste_cache': _importCache();
            }
          }, itemBuilder: (_) => const [
            PopupMenuItem(value:'term_import', child:Text('从文件导入术语')),
            PopupMenuItem(value:'term_export', child:Text('术语导出为文件')),
            PopupMenuItem(value:'paste_term', child:Text('粘贴导入术语 JSON')),
            PopupMenuDivider(),
            PopupMenuItem(value:'cache_import', child:Text('从文件导入缓存')),
            PopupMenuItem(value:'cache_export', child:Text('缓存导出为文件')),
            PopupMenuItem(value:'paste_cache', child:Text('粘贴导入缓存 JSON')),
          ]),
        ])),
        TabBar(controller: _tabs, tabs: const [Tab(text: '术语'), Tab(text: '翻译缓存')]),
        if (_cacheImporting) const LinearProgressIndicator(),
        Expanded(child: TabBarView(controller: _tabs, children: [
          Column(children: [
            Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 4), child: TextField(controller: _search,
              decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: '搜索原文、译文或备注', border: OutlineInputBorder(), isDense: true))),
            SizedBox(height: 48, child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12), children: [
              for (final c in categories) Padding(padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                child: ChoiceChip(label: Text(c), selected: category == c, onSelected: (_) => setState(() => category = c))),
            ])),
            Padding(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4), child: Row(children: [
              Text('共 ${filtered.length} / ${terms.length} 条术语'),
              const Spacer(),
              if (selected.isNotEmpty) ...[
                TextButton(onPressed: _editTermCategory, child: const Text('批量改分类')),
                TextButton(onPressed: _deleteSelected, child: const Text('批量删除')),
                TextButton(onPressed: () => setState(selected.clear), child: const Text('取消选择')),
              ],
            ])),
            Expanded(child: loading ? const Center(child:CircularProgressIndicator()) : ListView.builder(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 120), itemCount: filtered.length,
              itemBuilder: (ctx, i) {
                final t = filtered[i]; final isSelected = selected.contains(t.id);
                return Card(child: GestureDetector(
                  onLongPress: () => setState(() => selected.add(t.id)),
                  child: ListTile(
                    selected: isSelected,
                    leading: selected.isNotEmpty ? Checkbox(value:isSelected, onChanged:(v)=>setState((){if(v==true) selected.add(t.id); else selected.remove(t.id);} ))
                      : null,
                    title: Text(t.source, style: const TextStyle(fontWeight:FontWeight.w700)),
                    subtitle: Text('${t.target}\n${t.lang} · ${t.category}${t.note?.isNotEmpty == true ? ' · ${t.note}' : ''}'),
                    isThreeLine: true,
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      Switch(value:t.enabled, onChanged:(v) async {
                        await ref.read(glossaryRepositoryProvider).save(id:t.id, source:t.source, target:t.target, note:t.note, category:t.category, lang:t.lang, protect:t.protect, enabled:v);
                        await _loadTerms();
                      }),
                      PopupMenuButton<String>(onSelected:(v) async {
                        if (v == 'edit') await _edit(term:t);
                        if (v == 'delete') { await ref.read(glossaryRepositoryProvider).delete(t.id); await ref.read(translationMemoryRepositoryProvider).markContainingSourceStale(t.source); await _loadTerms(); await _loadCache(reset:true); }
                      }, itemBuilder:(_) => const [
                        PopupMenuItem(value:'edit', child:Text('编辑')),
                        PopupMenuItem(value:'delete', child:Text('删除')),
                      ]),
                    ]),
                  ),
                ));
              },
            )),
          ]),
          Column(children: [
            Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 4), child: TextField(controller:_cacheSearch,
              decoration: const InputDecoration(prefixIcon:Icon(Icons.search), hintText:'搜索缓存原文或译文', border:OutlineInputBorder(), isDense:true))),
            Padding(padding: const EdgeInsets.symmetric(horizontal:16, vertical:8), child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('缓存共 $cacheTotal 条', style: Theme.of(context).textTheme.bodyLarge),
                    const SizedBox(height: 3),
                    Text(
                      '文本占用 ${cacheUsage.formattedBytes} · 模式：${_cacheModeLabel(cachePolicy.mode)}',
                      style: Theme.of(context).textTheme.bodySmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                )),
                PopupMenuButton<String>(
                  tooltip: '缓存操作',
                  icon: const Icon(Icons.more_vert),
                  onSelected: (value) {
                    switch (value) {
                      case 'mode_none': _changeCacheMode(CacheRetentionMode.none);
                      case 'mode_session': _changeCacheMode(CacheRetentionMode.session);
                      case 'mode_bounded': _changeCacheMode(CacheRetentionMode.bounded);
                      case 'mode_7days': _changeCacheMode(CacheRetentionMode.days7);
                      case 'mode_30days': _changeCacheMode(CacheRetentionMode.days30);
                      case 'mode_90days': _changeCacheMode(CacheRetentionMode.days90);
                      case 'mode_unlimited': _changeCacheMode(CacheRetentionMode.unlimited);
                      case 'limits': _editCacheLimits();
                      case 'clear': _clearCache();
                    }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem<String>(enabled: false, child: Text('保存模式')),
                    PopupMenuItem(value: 'mode_none', child: Text('不保存')),
                    PopupMenuItem(value: 'mode_session', child: Text('仅本次运行（重启清理）')),
                    PopupMenuItem(value: 'mode_bounded', child: Text('按上限保存（默认）')),
                    PopupMenuItem(value: 'mode_7days', child: Text('保留 7 天')),
                    PopupMenuItem(value: 'mode_30days', child: Text('保留 30 天')),
                    PopupMenuItem(value: 'mode_90days', child: Text('保留 90 天')),
                    PopupMenuItem(value: 'mode_unlimited', child: Text('全部保存')),
                    PopupMenuDivider(),
                    PopupMenuItem(value: 'limits', child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      leading: Icon(Icons.settings_outlined),
                      title: Text('设置条数和空间上限'),
                    )),
                    PopupMenuItem(value: 'clear', child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      leading: Icon(Icons.delete_sweep_outlined),
                      title: Text('清理缓存'),
                    )),
                  ],
                ),
              ],
            )),
            Expanded(child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
              itemCount: cacheEntries.length + (cacheLoading ? 1 : 0) + (cacheEntries.isEmpty && !cacheLoading ? 1 : 0) + (cacheEntries.isNotEmpty && cacheEntries.length < cacheTotal ? 1 : 0),
              itemBuilder:(ctx,i) {
                if (i >= cacheEntries.length) {
                  if (cacheLoading) return const Center(child:Padding(padding:EdgeInsets.all(16),child:CircularProgressIndicator()));
                  if (cacheEntries.isEmpty) return const Center(child:Padding(padding:EdgeInsets.all(24),child:Text('暂无匹配的翻译缓存')));
                  return TextButton(onPressed:() {cacheOffset += _pageSize; _loadCache();}, child:const Text('加载更多'));
                }
                final e=cacheEntries[i]; final mismatch=e.glossaryStale || _cacheMismatch(e);
                return Card(child:ListTile(
                  title: Text(e.source, maxLines:2, overflow:TextOverflow.ellipsis),
                  subtitle: Column(crossAxisAlignment:CrossAxisAlignment.start, children: [
                    Text(e.target, maxLines:3, overflow:TextOverflow.ellipsis),
                    Text('${e.sourceLanguage} → ${e.targetLanguage} · ${DateTime.fromMillisecondsSinceEpoch(e.updatedAt).toLocal()}',
                      style:Theme.of(context).textTheme.bodySmall),
                    if(e.isLocked) const Padding(padding:EdgeInsets.only(top:4), child:Chip(avatar:Icon(Icons.lock, size:14), label:Text('锁定译文'), visualDensity:VisualDensity.compact)),
                    if(mismatch) const Padding(padding:EdgeInsets.only(top:4), child:Chip(label:Text('与术语表不一致'), visualDensity:VisualDensity.compact)),
                  ]),
                  isThreeLine:true,
                  trailing:PopupMenuButton<String>(onSelected:(v) async {
                    if(v=='edit') await _editCache(e);
                    if(v=='delete') {await ref.read(translationMemoryRepositoryProvider).deleteEntry(e); await _loadCache(reset:true);}
                    if(v=='repair') {await _retranslateCacheEntry(e);}
                  }, itemBuilder:(_)=>[
                    const PopupMenuItem(value:'edit',child:Text('编辑译文')),
                    if(mismatch) const PopupMenuItem(value:'repair',child:Text('一键用新术语重翻')),
                    const PopupMenuItem(value:'delete',child:Text('删除')),
                  ]),
                ));
              },
            )),
          ]),
        ])),
      ]),
      floatingActionButton: _tabs.index == 0 ? FloatingActionButton.extended(
        onPressed:()=>_edit(), icon:const Icon(Icons.add), label:const Text('添加术语')) : null,
    );
  }
}

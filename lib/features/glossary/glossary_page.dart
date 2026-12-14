import 'dart:convert';
import 'dart:async';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/storage/glossary_repository.dart';
import '../../core/storage/storage_providers.dart';
import '../../core/storage/translation_memory_repository.dart';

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
  bool _builtInsEnsured = false;
  String category = '全部';
  int cacheTotal = 0;
  int cacheOffset = 0;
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
    if (reset) { cacheOffset = 0; cacheEntries = []; }
    setState(() => cacheLoading = true);
    try {
      final repo = ref.read(translationMemoryRepositoryProvider);
      final total = await repo.count(query: _cacheSearch.text);
      final rows = await repo.list(limit: _pageSize, offset: cacheOffset, query: _cacheSearch.text);
      if (mounted) setState(() {
        cacheTotal = total;
        cacheEntries = reset ? rows : [...cacheEntries, ...rows];
        cacheLoading = false;
      });
    } catch (e) {
      if (mounted) setState(() => cacheLoading = false);
      _snack('读取缓存失败：$e');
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
      if (term != null && term.target != target.text.trim()) {
        final affected = await ref.read(translationMemoryRepositoryProvider).countContainingSource(term.source);
        if (affected > 0 && mounted) {
          final clear = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
            title: const Text('清理相关翻译缓存？'),
            content: Text('有 $affected 条缓存的原文包含此术语。清除后，下次翻译会重新应用新术语。'),
            actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('保留')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('清除相关缓存'))],
          ));
          if (clear == true) {
            await ref.read(translationMemoryRepositoryProvider).deleteContainingSource(term.source);
            await _loadCache(reset: true);
          }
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

  bool _cacheMismatch(TranslationCacheEntry entry) {
    for (final term in terms) {
      if (!term.enabled || term.protect || term.lang == 'protect') continue;
      if (entry.source.toLowerCase().contains(term.source.toLowerCase()) &&
          !entry.target.toLowerCase().contains(term.target.toLowerCase())) return true;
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
          await _loadTerms();
          _snack('术语导入完成：写入 $count 条');
        }
      } catch (e) { _snack('术语导入失败：$e'); }
    }
    controller.dispose();
  }

  Future<void> _importCache({String? initialText}) async {
    final controller = TextEditingController(text: initialText ?? '');
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('导入翻译缓存'),
      content: SizedBox(width: double.maxFinite, child: TextField(controller: controller, minLines: 6, maxLines: 12,
        decoration: const InputDecoration(hintText: '粘贴缓存 JSON', border: OutlineInputBorder()))),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('预览'))],
    ));
    if (ok == true) {
      try {
        final repo = ref.read(translationMemoryRepositoryProvider);
        final preview = await repo.previewImport(controller.text);
        if (!mounted) return;
        final mode = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
          title: const Text('缓存导入预览'),
          content: Text('新增 ${preview.added} 条、更新 ${preview.updated} 条冲突、相同 ${preview.unchanged} 条。\n\n合并会保留本机冲突译文；覆盖会用导入文件更新冲突项。'),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx, 'cancel'), child: const Text('取消')),
            TextButton(onPressed: () => Navigator.pop(ctx, 'merge'), child: const Text('合并')),
            FilledButton(onPressed: () => Navigator.pop(ctx, 'replace'), child: const Text('覆盖'))],
        ));
        if (mode == 'merge' || mode == 'replace') {
          final changed = await repo.applyImport(preview, overwrite: mode == 'replace');
          await _loadCache(reset: true);
          _snack('缓存导入完成：变更 $changed 条');
        }
      } catch (e) { _snack('缓存导入失败：$e'); }
    }
    controller.dispose();
  }

  Future<void> _pickImport(bool cache) async {
    final result = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['json'], withData: true);
    if (result == null || result.files.single.bytes == null) return;
    final text = utf8.decode(result.files.single.bytes!);
    if (cache) { await _importCache(initialText: text); }
    else { await _importTerms(initialText: text); }
  }

  Future<void> _saveFile(String name, String content) async {
    try {
      final path = await FilePicker.platform.saveFile(fileName: name, bytes: Uint8List.fromList(utf8.encode(content)));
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
    final yes = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('清空全部翻译缓存？'),
      content: Text('将删除 $cacheTotal 条缓存记录，此操作不可撤销。'),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('清空'))],
    ));
    if (yes == true) { await ref.read(translationMemoryRepositoryProvider).clear(); await _loadCache(reset: true); }
  }

  @override
  Widget build(BuildContext context) {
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
                        if (v == 'delete') { await ref.read(glossaryRepositoryProvider).delete(t.id); await _loadTerms(); }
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
            Padding(padding: const EdgeInsets.symmetric(horizontal:16, vertical:8), child: Row(children: [
              Text('缓存共 $cacheTotal 条'),
              const Spacer(),
              TextButton.icon(onPressed:_clearCache, icon:const Icon(Icons.delete_sweep_outlined), label:const Text('清空缓存')),
            ])),
            Expanded(child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
              itemCount: cacheEntries.length + (cacheLoading ? 1 : 0) + (cacheEntries.isEmpty && !cacheLoading ? 1 : 0) + (cacheEntries.isNotEmpty && cacheEntries.length < cacheTotal ? 1 : 0),
              itemBuilder:(ctx,i) {
                if (i >= cacheEntries.length) {
                  if (cacheLoading) return const Center(child:Padding(padding:EdgeInsets.all(16),child:CircularProgressIndicator()));
                  if (cacheEntries.isEmpty) return const Center(child:Padding(padding:EdgeInsets.all(24),child:Text('暂无匹配的翻译缓存')));
                  return TextButton(onPressed:() {cacheOffset += _pageSize; _loadCache();}, child:const Text('加载更多'));
                }
                final e=cacheEntries[i]; final mismatch=_cacheMismatch(e);
                return Card(child:ListTile(
                  title: Text(e.source, maxLines:2, overflow:TextOverflow.ellipsis),
                  subtitle: Column(crossAxisAlignment:CrossAxisAlignment.start, children: [
                    Text(e.target, maxLines:3, overflow:TextOverflow.ellipsis),
                    Text('${e.sourceLanguage} → ${e.targetLanguage} · ${DateTime.fromMillisecondsSinceEpoch(e.updatedAt).toLocal()}',
                      style:Theme.of(context).textTheme.bodySmall),
                    if(mismatch) const Padding(padding:EdgeInsets.only(top:4), child:Chip(label:Text('与术语表不一致'), visualDensity:VisualDensity.compact)),
                  ]),
                  isThreeLine:true,
                  trailing:PopupMenuButton<String>(onSelected:(v) async {
                    if(v=='edit') await _editCache(e);
                    if(v=='delete') {await ref.read(translationMemoryRepositoryProvider).deleteEntry(e); await _loadCache(reset:true);}
                    if(v=='repair') {await ref.read(translationMemoryRepositoryProvider).deleteEntry(e); await _loadCache(reset:true); _snack('已移除旧缓存，下次翻译会重新应用术语表');}
                  }, itemBuilder:(_)=>[
                    const PopupMenuItem(value:'edit',child:Text('编辑译文')),
                    if(mismatch) const PopupMenuItem(value:'repair',child:Text('一键修复（清除旧缓存）')),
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

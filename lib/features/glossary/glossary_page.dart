import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/storage/glossary_repository.dart';
import '../../core/storage/storage_providers.dart';
import '../../core/storage/translation_memory_repository.dart';

class GlossaryPage extends ConsumerStatefulWidget {
  const GlossaryPage({super.key});
  @override
  ConsumerState<GlossaryPage> createState() => _GlossaryPageState();
}

class _GlossaryPageState extends ConsumerState<GlossaryPage> {
  List<GlossaryTerm> terms = [];
  bool loading = true;
  String? error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final repository = ref.read(glossaryRepositoryProvider);
      await repository.ensureBuiltInTerms();
      final result = await repository.load();
      if (mounted) setState(() { terms = result; loading = false; error = null; });
    } catch (e) {
      if (mounted) setState(() { loading = false; error = '读取术语表失败：$e'; });
    }
  }

  Future<void> _edit({GlossaryTerm? term}) async {
    final source = TextEditingController(text: term?.source ?? '');
    final target = TextEditingController(text: term?.target ?? '');
    final note = TextEditingController(text: term?.note ?? '');
    final category = TextEditingController(text: term?.category ?? '自定义');
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(term == null ? '添加术语' : '编辑术语'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: source, autofocus: true, decoration: const InputDecoration(labelText: '原文 / 术语')),
          const SizedBox(height: 10),
          TextField(controller: target, decoration: const InputDecoration(labelText: '固定译法')),
          const SizedBox(height: 10),
          TextField(controller: note, decoration: const InputDecoration(labelText: '备注（可选）')),
          const SizedBox(height: 10),
          TextField(controller: category, decoration: const InputDecoration(labelText: '分类')),
        ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('保存')),
        ],
      ),
    );
    if (approved == true) {
      if (source.text.trim().isEmpty || target.text.trim().isEmpty) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('原文和固定译法不能为空')));
      } else {
        await ref.read(glossaryRepositoryProvider).save(
          id: term?.id, source: source.text, target: target.text, note: note.text, category: category.text.trim().isEmpty ? '自定义' : category.text.trim(), lang: term?.lang ?? 'all', protect: term?.protect ?? false,
        );
        await _load();
      }
    }
    source.dispose();
    target.dispose();
    note.dispose();
    category.dispose();
  }

  Future<void> _export(bool csv) async {
    final repository = ref.read(glossaryRepositoryProvider);
    final content = csv ? await repository.exportCsv() : await repository.exportJson();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(csv ? '导出 CSV 术语表' : '导出 JSON 术语表'),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: SelectableText(content, style: const TextStyle(fontSize: 12)),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('关闭')),
          FilledButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: content));
              if (dialogContext.mounted) Navigator.pop(dialogContext);
              if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('术语表已复制到剪贴板')));
            },
            icon: const Icon(Icons.copy),
            label: const Text('复制全部内容'),
          ),
        ],
      ),
    );
  }

  Future<void> _exportText() async {
    final content = await ref.read(glossaryRepositoryProvider).exportText();
    await Clipboard.setData(ClipboardData(text: content));
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('TXT 术语表已复制（不含保护型占位符）')));
  }

  Future<void> _import(bool csv) async {
    final controller = TextEditingController();
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(csv ? '导入 CSV 术语表' : '导入 JSON 术语表'),
        content: SizedBox(
          width: double.maxFinite,
          child: TextField(
            controller: controller,
            minLines: 8,
            maxLines: 14,
            decoration: InputDecoration(
              hintText: csv
                  ? '粘贴 CSV 内容，支持 lang,source,target,category,note,protect'
                  : '粘贴 JSON 数组，支持 lang、source、target、category、note、protect',
              border: const OutlineInputBorder(),
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('导入并合并')),
        ],
      ),
    );
    if (approved == true) {
      try {
        final repository = ref.read(glossaryRepositoryProvider);
        final inserted = csv
            ? await repository.importCsv(controller.text)
            : await repository.importJson(controller.text);
        await _load();
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('导入完成：新增 $inserted 条，重复术语已更新译法')),
          );
        }
      } catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('导入失败：$e')));
      }
    }
    controller.dispose();
  }


  Future<void> _exportCache() async {
    final content = await ref.read(translationMemoryRepositoryProvider).exportJson();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('导出翻译缓存 JSON'),
        content: SizedBox(width: double.maxFinite, child: SingleChildScrollView(child: SelectableText(content))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('关闭')),
          FilledButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: content));
              if (dialogContext.mounted) Navigator.pop(dialogContext);
              if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('缓存已复制到剪贴板')));
            },
            icon: const Icon(Icons.copy), label: const Text('复制全部内容'),
          ),
        ],
      ),
    );
  }

  Future<void> _importCache() async {
    final controller = TextEditingController();
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('导入翻译缓存 JSON'),
        content: SizedBox(width: double.maxFinite, child: TextField(
          controller: controller, minLines: 8, maxLines: 14,
          decoration: const InputDecoration(hintText: '粘贴之前导出的缓存 JSON', border: OutlineInputBorder()),
        )),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('导入并去重')),
        ],
      ),
    );
    if (approved == true) {
      try {
        final count = await ref.read(translationMemoryRepositoryProvider).importJson(controller.text);
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('缓存导入完成：处理 $count 条；术语表仍拥有最高优先级。')));
      } catch (e) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('缓存导入失败：$e')));
      }
    }
    controller.dispose();
  }

  Future<void> _delete(GlossaryTerm term) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除术语？'),
        content: Text('确定删除「' + term.source + '」吗？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('删除')),
        ],
      ),
    );
    if (ok == true) {
      await ref.read(glossaryRepositoryProvider).delete(term.id);
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: ListView(padding: const EdgeInsets.all(20), children: [
      Row(children: [
        Expanded(child: Text('术语表', style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800))),
        PopupMenuButton<String>(
          tooltip: '导入 / 导出',
          onSelected: (value) {
            switch (value) {
              case 'export_json': _export(false);
              case 'export_csv': _export(true);
              case 'export_txt': _exportText();
              case 'import_json': _import(false);
              case 'import_csv': _import(true);
              case 'export_cache': _exportCache();
              case 'import_cache': _importCache();
            }
          },
          itemBuilder: (context) => const [
            PopupMenuItem(value: 'export_json', child: Text('复制 JSON')),
            PopupMenuItem(value: 'export_csv', child: Text('复制 CSV')),
            PopupMenuItem(value: 'export_txt', child: Text('复制 TXT（原文=译文）')),
            PopupMenuDivider(),
            PopupMenuItem(value: 'import_json', child: Text('粘贴导入 JSON')),
            PopupMenuItem(value: 'import_csv', child: Text('粘贴导入 CSV')),
            PopupMenuDivider(),
            PopupMenuItem(value: 'export_cache', child: Text('复制翻译缓存 JSON')),
            PopupMenuItem(value: 'import_cache', child: Text('粘贴导入翻译缓存')),
          ],
        ),
      ]),
      const SizedBox(height: 6),
      const Text('统一管理角色名、技能名、专有名词和固定译法。术语会在后续翻译任务中作为固定参考。'),
      const SizedBox(height: 18),
      if (loading) const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator())),
      if (error != null) ListTile(leading: const Icon(Icons.error_outline), title: Text(error!)),
      if (!loading && error == null && terms.isEmpty)
        const Card(child: ListTile(
          leading: Icon(Icons.library_add_outlined),
          title: Text('还没有术语'),
          subtitle: Text('点击右下角按钮添加第一条术语。'),
        )),
      ...terms.map((term) => Card(child: ListTile(
        title: Text(term.source, style: const TextStyle(fontWeight: FontWeight.w700)),
        leading: Chip(label: Text('${term.lang} · ${term.category}${term.protect ? ' · 保护' : ''}', style: const TextStyle(fontSize: 10))),
        subtitle: Text(term.target + (term.note?.isNotEmpty == true ? '\n' + term.note! : '')),
        isThreeLine: term.note?.isNotEmpty == true,
        trailing: Wrap(spacing: 0, children: [
          IconButton(tooltip: '编辑', onPressed: () => _edit(term: term), icon: const Icon(Icons.edit_outlined)),
          IconButton(tooltip: '删除', onPressed: () => _delete(term), icon: const Icon(Icons.delete_outline)),
        ]),
      ))),
    ]),
    floatingActionButton: FloatingActionButton.extended(
      onPressed: () => _edit(),
      icon: const Icon(Icons.add),
      label: const Text('添加术语'),
    ),
  );
}

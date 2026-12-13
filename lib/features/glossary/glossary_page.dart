import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/storage/glossary_repository.dart';
import '../../core/storage/storage_providers.dart';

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
      final result = await ref.read(glossaryRepositoryProvider).load();
      if (mounted) setState(() { terms = result; loading = false; error = null; });
    } catch (e) {
      if (mounted) setState(() { loading = false; error = '读取术语表失败：$e'; });
    }
  }

  Future<void> _edit({GlossaryTerm? term}) async {
    final source = TextEditingController(text: term?.source ?? '');
    final target = TextEditingController(text: term?.target ?? '');
    final note = TextEditingController(text: term?.note ?? '');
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
          id: term?.id, source: source.text, target: target.text, note: note.text,
        );
        await _load();
      }
    }
    source.dispose();
    target.dispose();
    note.dispose();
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
      Text('术语表', style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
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

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/models/entry.dart';
import '../../core/storage/saf_game_project_service.dart';
import 'project_providers.dart';
import 'project_session.dart';
import '../../core/storage/storage_providers.dart';

class ProjectsPage extends ConsumerStatefulWidget {
  const ProjectsPage({super.key});
  @override ConsumerState<ProjectsPage> createState() => _ProjectsPageState();
}

class _ProjectsPageState extends ConsumerState<ProjectsPage> {
  GameProjectWorkspace? project;
  List<TranslationEntry> entries = [];
  bool busy = false;
  String? message;
  ProjectImportProgress? importProgress;

  @override
  void initState() {
    super.initState();
    unawaited(Future.microtask(() async {
      try {
        final restored = await ref.read(safGameProjectServiceProvider).restoreLastProject();
        if (mounted && restored != null) {
          final repo = ref.read(entryRepositoryProvider);
          final savedEntries = await repo.loadEntries(repo.projectIdFor(restored.rootUri));
          if (!mounted) return;
          setState(() { project = restored; entries = savedEntries; message = '已恢复上次项目与 ${savedEntries.length} 条文本记录'; });
          ref.read(projectSessionProvider.notifier).setProject(restored);
          ref.read(projectSessionProvider.notifier).setEntries(savedEntries);
        }
      } catch (_) { /* An expired SAF grant is handled by asking the user to reselect. */ }
    }));
  }


  Future<void> _chooseFolder() async {
    setState(() {
      busy = true;
      message = null;
      importProgress = const ProjectImportProgress(
        stage: ProjectImportStage.selecting, completed: 0, total: 0,
      );
    });
    try {
      final result = await ref.read(safGameProjectServiceProvider).pickAndImport(
        onProgress: (progress) {
          if (mounted) setState(() => importProgress = progress);
        },
      );
      if (!mounted) return;
      setState(() {
        project = result;
        entries = [];
        message = result == null ? '已取消选择' : '已读取 ${result.fileCount} 个候选文本文件';
        if (result == null) importProgress = null;
      });
      ref.read(projectSessionProvider.notifier).setProject(result);
    } catch (error) {
      if (mounted) setState(() {
        importProgress = ProjectImportProgress(
          stage: ProjectImportStage.failed,
          completed: importProgress?.completed ?? 0,
          total: importProgress?.total ?? 0,
          currentFile: importProgress?.currentFile,
        );
        message = '导入失败：$error';
      });
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _removeProject() async {
    final current = project;
    if (current == null || busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('移除这个游戏项目？'),
        content: Text('将从应用中移除「${current.name}」的项目记录、已提取文本和本地工作副本。不会删除原游戏目录，也不会修改游戏文件。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
          FilledButton.tonal(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('确认移除')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() { busy = true; message = null; });
    try {
      final repo = ref.read(entryRepositoryProvider);
      await repo.deleteProject(repo.projectIdFor(current.rootUri));
      await ref.read(safGameProjectServiceProvider).removeProject(current);
      if (!mounted) return;
      setState(() {
        project = null;
        entries = [];
        importProgress = null;
        message = '项目已从应用中移除，原游戏文件未更改。';
      });
      ref.read(projectSessionProvider.notifier).setProject(null);
    } catch (error) {
      if (mounted) setState(() => message = '移除失败：$error');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _extract() async {
    final current = project;
    if (current == null) return;
    setState(() { busy = true; message = null; importProgress = null; });
    try {
      final found = await ref.read(safGameProjectServiceProvider).extract(current);
      if (!mounted) return;
      setState(() {
        entries = found;
        message = found.isEmpty && current.engineId == 'xunity'
            ? '已识别 Unity 游戏，但没有找到 XUnity 翻译缓存。请先安装/运行 XUnity.AutoTranslator，或检查 BepInEx/Translation、AutoTranslator/Translation 目录。Unity 原生资源解析尚未启用。'
            : '文本提取完成：${found.length} 条';
      });
      ref.read(projectSessionProvider.notifier).setEntries(found);
        final projectId = ref.read(entryRepositoryProvider).projectIdFor(current.rootUri);
        await ref.read(entryRepositoryProvider).replaceEntries(projectId, found);
    } catch (error) {
      if (mounted) setState(() => message = '提取失败：$error');
    } finally { if (mounted) setState(() => busy = false); }
  }


  Widget _buildImportProgress(BuildContext context) {
    final progress = importProgress!;
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(progress.title, style: const TextStyle(fontWeight: FontWeight.w600))),
              if (progress.stage == ProjectImportStage.copying || progress.stage == ProjectImportStage.complete)
                Text('${progress.completed} / ${progress.total}', style: Theme.of(context).textTheme.labelMedium),
            ],
          ),
          const SizedBox(height: 8),
          LinearProgressIndicator(value: progress.value, minHeight: 6),
          const SizedBox(height: 6),
          Text(progress.detail, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => CustomScrollView(slivers: [
    SliverPadding(padding: const EdgeInsets.fromLTRB(20, 20, 20, 12), sliver: SliverToBoxAdapter(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('GameTranslator AI', style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
      const SizedBox(height: 6), Text('手机端游戏本地化工作台', style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
      const SizedBox(height: 22),
      Card(child: Padding(padding: const EdgeInsets.all(18), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [const Icon(Icons.add_to_drive_outlined), const SizedBox(width: 10), Text('导入游戏项目', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700))]),
        const SizedBox(height: 8), const Text('通过 Android SAF 授权游戏目录，授权可复用。注意：部分 Android 版本禁止选择 Android/data 和 Android/obb。'),
        const SizedBox(height: 16), SizedBox(width: double.infinity, child: FilledButton.icon(onPressed: busy ? null : _chooseFolder, icon: const Icon(Icons.folder_open), label: Text(busy ? '正在读取游戏文件…' : '选择游戏文件夹'))),
        if (importProgress != null) _buildImportProgress(context),
        if (project != null) ...[
          const Divider(height: 24),
          Text(project!.name, style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 4), Text('引擎：${project!.engineName}'),
          Text('候选文件：${project!.fileCount} 个', style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 12),
          SizedBox(width: double.infinity, child: OutlinedButton.icon(onPressed: busy ? null : _extract, icon: const Icon(Icons.text_snippet_outlined), label: const Text('提取游戏文本'))),
          const SizedBox(height: 8),
          SizedBox(width: double.infinity, child: TextButton.icon(onPressed: busy ? null : _removeProject, icon: const Icon(Icons.delete_outline, color: Colors.red), label: const Text('移除这个游戏项目', style: TextStyle(color: Colors.red)))),
          if (entries.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text('已提取 ${entries.length} 条文本', style: TextStyle(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.w600))),
        ],
        if (message != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(message!, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: message!.contains('失败') || message!.contains('未识别') ? Theme.of(context).colorScheme.error : Theme.of(context).colorScheme.onSurfaceVariant))),
      ]))),
      const SizedBox(height: 18), Text('支持的游戏引擎', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
    ]))),
    SliverPadding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 24), sliver: SliverList(delegate: SliverChildListDelegate([
      const _EngineCard(icon: Icons.account_tree_outlined, name: 'RPG Maker MV / MZ', detail: '地图事件、数据库、系统文本', tag: '第一优先'),
      const _EngineCard(icon: Icons.article_outlined, name: 'Ren\'Py', detail: '官方 tl 翻译文件导入与写回', tag: '第二优先'),
      const _EngineCard(icon: Icons.videogame_asset_outlined, name: 'Unity · XUnity', detail: '识别 UnityCrashHandler64.exe / UnityPlayer.dll / GameAssembly.dll；支持多种 XUnity 翻译目录', tag: '第三优先'),
      const SizedBox(height: 10),
      const Card(child: ListTile(leading: Icon(Icons.shield_outlined), title: Text('安全写回'), subtitle: Text('写回时先将原始文件备份到同一游戏目录，再替换译文文件。'))),
    ]))),
  ]);
}

class _EngineCard extends StatelessWidget {
  const _EngineCard({required this.icon, required this.name, required this.detail, required this.tag});
  final IconData icon; final String name; final String detail; final String tag;
  @override Widget build(BuildContext context) => Card(child: ListTile(leading: CircleAvatar(child: Icon(icon)), title: Text(name, style: const TextStyle(fontWeight: FontWeight.w600)), subtitle: Text(detail), trailing: Text(tag, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: Theme.of(context).colorScheme.primary))));
}

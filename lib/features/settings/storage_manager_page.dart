import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/storage/storage_manager_service.dart';
import '../projects/project_session.dart';

class StorageManagerPage extends ConsumerStatefulWidget {
  const StorageManagerPage({super.key});

  @override
  ConsumerState<StorageManagerPage> createState() => _StorageManagerPageState();
}

class _StorageManagerPageState extends ConsumerState<StorageManagerPage> {
  final _service = StorageManagerService();
  StorageOverview? _overview;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<ProjectSession>(projectSessionProvider, (previous, next) {
      if (previous?.project?.localPath != next.project?.localPath) _refresh();
    });
    final overview = _overview;
    return Scaffold(
      appBar: AppBar(
        title: const Text('存储空间管理'),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: _loading ? null : _refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('应用工作文件占用', style: TextStyle(fontSize: 14)),
                    const SizedBox(height: 8),
                    Text(
                      overview == null ? '正在扫描…' : StorageManagerService.formatBytes(overview.totalBytes),
                      style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(child: _summary('工作目录', overview == null ? '—' : StorageManagerService.formatBytes(overview.workspaceBytes), Icons.folder_copy_outlined)),
                        Expanded(child: _summary('临时文件', overview == null ? '—' : StorageManagerService.formatBytes(overview.temporaryBytes), Icons.cleaning_services_outlined)),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      overview == null ? '正在读取应用私有目录' : '共 ${overview.totalFiles} 个文件 · ${overview.items.length} 个目录 · 数据库 ${StorageManagerService.formatBytes(overview.databaseBytes)}',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            if (overview != null && overview.databaseFiles.isNotEmpty)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text('项目数据库', style: TextStyle(fontWeight: FontWeight.w700)),
                    const SizedBox(height: 6),
                    for (final file in overview.databaseFiles)
                      Row(children: [
                        Expanded(child: Text(file.name, style: Theme.of(context).textTheme.bodySmall)),
                        Text(StorageManagerService.formatBytes(file.bytes), style: Theme.of(context).textTheme.bodySmall),
                      ]),
                    const SizedBox(height: 6),
                    const Text('数据库包含项目文本、术语表、翻译缓存和任务记录。请通过应用内对应页面清理，不要直接删除数据库文件。', style: TextStyle(fontSize: 12)),
                  ]),
                ),
              ),
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('APK 提取为什么会占空间？', style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 8),
                    const Text('Ren’Py APK 工作目录通常同时保存一份 source.apk 和提取出的 .rpy / .rpyc / .rpa 文件。重建时还会生成未签名 APK、已签名 APK，因此可能出现原 APK + 提取资源 + 两份重建包同时存在的情况。'),
                    const SizedBox(height: 8),
                    Text('这里统计的是应用自己的工作目录、APK 检查临时目录，以及项目数据库（含缓存、术语和项目记录），不是手机全部储存空间。数据库不会在此直接删除；如需清理翻译缓存，请到「术语表 → 缓存」。原始游戏目录不会被扫描或删除。', style: Theme.of(context).textTheme.bodySmall),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(child: Text('占用明细', style: Theme.of(context).textTheme.titleLarge)),
                TextButton.icon(
                  onPressed: _loading ? null : _cleanTempScans,
                  icon: const Icon(Icons.cleaning_services_outlined),
                  label: const Text('清理过期扫描'),
                ),
              ],
            ),
            if (_loading && overview == null)
              const Padding(padding: EdgeInsets.all(28), child: Center(child: CircularProgressIndicator())),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.all(12),
                child: Text('扫描失败：$_error', style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
            if (!_loading && overview != null && overview.items.isEmpty)
              const Card(child: Padding(padding: EdgeInsets.all(20), child: Text('没有发现可管理的工作目录。'))),
            if (overview != null)
              for (final item in overview.items) _itemCard(item),
            const SizedBox(height: 16),
            Text('安全提示：当前正在使用的项目会被保护，不能在这里删除。删除某个 APK 工作目录会同时删除其中的 APK 副本、提取资源和重建产物；请先导出或备份需要保留的文件。', style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
      ),
    );
  }

  Widget _summary(String label, String value, IconData icon) => Row(
    children: [
      Icon(icon, size: 19, color: Theme.of(context).colorScheme.primary),
      const SizedBox(width: 7),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: Theme.of(context).textTheme.bodySmall),
        Text(value, style: const TextStyle(fontWeight: FontWeight.w600)),
      ])),
    ],
  );

  Widget _itemCard(StorageItem item) {
    final title = switch (item.kind) {
      StorageItemKind.renpyApkWorkspace => 'Ren’Py APK 工作目录',
      StorageItemKind.projectWorkspace => '游戏项目工作目录',
      StorageItemKind.temporaryApkScan => 'APK 检查临时文件',
      StorageItemKind.otherTemporary => '其他临时目录',
    };
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        leading: Icon(
          item.kind == StorageItemKind.renpyApkWorkspace ? Icons.android_outlined :
          item.kind == StorageItemKind.temporaryApkScan ? Icons.hourglass_empty : Icons.folder_outlined,
        ),
        title: Text(title),
        subtitle: Text('${item.sizeLabel} · ${item.fileCount} 个文件${item.isActive ? ' · 当前使用中' : ''}'),
        trailing: item.isActive
            ? const Tooltip(message: '当前项目受保护', child: Icon(Icons.lock_outline))
            : IconButton(
                tooltip: '删除此工作目录',
                onPressed: () => _deleteItem(item),
                icon: const Icon(Icons.delete_outline),
              ),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        children: [
          Align(alignment: Alignment.centerLeft, child: Text('目录：${item.name}', style: Theme.of(context).textTheme.bodySmall)),
          const SizedBox(height: 8),
          if (item.largestFiles.isEmpty)
            const Align(alignment: Alignment.centerLeft, child: Text('目录为空'))
          else ...[
            const Align(alignment: Alignment.centerLeft, child: Text('最大文件（前 8 项）')),
            const SizedBox(height: 4),
            for (final file in item.largestFiles)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: [
                    Expanded(child: Text(file.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall)),
                    const SizedBox(width: 8),
                    Text(StorageManagerService.formatBytes(file.bytes), style: Theme.of(context).textTheme.bodySmall),
                  ],
                ),
              ),
          ],
          if (item.kind == StorageItemKind.renpyApkWorkspace && !item.isActive) ...[
            const SizedBox(height: 12),
            const Divider(),
            Align(alignment: Alignment.centerLeft, child: Text('可单独清理，保留其他提取资源')),
            const SizedBox(height: 6),
            if (item.sourceApkBytes > 0)
              SizedBox(width: double.infinity, child: OutlinedButton.icon(
                onPressed: () => _cleanupRenpyPart(item, sourceApk: true),
                icon: const Icon(Icons.delete_outline),
                label: Text('删除 APK 原件副本（${StorageManagerService.formatBytes(item.sourceApkBytes)}）'),
              )),
            if (item.rebuildBytes > 0)
              SizedBox(width: double.infinity, child: OutlinedButton.icon(
                onPressed: () => _cleanupRenpyPart(item, sourceApk: false),
                icon: const Icon(Icons.delete_sweep_outlined),
                label: Text('删除重建产物（${StorageManagerService.formatBytes(item.rebuildBytes)}）'),
              )),
          ],
          if (item.isActive) ...[
            const SizedBox(height: 8),
            const Align(alignment: Alignment.centerLeft, child: Text('这是当前打开的游戏项目。请先切换项目或关闭当前项目，再进行清理。')),
          ],
        ],
      ),
    );
  }

  Future<void> _refresh() async {
    if (!mounted) return;
    setState(() { _loading = true; _error = null; });
    try {
      final activePath = ref.read(projectSessionProvider).project?.localPath;
      final result = await _service.scan(activeWorkspacePath: activePath);
      if (mounted) setState(() => _overview = result);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _deleteItem(StorageItem item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除这个工作目录？'),
        content: Text('将删除「${item.name}」中的全部文件，预计释放 ${item.sizeLabel}（${item.fileCount} 个文件）。此操作不可撤销。不会删除手机原始游戏目录，但会删除应用保存的 APK 副本、提取资源或重建 APK。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('确认删除')),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      final freed = await _service.deleteItem(item);
      await _refresh();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('已清理，释放约 ${StorageManagerService.formatBytes(freed)}')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('清理失败：$e')));
    }
  }

  Future<void> _cleanupRenpyPart(StorageItem item, {required bool sourceApk}) async {
    final bytes = sourceApk ? item.sourceApkBytes : item.rebuildBytes;
    final title = sourceApk ? '删除 APK 原件副本？' : '删除重建产物？';
    final message = sourceApk
        ? '将删除应用内部保存的 source.apk（约 ${StorageManagerService.formatBytes(bytes)}），保留已提取的脚本和资源。删除后无法再次基于这份 APK 重建，除非重新导入原 APK。'
        : '将删除 rebuilt 目录中的未签名和已签名 APK（约 ${StorageManagerService.formatBytes(bytes)}），保留 source.apk 和提取资源，之后仍可重新构建。';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('确认删除')),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      final freed = sourceApk
          ? await _service.deleteRenpySourceApk(item)
          : await _service.deleteRenpyBuildOutputs(item);
      await _refresh();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('已释放 ${StorageManagerService.formatBytes(freed)}')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('清理失败：$e')));
    }
  }

  Future<void> _cleanTempScans() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清理 APK 检查残留？'),
        content: const Text('只会删除超过 24 小时的 apk_scan_ 检查临时文件夹，不会删除正在使用的检查任务或已导入的 APK 工作目录。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('清理')),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      final freed = await _service.cleanTemporaryApkScans();
      await _refresh();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('临时文件清理完成，释放约 ${StorageManagerService.formatBytes(freed)}')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('清理失败：$e')));
    }
  }
}

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

enum StorageItemKind { projectWorkspace, renpyApkWorkspace, temporaryApkScan, otherTemporary }

class StorageFileEntry {
  const StorageFileEntry({required this.name, required this.path, required this.bytes});
  final String name;
  final String path;
  final int bytes;
}

class StorageItem {
  const StorageItem({
    required this.id,
    required this.name,
    required this.path,
    required this.kind,
    required this.bytes,
    required this.fileCount,
    required this.lastModified,
    required this.isActive,
    required this.largestFiles,
    required this.sourceApkBytes,
    required this.rebuildBytes,
  });
  final String id;
  final String name;
  final String path;
  final StorageItemKind kind;
  final int bytes;
  final int fileCount;
  final DateTime? lastModified;
  final bool isActive;
  final List<StorageFileEntry> largestFiles;
  final int sourceApkBytes;
  final int rebuildBytes;
  String get sizeLabel => StorageManagerService.formatBytes(bytes);
}

class StorageOverview {
  const StorageOverview({required this.items, required this.totalBytes, required this.totalFiles, required this.databaseBytes, required this.databaseFiles});
  final List<StorageItem> items;
  final int totalBytes;
  final int totalFiles;
  final int databaseBytes;
  final List<StorageFileEntry> databaseFiles;
  int get temporaryBytes => items.where((e) => e.kind == StorageItemKind.temporaryApkScan || e.kind == StorageItemKind.otherTemporary).fold(0, (n, e) => n + e.bytes);
  int get workspaceBytes => items.where((e) => e.kind == StorageItemKind.projectWorkspace || e.kind == StorageItemKind.renpyApkWorkspace).fold(0, (n, e) => n + e.bytes);
}

/// Scans only directories owned by GameTranslator AI. It never traverses or
/// deletes the original game folder selected through Android's SAF picker.
class StorageManagerService {
  Future<StorageOverview> scan({String? activeWorkspacePath}) async {
    final docs = await getApplicationDocumentsDirectory();
    final temp = await getTemporaryDirectory();
    final roots = <({Directory directory, bool temporary})>[
      (directory: Directory(p.join(docs.path, 'game_translator')), temporary: false),
      (directory: Directory(p.join(temp.path, 'game_translator')), temporary: true),
    ];
    final items = <StorageItem>[];
    for (final root in roots) {
      if (!await root.directory.exists()) continue;
      await for (final entity in root.directory.list(followLinks: false)) {
        if (entity is! Directory) continue;
        final path = p.normalize(entity.absolute.path);
        final active = activeWorkspacePath != null &&
            path == p.normalize(Directory(activeWorkspacePath).absolute.path);
        final stats = await _measure(entity);
        final name = p.basename(path);
        final isApk = name.startsWith('renpy_apk_');
        final isScan = name.startsWith('apk_scan_');
        final kind = root.temporary
            ? (isScan ? StorageItemKind.temporaryApkScan : StorageItemKind.otherTemporary)
            : (isApk ? StorageItemKind.renpyApkWorkspace : StorageItemKind.projectWorkspace);
        items.add(StorageItem(
          id: path,
          name: name,
          path: path,
          kind: kind,
          bytes: stats.bytes,
          fileCount: stats.files.length,
          lastModified: stats.lastModified,
          isActive: active,
          largestFiles: (stats.files..sort((a, b) => b.bytes.compareTo(a.bytes))).take(8).toList(),
          sourceApkBytes: stats.files.where((f) => p.basename(f.name).toLowerCase() == 'source.apk').fold(0, (n, f) => n + f.bytes),
          rebuildBytes: stats.files.where((f) => f.name.split(p.separator).first.toLowerCase() == 'rebuilt').fold(0, (n, f) => n + f.bytes),
        ));
      }
    }
    final databaseFiles = <StorageFileEntry>[];
    for (final name in ['game_translator.sqlite', 'game_translator.sqlite-wal', 'game_translator.sqlite-shm']) {
      final file = File(p.join(docs.path, name));
      if (await file.exists()) {
        final size = await file.length();
        databaseFiles.add(StorageFileEntry(name: name, path: file.path, bytes: size));
      }
    }
    final databaseBytes = databaseFiles.fold(0, (n, e) => n + e.bytes);
    items.sort((a, b) => b.bytes.compareTo(a.bytes));
    return StorageOverview(
      items: items,
      databaseBytes: databaseBytes,
      databaseFiles: databaseFiles,
      totalBytes: items.fold(databaseBytes, (n, e) => n + e.bytes),
      totalFiles: items.fold(databaseFiles.length, (n, e) => n + e.fileCount),
    );
  }

  Future<({int bytes, List<StorageFileEntry> files, DateTime? lastModified})> _measure(Directory root) async {
    var bytes = 0;
    DateTime? latest;
    final files = <StorageFileEntry>[];
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      try {
        final stat = await entity.stat();
        bytes += stat.size;
        if (latest == null || stat.modified.isAfter(latest)) latest = stat.modified;
        files.add(StorageFileEntry(name: p.relative(entity.path, from: root.path), path: entity.path, bytes: stat.size));
      } on FileSystemException {
        // A file may disappear while the user is cleaning up another item.
      }
    }
    return (bytes: bytes, files: files, lastModified: latest);
  }

  Future<int> deleteItem(StorageItem item) async {
    if (item.isActive) throw StateError('当前正在使用的项目不能从存储管理中删除。');
    final docs = await getApplicationDocumentsDirectory();
    final temp = await getTemporaryDirectory();
    final allowedRoots = [
      p.normalize(p.join(docs.path, 'game_translator')),
      p.normalize(p.join(temp.path, 'game_translator')),
    ];
    final path = p.normalize(Directory(item.path).absolute.path);
    final allowed = allowedRoots.any((root) => p.isWithin(root, path));
    if (!allowed) throw StateError('拒绝删除应用管理目录之外的文件。');
    final dir = Directory(path);
    if (!await dir.exists()) return 0;
    final bytes = item.bytes;
    await dir.delete(recursive: true);
    return bytes;
  }

  Future<int> deleteRenpySourceApk(StorageItem item) async {
    final file = await _validatedRenpyFile(item, 'source.apk');
    if (!await file.exists()) return 0;
    final bytes = await file.length();
    await file.delete();
    return bytes;
  }

  Future<int> deleteRenpyBuildOutputs(StorageItem item) async {
    final root = await _validatedRenpyFile(item, 'rebuilt');
    final directory = Directory(root.path);
    if (!await directory.exists()) return 0;
    final stats = await _measure(directory);
    await directory.delete(recursive: true);
    return stats.bytes;
  }

  Future<File> _validatedRenpyFile(StorageItem item, String child) async {
    if (item.kind != StorageItemKind.renpyApkWorkspace || item.isActive) {
      throw StateError('仅允许清理非活动的 Ren’Py APK 工作目录。');
    }
    final docs = await getApplicationDocumentsDirectory();
    final root = p.normalize(p.join(docs.path, 'game_translator'));
    final workspace = p.normalize(Directory(item.path).absolute.path);
    if (!p.isWithin(root, workspace)) throw StateError('工作目录不在应用管理范围内。');
    final target = p.normalize(p.join(workspace, child));
    if (!p.isWithin(workspace, target)) throw StateError('拒绝访问工作目录之外的文件。');
    return File(target);
  }

  Future<int> cleanTemporaryApkScans() async {
    final temp = await getTemporaryDirectory();
    final root = Directory(p.join(temp.path, 'game_translator'));
    if (!await root.exists()) return 0;
    var freed = 0;
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory || !p.basename(entity.path).startsWith('apk_scan_')) continue;
      final stat = await _measure(entity);
      final modified = stat.lastModified;
      if (modified == null || DateTime.now().difference(modified) < const Duration(hours: 24)) continue;
      freed += stat.bytes;
      await entity.delete(recursive: true);
    }
    return freed;
  }

  static String formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}

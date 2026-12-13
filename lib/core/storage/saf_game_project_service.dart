import 'dart:io';
import 'dart:typed_data';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:saf/saf.dart';
import '../../engines/engine_adapter.dart';
import '../../engines/rpgmaker/rpgmaker_adapter.dart';
import '../../engines/renpy/renpy_adapter.dart';
import '../../engines/xunity/xunity_adapter.dart';
import '../models/entry.dart';

class GameProjectWorkspace {
  const GameProjectWorkspace({
    required this.name,
    required this.rootUri,
    required this.localPath,
    required this.engineId,
    required this.engineName,
    required this.fileCount,
  });
  final String name;
  final String rootUri;
  final String localPath;
  final String engineId;
  final String engineName;
  final int fileCount;
}

/// Imports only engine text/data files into app-private storage. Game files are
/// never modified during extraction or translation; write-back is a separate
/// explicit operation with a SAF-side backup for every changed source file.
class SafGameProjectService {
  SafGameProjectService({Saf? saf}) : _saf = saf ?? Saf();
  final Saf _saf;
  final List<EngineAdapter> _adapters = [RpgMakerAdapter(), RenpyAdapter(), XUnityAdapter()];

  Future<GameProjectWorkspace?> restoreLastProject() async {
    final prefs = await SharedPreferences.getInstance();
    final values = prefs.getStringList('last_project_v1');
    if (values == null || values.length != 6) return null;
    final localDir = Directory(values[2]);
    if (!await localDir.exists() || await _saf.stat(values[1]) == null) return null;
    return GameProjectWorkspace(name: values[0], rootUri: values[1], localPath: values[2],
      engineId: values[3], engineName: values[4], fileCount: int.tryParse(values[5]) ?? 0);
  }

  Future<void> _saveProject(GameProjectWorkspace project) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('last_project_v1', [project.name, project.rootUri, project.localPath, project.engineId, project.engineName, project.fileCount.toString()]);
  }

  Future<GameProjectWorkspace?> pickAndImport() async {
    final root = await _saf.pickDirectory(writePermission: true, persistablePermission: true);
    if (root == null) return null;
    final temp = await getApplicationDocumentsDirectory();
    final safeName = root.name.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final workspace = Directory(p.join(temp.path, 'game_translator', '${safeName}_${DateTime.now().millisecondsSinceEpoch}'));
    await workspace.create(recursive: true);
    var copied = 0;
    await for (final item in _saf.walk(root.uri)) {
      if (item.file.isDir || !_isEngineFile(item.relativePath)) continue;
      final relative = p.normalize(item.relativePath);
      if (p.isAbsolute(relative) || relative == '..' || relative.startsWith('..${p.separator}')) continue;
      final destination = File(p.join(workspace.path, relative));
      await destination.parent.create(recursive: true);
      final sink = destination.openWrite();
      try {
        await for (final chunk in await _saf.readFileStream(item.file.uri)) { sink.add(chunk); }
        await sink.flush();
      } finally {
        await sink.close();
      }
      copied++;
    }
    for (final adapter in _adapters) {
      if (await adapter.detect(workspace.path)) {
        final project = GameProjectWorkspace(name: root.name, rootUri: root.uri, localPath: workspace.path,
          engineId: adapter.id, engineName: adapter.displayName, fileCount: copied);
        await _saveProject(project);
        return project;
      }
    }
    await workspace.delete(recursive: true);
    throw const FormatException('未识别到支持的游戏目录。请确认选择的是游戏根目录，且包含 RPG Maker data、Ren\'Py game/tl 或 BepInEx/Translation。');
  }

  bool _isEngineFile(String relativePath) {
    final path = relativePath.replaceAll('\\', '/');
    final name = p.basename(path);
    if (path.endsWith('.json') &&
        (path.contains('/data/') || path.startsWith('data/') || path.contains('/www/data/'))) return true;
    if (path.endsWith('.rpy') && (path.startsWith('game/tl/') || path.startsWith('game/'))) return true;
    if (path.endsWith('.txt') &&
        (path.contains('BepInEx/Translation/') || path.contains('BepInEx/config/Translation/')) &&
        !const {'_Substitutions.txt', '_Preprocessors.txt'}.contains(name)) return true;
    return false;
  }

  EngineAdapter adapterFor(GameProjectWorkspace project) => _adapters.firstWhere((a) => a.id == project.engineId);

  Future<List<TranslationEntry>> extract(GameProjectWorkspace project) => adapterFor(project).extract(project.localPath);

  Future<void> writeBack(GameProjectWorkspace project, List<TranslationEntry> entries) async {
    final changedFiles = entries.where((e) => e.target?.isNotEmpty == true).map((e) => e.file).toSet();
    if (changedFiles.isEmpty) return;
    await adapterFor(project).apply(project.localPath, entries, createBackup: false);

    final pending = <({String parentUri, String fileName, String mime, Uint8List bytes, Uint8List original, String backupName})>[];
    for (final relativePath in changedFiles) {
      final localFile = File(p.join(project.localPath, relativePath));
      if (!await localFile.exists()) throw FileSystemException('本地待写回文件不存在', relativePath);
      final relative = relativePath.replaceAll('\\', '/');
      final segments = relative.split('/');
      final fileName = segments.removeLast();
      final parent = segments.isEmpty ? null : await _saf.mkdirp(project.rootUri, segments);
      final parentUri = parent?.uri ?? project.rootUri;
      final existing = await _saf.child(parentUri, [fileName]);
      if (existing == null) throw FileSystemException('原游戏文件已不存在，拒绝无备份写入', relative);
      final originalBytes = await _saf.readFileBytes(existing.uri);
      final backupName = '$fileName.game-translator-${DateTime.now().microsecondsSinceEpoch}.bak';
      pending.add((parentUri: parentUri, fileName: fileName, mime: _mimeFor(fileName),
        bytes: await localFile.readAsBytes(), original: originalBytes, backupName: backupName));
    }

    // Phase 1: create every backup. No game file is replaced until all backups exist.
    for (final item in pending) {
      await _saf.writeFileBytes(item.parentUri, item.backupName, 'application/octet-stream', item.original);
    }
    // Phase 2: write translated files. If a later write fails, every original is backed up.
    for (final item in pending) {
      await _saf.writeFileBytes(item.parentUri, item.fileName, item.mime, item.bytes, overwrite: true);
    }
  }

  String _mimeFor(String name) {
    if (name.endsWith('.json')) return 'application/json';
    if (name.endsWith('.rpy') || name.endsWith('.txt')) return 'text/plain';
    return 'application/octet-stream';
  }
}

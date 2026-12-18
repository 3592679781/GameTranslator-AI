import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:saf/saf.dart';
import 'package:flutter/services.dart';
import '../../engines/engine_adapter.dart';
import '../../engines/rpgmaker/rpgmaker_adapter.dart';
import '../../engines/rpgmaker/rpg_maker_marshal_adapter.dart';
import '../../engines/renpy/renpy_adapter.dart';
import '../../engines/renpy/renpy_apk_inspector.dart';
import '../../engines/renpy/renpy_apk_extractor.dart';
import '../../engines/renpy/renpy_rpa_extractor.dart';
import '../../engines/renpy/renpy_apk_rebuilder.dart';
import '../../engines/xunity/xunity_adapter.dart';
import '../../engines/structured/po_csv_adapter.dart';
import '../../engines/kag/kag_adapter.dart';
import '../../engines/saki/saki_adapter.dart';
import '../../engines/wolfrpg/wolf_rpg_adapter.dart';
import '../../engines/wolfrpg/wolf_writeback_gate.dart';
import '../models/entry.dart';
import 'wolf_unpack_service.dart';


enum ProjectImportStage { selecting, scanning, copying, detecting, complete, failed }

class ProjectImportProgress {
  const ProjectImportProgress({
    required this.stage,
    required this.completed,
    required this.total,
    this.currentFile,
  });

  final ProjectImportStage stage;
  final int completed;
  final int total;
  final String? currentFile;

  double? get value {
    switch (stage) {
      case ProjectImportStage.selecting:
      case ProjectImportStage.scanning:
      case ProjectImportStage.detecting:
        return null;
      case ProjectImportStage.copying:
        return total == 0 ? 0 : completed / total;
      case ProjectImportStage.complete:
        return 1;
      case ProjectImportStage.failed:
        return 0;
    }
  }

  String get title {
    switch (stage) {
      case ProjectImportStage.selecting:
        return '等待选择游戏文件夹';
      case ProjectImportStage.scanning:
        return '正在扫描游戏文件';
      case ProjectImportStage.copying:
        return '正在读取游戏文件';
      case ProjectImportStage.detecting:
        return '正在识别游戏引擎';
      case ProjectImportStage.complete:
        return '游戏文件读取完成';
      case ProjectImportStage.failed:
        return '识别失败，读取进度已停止';
    }
  }

  String get detail {
    switch (stage) {
      case ProjectImportStage.selecting:
        return '请选择游戏根目录，保持应用在前台。';
      case ProjectImportStage.scanning:
        return '已发现 $completed 个候选文本文件';
      case ProjectImportStage.copying:
        return currentFile == null
            ? '已读取 $completed / $total 个文件'
            : '当前文件：$currentFile（$completed / $total）';
      case ProjectImportStage.detecting:
        return '已读取 $completed 个文件，正在检查项目结构。';
      case ProjectImportStage.complete:
        return '共读取 $completed 个候选文本文件。';
      case ProjectImportStage.failed:
        return '已停止识别；可以重新选择正确的游戏根目录。';
    }
  }
}

typedef ProjectImportProgressCallback = void Function(ProjectImportProgress progress);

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
  final List<EngineAdapter> _adapters = [
    RpgMakerAdapter(),
    RpgMakerMarshalAdapter('xp'),
    RpgMakerMarshalAdapter('vx'),
    RpgMakerMarshalAdapter('vx_ace'),
    RenpyAdapter(),
    XUnityAdapter(),
    GodotAdapter(),
    VisionaireAdapter(),
    TyranoScriptAdapter(),
    KirikiriAdapter(),
    SakiEngineAdapter(),
    WolfRpgAdapter(writebackGate: wolfAppWritebackGate),
  ];

  Future<GameProjectWorkspace?> restoreLastProject() async {
    final prefs = await SharedPreferences.getInstance();
    final values = prefs.getStringList('last_project_v1');
    if (values == null || values.length != 6) return null;
    final localDir = Directory(values[2]);
    if (!await localDir.exists() || await _saf.stat(values[1]) == null) return null;
    return GameProjectWorkspace(name: values[0], rootUri: values[1], localPath: values[2],
      engineId: values[3], engineName: values[4], fileCount: int.tryParse(values[5]) ?? 0);
  }

  Future<void> removeProject(GameProjectWorkspace project) async {
    final prefs = await SharedPreferences.getInstance();
    final values = prefs.getStringList('last_project_v1');
    if (values != null && values.length == 6 && values[1] == project.rootUri) {
      await prefs.remove('last_project_v1');
    }
    final workspace = Directory(project.localPath);
    if (await workspace.exists()) await workspace.delete(recursive: true);
  }

  Future<void> _saveProject(GameProjectWorkspace project) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('last_project_v1', [project.name, project.rootUri, project.localPath, project.engineId, project.engineName, project.fileCount.toString()]);
  }


  /// Expands any `.wolf` archive in [workspace] into a loose Data/ tree with
  /// the native fenriir unpacker. Best effort: returns true when at least one
  /// archive was unpacked. The archive is never modified.
  Future<bool> _unpackWolfArchivesInWorkspace(
    Directory workspace, {
    ProjectImportProgressCallback? onProgress,
    int copied = 0,
    int total = 0,
  }) async {
    final marker = File(p.join(workspace.path, '.game-translator', 'wolf-archives.txt'));
    if (!await marker.exists()) return false;
    // Loose data always wins. A game can ship both Data/BasicData (possibly
    // hand-edited or community-translated) and Data/*.wolf; expanding the
    // archive over it would silently revert those files.
    final hasLooseData = await Directory(p.join(workspace.path, 'BasicData')).exists() ||
        await Directory(p.join(workspace.path, 'Data', 'BasicData')).exists();
    if (hasLooseData) return false;
    final archives = (await marker.readAsLines()).where((line) => line.trim().isNotEmpty).toList();
    if (archives.isEmpty) return false;
    var any = false;
    final service = WolfUnpackService();
    final failures = <String>[];
    for (final relative in archives) {
      final archive = File(p.join(workspace.path, relative));
      // An archive imported by an older build was only recorded in the
      // marker, never copied: there is nothing here to unpack.
      if (!await archive.exists()) {
        failures.add('$relative：工作区里没有这个文件（旧版本导入时只记录了文件名），需要重新导入游戏目录。');
        continue;
      }
      // fenriir expects a game root holding data.<ext>. A whole-data archive
      // (`Data.wolf`) expands into the Data/ folder the game reads; an archive
      // named for one folder (`BasicData.wolf`) expands beside itself, which
      // is already the right place. Getting this wrong put the loose tree at
      // the workspace root and broke write-back, which looks for Data/...
      final gameRoot = archive.parent.path;
      final outDir = _isWholeDataWol(archive.path)
          ? p.join(gameRoot, 'Data')
          : gameRoot;
      try {
        onProgress?.call(ProjectImportProgress(
          stage: ProjectImportStage.copying,
          completed: copied,
          total: total,
          currentFile: '解包 ${p.basename(relative)}',
        ));
        await service.unpack(gameDir: gameRoot, outDir: outDir);
        any = true;
      } catch (error) {
        failures.add('$relative：$error');
      }
    }
    final errorFile = File(p.join(workspace.path, '.game-translator', 'wolf-unpack-error.txt'));
    if (failures.isEmpty) {
      if (await errorFile.exists()) await errorFile.delete();
    } else {
      await errorFile.parent.create(recursive: true);
      await errorFile.writeAsString(failures.join('\n'), flush: true);
    }
    return any;
  }

  /// True for a `Data.wolf`-style archive that holds the whole data folder
  /// rather than one named sub-folder.
  bool _isWholeDataWol(String path) {
    final name = p.basename(path).toLowerCase();
    return name.endsWith('.wolf') && name.substring(0, name.length - 5) == 'data';
  }

  /// Archive paths recorded at import, relative to the game root.
  Future<List<String>> _wolfArchiveRelatives(GameProjectWorkspace project) async {
    final marker = File(p.join(project.localPath, '.game-translator', 'wolf-archives.txt'));
    if (!await marker.exists()) return const [];
    return (await marker.readAsLines())
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
  }

  /// The loose directory whose files map 1:1 onto entries of [archiveRelative].
  ///
  /// `Data.wolf` stores the whole data folder (entries named `BasicData/...`),
  /// so its loose tree is `Data/`. Any other `<name>.wolf` holds one folder
  /// and fenriir extracts it into `<name>/` beside the archive.
  String? _wolfLooseDirFor(String workspacePath, String archiveRelative) {
    final archiveLocal = p.join(workspacePath, archiveRelative.replaceAll('\\', '/'));
    final base = p.basename(archiveLocal);
    final lower = base.toLowerCase();
    if (!lower.endsWith('.wolf')) return null;
    final stem = p.basenameWithoutExtension(archiveLocal);
    final parent = p.dirname(archiveLocal);
    if (stem.toLowerCase() == 'data') return p.join(parent, 'Data');
    return p.join(parent, stem);
  }

  /// Rebuilds each affected `.wolf` archive from its loose tree and copies
  /// the rebuilt archive back into the game folder, replacing the original.
  ///
  /// The game prefers a `.wolf` archive over loose files, so writing loose
  /// files into the game folder never takes effect. Rebuilding the archive is
  /// the only way the translation is read. The original archive is backed up
  /// beside itself with a `.game-translator-<ts>.bak` suffix before replacing.
  Future<void> _writeBackWolfArchives(
    GameProjectWorkspace project,
    List<String> archives,
    Set<String> changedFiles,
  ) async {
    final workspace = Directory(project.localPath);
    final service = WolfUnpackService();
    final staged = <({String relative, String stagedPath, Uint8List rebuilt})>[];

    for (final relative in archives) {
      final normalized = relative.replaceAll('\\', '/');
      final archiveLocal = p.join(workspace.path, normalized);
      if (!await File(archiveLocal).exists()) continue;
      final looseDir = _wolfLooseDirFor(workspace.path, normalized);
      if (looseDir == null || !await Directory(looseDir).exists()) continue;
      final looseRelative = p.relative(looseDir, from: workspace.path).replaceAll('\\', '/');
      final touched = changedFiles.any((file) {
        final f = file.replaceAll('\\', '/');
        return f == looseRelative || f.startsWith('$looseRelative/');
      });
      if (!touched) continue;
      final stagedPath = p.join(workspace.path, '.game-translator', 'repack-${p.basename(normalized)}');
      await File(stagedPath).parent.create(recursive: true);
      await service.repack(
        archivePath: archiveLocal,
        looseDir: looseDir,
        outPath: stagedPath,
      );
      final rebuilt = await File(stagedPath).readAsBytes();
      staged.add((relative: normalized, stagedPath: stagedPath, rebuilt: rebuilt));
    }
    if (staged.isEmpty) return;

    final pending = <({String parentUri, String fileName, Uint8List rebuilt, Uint8List? original, String? backupName})>[];
    for (final item in staged) {
      final segments = item.relative.split('/');
      final fileName = segments.removeLast();
      final parent = segments.isEmpty ? null : await _saf.mkdirp(project.rootUri, segments);
      final parentUri = parent?.uri ?? project.rootUri;
      final existing = await _saf.child(parentUri, [fileName]);
      Uint8List? original;
      String? backupName;
      if (existing != null) {
        original = await _saf.readFileBytes(existing.uri);
        backupName = '$fileName.game-translator-${DateTime.now().microsecondsSinceEpoch}.bak';
      }
      pending.add((parentUri: parentUri, fileName: fileName, rebuilt: item.rebuilt,
        original: original, backupName: backupName));
    }

    // Phase 1: back up every original archive before any is replaced.
    for (final item in pending) {
      if (item.original != null && item.backupName != null) {
        await _saf.writeFileBytes(
          item.parentUri,
          item.backupName!,
          'application/octet-stream',
          item.original!,
        );
      }
    }
    // Phase 2: replace each archive with the rebuilt one.
    for (final item in pending) {
      await _saf.writeFileBytes(
        item.parentUri,
        item.fileName,
        'application/octet-stream',
        item.rebuilt,
        overwrite: true,
      );
    }
    for (final item in staged) {
      final file = File(item.stagedPath);
      if (await file.exists()) {
        await file.delete();
      }
    }
  }

  Future<GameProjectWorkspace?> pickAndImport({
    ProjectImportProgressCallback? onProgress,
  }) async {
    onProgress?.call(const ProjectImportProgress(
      stage: ProjectImportStage.selecting, completed: 0, total: 0,
    ));
    final root = await _saf.pickDirectory(writePermission: true, persistablePermission: true);
    if (root == null) return null;

    final temp = await getApplicationDocumentsDirectory();
    final safeName = root.name.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final workspace = Directory(p.join(temp.path, 'game_translator', '${safeName}_${DateTime.now().millisecondsSinceEpoch}'));
    await workspace.create(recursive: true);

    // Count supported files first so the actual read phase can show a real
    // determinate progress value instead of a decorative spinner.
    onProgress?.call(const ProjectImportProgress(
      stage: ProjectImportStage.scanning, completed: 0, total: 0,
    ));
    final candidates = <({dynamic item, String relativePath})>[];
    await for (final item in _saf.walk(root.uri)) {
      if (item.file.isDir || !_isEngineFile(item.relativePath)) continue;
      candidates.add((item: item, relativePath: item.relativePath));
      onProgress?.call(ProjectImportProgress(
        stage: ProjectImportStage.scanning,
        completed: candidates.length,
        total: 0,
        currentFile: p.basename(item.relativePath),
      ));
    }

    var copied = 0;
    onProgress?.call(ProjectImportProgress(
      stage: ProjectImportStage.copying, completed: 0, total: candidates.length,
    ));
    for (final candidate in candidates) {
      final item = candidate.item;
      final relative = p.normalize(candidate.relativePath);
      if (p.isAbsolute(relative) || relative == '..' || relative.startsWith('..${p.separator}')) continue;

      onProgress?.call(ProjectImportProgress(
        stage: ProjectImportStage.copying,
        completed: copied,
        total: candidates.length,
        currentFile: p.basename(candidate.relativePath.replaceAll('\\', '/')),
      ));

      // WOLF .wolf archives are copied into the workspace and unpacked in
      // place with the native fenriir unpacker. The archive stays untouched
      // beside the loose Data/ tree; the app never rebuilds it.
      if (relative.toLowerCase().endsWith('.wolf')) {
        final archiveFile = File(p.join(workspace.path, relative));
        await archiveFile.parent.create(recursive: true);
        final sink = archiveFile.openWrite();
        try {
          await for (final chunk in await _saf.readFileStream(item.file.uri)) {
            sink.add(chunk);
          }
          await sink.flush();
        } finally {
          await sink.close();
        }
        final marker = File(p.join(workspace.path, '.game-translator', 'wolf-archives.txt'));
        await marker.parent.create(recursive: true);
        await marker.writeAsString('${candidate.relativePath}\n', mode: FileMode.append, flush: true);
        copied++;
        onProgress?.call(ProjectImportProgress(
          stage: ProjectImportStage.copying,
          completed: copied,
          total: candidates.length,
          currentFile: p.basename(candidate.relativePath),
        ));
        continue;
      }

      final destination = File(p.join(workspace.path, relative));
      await destination.parent.create(recursive: true);
      final sink = destination.openWrite();
      try {
        await for (final chunk in await _saf.readFileStream(item.file.uri)) {
          sink.add(chunk);
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      copied++;
      onProgress?.call(ProjectImportProgress(
        stage: ProjectImportStage.copying,
        completed: copied,
        total: candidates.length,
        currentFile: p.basename(candidate.relativePath.replaceAll('\\', '/')),
      ));
    }

    await _unpackWolfArchivesInWorkspace(workspace, onProgress: onProgress, copied: copied, total: candidates.length);

    onProgress?.call(ProjectImportProgress(
      stage: ProjectImportStage.detecting,
      completed: copied,
      total: candidates.length,
    ));
    for (final adapter in _adapters) {
      if (await adapter.detect(workspace.path)) {
        final project = GameProjectWorkspace(name: root.name, rootUri: root.uri, localPath: workspace.path,
          engineId: adapter.id, engineName: adapter.displayName, fileCount: copied);
        await _saveProject(project);
        onProgress?.call(ProjectImportProgress(
          stage: ProjectImportStage.complete,
          completed: copied,
          total: candidates.length,
        ));
        return project;
      }
    }
    await workspace.delete(recursive: true);
    throw const FormatException("未识别到支持的游戏目录。请确认选择的是游戏根目录，且包含 RPG Maker data、Ren'Py game/tl、Unity 标记文件、XUnity 翻译目录或 WOLF RPG BasicData 数据目录。");
  }

  bool _isEngineFile(String relativePath) {
    final path = relativePath.replaceAll('\\', '/');
    final name = p.basename(path);
    if (path.endsWith('.json') &&
        (path.contains('/data/') || path.startsWith('data/') || path.contains('/www/data/'))) return true;
    final lowerRpgPath = path.toLowerCase();
    if ((lowerRpgPath.endsWith('.rxdata') ||
            lowerRpgPath.endsWith('.rvdata') ||
            lowerRpgPath.endsWith('.rvdata2')) &&
        (lowerRpgPath.startsWith('data/') || lowerRpgPath.contains('/data/'))) return true;
    if ((path.endsWith('.rpy') || path.endsWith('.rpym')) && (path.startsWith('game/tl/') || path.startsWith('game/'))) return true;
    if (path == 'project.godot' || path.endsWith('.ved')) return true;
    if (path.toLowerCase().endsWith('.ks') || path.toLowerCase().endsWith('.sks') || name.toLowerCase() == 'startup.tjs') return true;
    final lowerPath = path.toLowerCase();
    // WOLF native data is binary: preserve candidate files in the private
    // workspace for format inspection, but never treat them as plain text.
    final inWolfBasicData = lowerPath.startsWith('data/basicdata/') ||
        lowerPath.startsWith('basicdata/') || lowerPath.contains('/basicdata/');
    final inWolfMapData = lowerPath.startsWith('data/mapdata/') ||
        lowerPath.startsWith('mapdata/') || lowerPath.contains('/mapdata/');
    if (inWolfBasicData && (lowerPath.endsWith('.dat') || lowerPath.endsWith('.project'))) return true;
    if (inWolfMapData && lowerPath.endsWith('.mps')) return true;
    // Record packed archives without copying their potentially huge opaque bytes.
    if (lowerPath.endsWith('.wolf')) return true;
    if ((lowerPath.startsWith('data/') || lowerPath.startsWith('basicdata/')) && lowerPath.endsWith('.txt')) return true;
    if ((path.endsWith('.csv') || path.endsWith('.po')) &&
        (path.contains('/translations/') || path.contains('/translation/') || path.contains('/locale/') ||
         path.contains('/locales/') || path.contains('/l10n/') ||
         (path.split('/').length <= 2 && path.toLowerCase().endsWith('.csv')) ||
         (path.split('/').length <= 2 && path.toLowerCase().endsWith('.po')))) return true;
    if (const {'unitycrashhandler64.exe', 'unitycrashhandler64', 'unityplayer.dll', 'gameassembly.dll', 'globalgamemanagers'}.contains(name.toLowerCase())) return true;
    final lower = path.toLowerCase();
    if (lower.endsWith('.txt') &&
        (lower.contains('bepinex/translation/') ||
         lower.contains('bepinex/config/translation/') ||
         lower.contains('autotranslator/translation/') ||
         lower.contains('plugins/translation/') ||
         lower.contains('unityinjector/config/translation/') ||
         lower.startsWith('translation/')) &&
        !const {'_substitutions.txt', '_preprocessors.txt'}.contains(name.toLowerCase())) return true;
    return false;
  }

  /// Copies a SAF-selected APK into app-private storage using the provider
  /// stream. Never turn /proc/self/fd/... into a Dart File: that descriptor
  /// path is not reliably accessible to Dart's file APIs on Android.
  Future<int> _copySafApkToPrivateFile(
    String sourceUri,
    File destination, {
    int maxBytes = 2 * 1024 * 1024 * 1024,
  }) async {
    await destination.parent.create(recursive: true);
    var total = 0;
    final sink = destination.openWrite();
    try {
      await for (final chunk in await _saf.readFileStream(sourceUri)) {
        total += chunk.length;
        if (total > maxBytes) {
          throw const FormatException('APK 文件超过 2 GB 安全上限。');
        }
        sink.add(chunk);
      }
      await sink.flush();
      await sink.close();
      if (total < 22) {
        throw const FormatException('APK 文件太小或读取内容为空。');
      }
      return total;
    } catch (_) {
      await sink.close();
      if (await destination.exists()) await destination.delete();
      rethrow;
    }
  }

  /// Lets the user select a Ren'Py Android APK and inspects only its ZIP
  /// central directory. The selected document is streamed into a temporary
  /// app-private file so ZIP random access never depends on a SAF fd path.
  Future<RenpyApkInspection?> inspectRenpyApk() async {
    final picked = await _saf.pickFile(
      mimeTypes: const ['application/vnd.android.package-archive', 'application/zip'],
      persistablePermission: false,
    );
    if (picked == null) return null;
    final temp = await getTemporaryDirectory();
    final scanDir = await Directory(p.join(
      temp.path,
      'game_translator',
      'apk_scan_${DateTime.now().microsecondsSinceEpoch}',
    )).create(recursive: true);
    final scanFile = File(p.join(scanDir.path, 'scan.apk'));
    try {
      await _copySafApkToPrivateFile(picked.uri, scanFile);
      return await RenpyApkInspector().inspect(scanFile);
    } finally {
      if (await scanDir.exists()) await scanDir.delete(recursive: true);
    }
  }

  /// Lists APK workspaces created by this app. No external storage permission is needed.
  Future<List<RenpyApkWorkspaceInfo>> listRenpyApkWorkspaces() async {
    final docs = await getApplicationDocumentsDirectory();
    final root = Directory(p.join(docs.path, 'game_translator'));
    if (!await root.exists()) return const [];
    final results = <RenpyApkWorkspaceInfo>[];
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory || !p.basename(entity.path).startsWith('renpy_apk_')) continue;
      final source = File(p.join(entity.path, 'source.apk'));
      final files = <File>[];
      var totalBytes = 0;
      var translationFileCount = 0;
      var latestTranslationModified = DateTime.fromMillisecondsSinceEpoch(0);
      await for (final item in entity.list(recursive: true, followLinks: false)) {
        if (item is File) {
          files.add(item);
          try { totalBytes += await item.length(); } catch (_) {}
          final normalized = item.path.replaceAll('\\\\', '/').toLowerCase();
          final inChineseTranslationFolder = normalized.contains('/tl/chinese/') ||
              normalized.contains('/tl/chinese\\\\');
          if (inChineseTranslationFolder &&
              (normalized.endsWith('.rpy') || normalized.endsWith('.rpym'))) {
            translationFileCount++;
            try {
              final changed = await item.lastModified();
              if (changed.isAfter(latestTranslationModified)) {
                latestTranslationModified = changed;
              }
            } catch (_) {}
          }
        }
      }
      DateTime modified;
      try { modified = await entity.stat().then((value) => value.modified); }
      catch (_) { modified = DateTime.fromMillisecondsSinceEpoch(0); }
      final signedApk = File(p.join(entity.path, 'rebuilt', 'game-translated-signed.apk'));
      final unsignedApk = File(p.join(entity.path, 'rebuilt', 'game-translated-unsigned.apk'));
      var hasSignedApk = false;
      var hasUnsignedApk = false;
      try {
        hasSignedApk = await signedApk.exists() &&
            !(await signedApk.lastModified()).isBefore(latestTranslationModified);
      } catch (_) {}
      try {
        hasUnsignedApk = await unsignedApk.exists() &&
            !(await unsignedApk.lastModified()).isBefore(latestTranslationModified);
      } catch (_) {}
      results.add(RenpyApkWorkspaceInfo(
        directory: entity,
        sourceApk: source,
        fileCount: files.length,
        totalBytes: totalBytes,
        modified: modified,
        hasSignedApk: hasSignedApk,
        hasUnsignedApk: hasUnsignedApk,
        translationFileCount: translationFileCount,
      ));
    }
    results.sort((a, b) => b.modified.compareTo(a.modified));
    return results;
  }

  Future<void> deleteRenpyApkWorkspace(Directory workspace) async {
    final docs = await getApplicationDocumentsDirectory();
    final root = p.normalize(p.join(docs.path, 'game_translator'));
    final target = p.normalize(workspace.path);
    if (!p.isWithin(root, target) || !p.basename(target).startsWith('renpy_apk_')) {
      throw ArgumentError('拒绝删除非 APK 工作区目录。');
    }
    if (await workspace.exists()) await workspace.delete(recursive: true);
  }

  /// Extracts only .rpy/.rpyc/.rpa assets into app-private storage.
  /// The original APK remains untouched.
  Future<RenpyApkImportResult?> extractRenpyApk({
    void Function(int completed, int total, String path)? onProgress,
  }) async {
    final picked = await _saf.pickFile(
      mimeTypes: const ['application/vnd.android.package-archive', 'application/zip'],
      persistablePermission: false,
    );
    if (picked == null) return null;
    final docs = await getApplicationDocumentsDirectory();
    final workspace = Directory(p.join(
      docs.path,
      'game_translator',
      'renpy_apk_${DateTime.now().microsecondsSinceEpoch}',
    ));
    await workspace.create(recursive: true);
    try {
      final sourceApk = File(p.join(workspace.path, 'source.apk'));
      // Stream the selected document into app-private storage. This avoids
      // attempting to open the SAF plugin's /proc/self/fd path with dart:io.
      await _copySafApkToPrivateFile(picked.uri, sourceApk);
      final result = await RenpyApkExtractor().extractScripts(
        sourceApk,
        workspace,
        onProgress: onProgress,
      );
      return RenpyApkImportResult(
        directory: workspace,
        extraction: result,
        sourceApk: sourceApk,
        assetRoot: result.root!,
      );
    } catch (_) {
      if (await workspace.exists()) await workspace.delete(recursive: true);
      rethrow;
    }
  }

  /// Bakes translated text from tl/chinese/*.rpy into the AST (slot 2) of the
  /// workspace's existing .rpyc/.rpymc files via the embedded Python bridge.
  /// These compiled scripts are what Ren'Py actually loads from the APK.
  Future<Map<String, dynamic>> bakeRenpyTranslations(
    Directory workspace, {
    String language = 'chinese',
  }) async {
    final raw = await const MethodChannel('game_translator_ai/renpy')
        .invokeMethod<String>('bakeTranslations', {
      'workspace': workspace.path,
      'language': language,
    });
    final decoded = raw == null ? null : jsonDecode(raw);
    if (decoded is! Map) {
      throw const FormatException('rpycdec 烘焙返回内容不是有效的统计 JSON。');
    }
    return Map<String, dynamic>.from(decoded);
  }

  Future<RenpyApkRebuildResult> rebuildRenpyApk({
    required RenpyApkImportResult imported,
    void Function(int completed, int total, String path)? onProgress,
  }) async {
    final output = File(p.join(
      imported.directory.path,
      'rebuilt',
      'game-translated-unsigned.apk',
    ));
    // The built-in CJK subset replaces DejaVuSans.ttf inside the APK so the
    // baked Chinese text stops rendering as empty boxes on Android.
    final cjkFont = await rootBundle.load('assets/fonts/gt-cjk.ttf');
    final cjkBoldFont = await rootBundle.load('assets/fonts/gt-cjk-bold.ttf');
    return RenpyApkRebuilder().rebuild(
      sourceApk: imported.sourceApk,
      workspace: imported.directory,
      assetRoot: imported.assetRoot,
      outputApk: output,
      onProgress: onProgress,
      cjkFontBytes: cjkFont.buffer.asUint8List(),
      cjkBoldFontBytes: cjkBoldFont.buffer.asUint8List(),
    );
  }

  Future<RenpyRpaBatchResult> extractRenpyRpaArchives(
    Directory workspace, {
    void Function(int completed, int total, String path)? onProgress,
  }) async {
    if (!await workspace.exists()) throw FileSystemException('Ren’Py 工作目录不存在', workspace.path);
    final archives = <File>[];
    await for (final entity in workspace.list(recursive: true, followLinks: false)) {
      if (entity is File && entity.path.toLowerCase().endsWith('.rpa')) archives.add(entity);
    }
    if (archives.isEmpty) {
      return const RenpyRpaBatchResult(items: [], failures: []);
    }
    final results = <RenpyRpaBatchItem>[];
    final failures = <({File archive, String error})>[];
    final sealedInspection = <String, Map<String, dynamic>>{};
    // The embedded rpycdec bridge can read the sealed RPA-4.0 JSON file table
    // without touching encrypted member bytes. If unavailable, the restricted
    // Dart parser still rejects sealed archives safely.
    try {
      final raw = await const MethodChannel('game_translator_ai/renpy')
          .invokeMethod<String>('inspectRpaArchives', {
        'archivePaths': archives.map((archive) => archive.path).toList(),
      });
      final decoded = raw == null ? null : jsonDecode(raw);
      if (decoded is List) {
        for (final value in decoded) {
          if (value is Map) {
            final record = Map<String, dynamic>.from(value);
            final path = record['path'];
            if (path is String) sealedInspection[path] = record;
          }
        }
      }
    } catch (_) {
      // Inspection is an enhancement, never a reason to block legacy RPA
      // extraction. The Dart parser remains the authoritative safe fallback.
    }
    for (var i = 0; i < archives.length; i++) {
      final archive = archives[i];
      final metadata = sealedInspection[archive.path];
      final sealedCount = metadata?['sealedCount'];
      final scriptCount = metadata?['scriptCount'];
      // A sealed RPA-4.0 archive containing no script members is a valid
      // no-op for translation. Keep the original archive byte-for-byte and
      // record an empty extraction result so APK rebuild can preserve it.
      // Do not apply this shortcut when inspection reported an error: an
      // unknown/incompletely inspected archive must fail closed.
      if (metadata?['format'] == 'RPA-4.0' &&
          metadata?['error'] == null &&
          scriptCount == 0 &&
          sealedCount == 0) {
        final base = p.basenameWithoutExtension(archive.path);
        final output = Directory(p.join(archive.parent.path, '${base}_unpacked'));
        if (await output.exists()) {
          failures.add((
            archive: archive,
            error: '输出目录已存在，未覆盖旧数据：${output.path}',
          ));
          continue;
        }
        await output.create(recursive: true);
        results.add(RenpyRpaBatchItem(
          archive: archive,
          directory: output,
          extraction: const RenpyRpaExtractionResult(
            version: '4.0-sealed-no-scripts',
            files: [],
            totalBytes: 0,
          ),
        ));
        onProgress?.call(i + 1, archives.length, '${p.basename(archive.path)}：无脚本成员，保留原归档');
        continue;
      }
      if (metadata?['format'] == 'RPA-4.0' && sealedCount is int && sealedCount > 0) {
        final names = metadata?['scriptNames'] is List
            ? (metadata!['scriptNames'] as List).whereType<String>().take(20).toList()
            : <String>[];
        final more = (metadata?['scriptCount'] is int && (metadata!['scriptCount'] as int) > names.length)
            ? '；另有未显示条目'
            : '';
        failures.add((
          archive: archive,
          error: '检测到密封 RPA-4.0：索引可读取，发现 $sealedCount 个加密脚本成员。未提取密文，也未修改归档。\n'
              '脚本清单：${names.join('、')}$more\n'
              '当前缺少游戏专属解密密钥，不能生成可用脚本；APK 重建将被阻止。',
        ));
        continue;
      }
      final base = p.basenameWithoutExtension(archive.path);
      final output = Directory(p.join(archive.parent.path, '${base}_unpacked'));
      if (await output.exists()) {
        failures.add((
          archive: archive,
          error: '输出目录已存在，未覆盖旧数据：${output.path}',
        ));
        continue;
      }
      try {
        await output.create(recursive: true);
        final extracted = await RenpyRpaExtractor().extractScripts(
          archive,
          output,
          onProgress: (done, total, path) => onProgress?.call(
            i + 1,
            archives.length,
            '${p.basename(archive.path)}：$done/$total $path',
          ),
        );
        results.add(RenpyRpaBatchItem(archive: archive, directory: output, extraction: extracted));
      } catch (error) {
        if (await output.exists()) await output.delete(recursive: true);
        failures.add((archive: archive, error: error.toString()));
      }
    }
    return RenpyRpaBatchResult(items: results, failures: failures);
  }

  EngineAdapter adapterFor(GameProjectWorkspace project) => _adapters.firstWhere((a) => a.id == project.engineId);

  /// Parsing large game projects can involve tens of thousands of regular-expression
  /// and JSON operations. Keep that CPU work off Flutter's UI isolate so scrolling,
  /// progress indicators and pause/cancel controls remain responsive.
  Future<List<TranslationEntry>> extract(GameProjectWorkspace project) async {
    // Existing projects imported before native unpacking existed still carry
    // only the .wolf marker. Try expanding before handing off to the isolate.
    if (project.engineId == 'wolfrpg') {
      await _unpackWolfArchivesInWorkspace(Directory(project.localPath));
    }
    return Isolate.run(() => _extractProjectInBackground(
      project.engineId,
      project.localPath,
    ));
  }

  Future<void> writeBack(GameProjectWorkspace project, List<TranslationEntry> entries, {String? targetLanguage}) async {
    if (project.rootUri.startsWith('renpy-apk://')) {
      // A Ren'Py APK is an app-private extraction workspace, not a SAF game
      // folder. Stage translated .rpy files locally; the Projects page then
      // repacks and signs the original APK through the dedicated action.
      await adapterFor(project).apply(
        project.localPath,
        entries,
        createBackup: false,
        targetLanguage: targetLanguage,
      );
      return;
    }
    final changedFiles = entries.where((e) => e.target?.isNotEmpty == true).map((e) => e.file).toSet();
    if (changedFiles.isEmpty) return;

    // WOLF games shipped as `.wolf` archives read the archive in preference
    // to loose files. Translate the loose workspace tree, then rebuild each
    // affected archive and replace the original in the game folder — backed
    // up first — so the game actually reads the translation.
    final wolfArchives = project.engineId == 'wolfrpg'
        ? await _wolfArchiveRelatives(project)
        : const <String>[];
    await adapterFor(project).apply(project.localPath, entries, createBackup: false, targetLanguage: targetLanguage);
    if (wolfArchives.isNotEmpty) {
      await _writeBackWolfArchives(project, wolfArchives, changedFiles);
      return;
    }

    final pending = <({String parentUri, String fileName, String mime, Uint8List bytes, Uint8List original, String backupName})>[];
    for (final relativePath in changedFiles) {
      final localFile = File(p.join(project.localPath, relativePath));
      if (!await localFile.exists()) throw FileSystemException('本地待写回文件不存在', relativePath);
      // An old WOLF workspace unpacked the archive at its root, so entries are
      // `BasicData/...`; the game reads `Data/BasicData/...`. Prefix `Data/`
      // when missing so both workspace layouts resolve to the game path.
      var relative = relativePath.replaceAll('\\', '/');
      if (project.engineId == 'wolfrpg' && !relative.startsWith('Data/')) {
        relative = 'Data/$relative';
      }
      final segments = relative.split('/');
      final fileName = segments.removeLast();
      final parent = segments.isEmpty ? null : await _saf.mkdirp(project.rootUri, segments);
      final parentUri = parent?.uri ?? project.rootUri;
      final existing = await _saf.child(parentUri, [fileName]);
      if (existing == null) {
        if (project.engineId == 'wolfrpg') {
          throw FileSystemException('展开后的游戏文件不存在，写回中断', relative);
        }
        throw FileSystemException('原游戏文件已不存在，拒绝无备份写入', relative);
      }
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
    if (name.endsWith('.csv')) return 'text/csv';
    if (name.endsWith('.po')) return 'text/x-gettext-translation';
    return 'application/octet-stream';
  }
}


class RenpyApkWorkspaceInfo {
  const RenpyApkWorkspaceInfo({
    required this.directory,
    required this.sourceApk,
    required this.fileCount,
    required this.totalBytes,
    required this.modified,
    required this.hasSignedApk,
    required this.hasUnsignedApk,
    required this.translationFileCount,
  });
  final Directory directory;
  final File sourceApk;
  final int fileCount;
  final int totalBytes;
  final DateTime modified;
  final bool hasSignedApk;
  final bool hasUnsignedApk;
  final int translationFileCount;

  bool get hasEmbeddedTranslations => hasUnsignedApk || hasSignedApk;

  String get statusLabel {
    if (hasSignedApk) return '已内嵌翻译 · 已签名';
    if (hasUnsignedApk) return '已内嵌翻译 · 待签名';
    if (translationFileCount > 0) return '含中文翻译脚本 · 待重建';
    return '原始 APK 副本';
  }
}

class RenpyApkImportResult {
  const RenpyApkImportResult({
    required this.directory,
    required this.extraction,
    required this.sourceApk,
    required this.assetRoot,
  });
  final Directory directory;
  final RenpyApkExtractionResult extraction;
  final File sourceApk;
  final String assetRoot;
}


class RenpyRpaBatchItem {
  const RenpyRpaBatchItem({
    required this.archive,
    required this.directory,
    required this.extraction,
  });
  final File archive;
  final Directory directory;
  final RenpyRpaExtractionResult extraction;
}

class RenpyRpaBatchResult {
  const RenpyRpaBatchResult({required this.items, required this.failures});
  final List<RenpyRpaBatchItem> items;
  final List<({File archive, String error})> failures;
}


/// Top-level isolate entry point. Only primitive arguments cross the isolate
/// boundary; adapters and their parser state are created inside the worker.
Future<List<TranslationEntry>> _extractProjectInBackground(
  String engineId,
  String localPath,
) async {
  final EngineAdapter adapter = switch (engineId) {
    'rpgmaker' => RpgMakerAdapter(),
    'rpgmaker_xp' => RpgMakerMarshalAdapter('xp'),
    'rpgmaker_vx' => RpgMakerMarshalAdapter('vx'),
    'rpgmaker_vx_ace' => RpgMakerMarshalAdapter('vx_ace'),
    'renpy' => RenpyAdapter(),
    'xunity' => XUnityAdapter(),
    'godot' => GodotAdapter(),
    'visionaire' => VisionaireAdapter(),
    'tyrano' => TyranoScriptAdapter(),
    'kirikiri' => KirikiriAdapter(),
    'saki' => SakiEngineAdapter(),
    'wolfrpg' => WolfRpgAdapter(writebackGate: wolfAppWritebackGate),
    _ => throw FormatException('不支持的游戏引擎：$engineId'),
  };
  return adapter.extract(localPath);
}

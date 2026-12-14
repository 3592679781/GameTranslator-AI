import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import '../../core/models/entry.dart';
import '../engine_adapter.dart';

class XUnityAdapter implements EngineAdapter {
  @override
  String get id => 'xunity';

  @override
  String get displayName => 'Unity（XUnity.AutoTranslator）';

  List<Directory> _translationRoots(String root) => [
    Directory(p.join(root, 'BepInEx', 'Translation')),
    Directory(p.join(root, 'BepInEx', 'config', 'Translation')),
    Directory(p.join(root, 'AutoTranslator', 'Translation')),
    Directory(p.join(root, 'Plugins', 'Translation')),
    Directory(p.join(root, 'UnityInjector', 'Config', 'Translation')),
    Directory(p.join(root, 'Translation')),
  ];

  @override
  Future<bool> detect(String directoryUri) async {
    if (await File(p.join(directoryUri, 'UnityCrashHandler64.exe')).exists() ||
        await File(p.join(directoryUri, 'UnityCrashHandler64')).exists() ||
        await File(p.join(directoryUri, 'UnityPlayer.dll')).exists() ||
        await File(p.join(directoryUri, 'GameAssembly.dll')).exists() ||
        await File(p.join(directoryUri, 'globalgamemanagers')).exists()) {
      return true;
    }
    for (final root in _translationRoots(directoryUri)) {
      if (await root.exists()) return true;
    }
    return false;
  }

  @override
  Future<List<TranslationEntry>> extract(String directoryUri) async {
    final entries = <TranslationEntry>[];
    final seenPaths = <String>{};
    for (final root in _translationRoots(directoryUri)) {
      if (!await root.exists()) continue;
      await for (final entity in root.list(recursive: true, followLinks: false)) {
        if (entity is! File || !entity.path.toLowerCase().endsWith('.txt')) continue;
        final name = p.basename(entity.path);
        if (const {'_substitutions.txt', '_preprocessors.txt'}.contains(name.toLowerCase())) continue;
        final relative = p.normalize(p.relative(entity.path, from: directoryUri));
        if (!seenPaths.add(relative)) continue;
        final content = await entity.readAsString(encoding: utf8);
        final lines = _splitLines(content);
        for (var i = 0; i < lines.length; i++) {
          final line = lines[i];
          if (line.trim().isEmpty || line.trimLeft().startsWith('//')) continue;
          final split = _findSeparator(line);
          if (split <= 0) continue;
          final source = _decode(line.substring(0, split));
          if (source.trim().isEmpty) continue;
          final locator = 'line:${i + 1}';
          entries.add(TranslationEntry(
            id: sha1.convert(utf8.encode('xunity|$relative|$locator')).toString(),
            file: relative,
            locator: locator,
            source: source,
            context: 'XUnity translation cache',
          ));
        }
      }
    }
    return entries;
  }

  @override
  Future<void> apply(
    String directoryUri,
    List<TranslationEntry> entries, {
    required bool createBackup,
    String? targetLanguage,
  }) async {
    final grouped = <String, List<TranslationEntry>>{};
    for (final entry in entries.where((e) => e.target?.isNotEmpty == true)) {
      _validateRelativePath(entry.file);
      grouped.putIfAbsent(entry.file, () => []).add(entry);
    }

    // Preflight every file before creating backups or replacing anything.
    final staged = <({File file, String content, String original})>[];
    for (final group in grouped.entries) {
      final file = File(p.join(directoryUri, group.key));
      if (!await file.exists()) throw FormatException('XUnity 缓存文件不存在：${group.key}');
      final original = await file.readAsString(encoding: utf8);
      final lines = _splitLines(original);
      final used = <int>{};
      for (final entry in group.value) {
        final match = RegExp(r'^line:(\d+).firstMatch(entry.locator);
        if (match == null) throw FormatException('XUnity 定位信息无效：${entry.locator}');
        final index = int.parse(match.group(1)!) - 1;
        if (index < 0 || index >= lines.length || !used.add(index)) {
          throw FormatException('XUnity 行号越界或重复：${entry.locator}');
        }
        final split = _findSeparator(lines[index]);
        if (split <= 0) throw FormatException('XUnity 行格式已变化：${entry.locator}');
        final currentSource = _decode(lines[index].substring(0, split));
        if (currentSource != entry.source) {
          throw FormatException('XUnity 原文已变化，拒绝覆盖：${entry.source}');
        }
        lines[index] = '${lines[index].substring(0, split + 1)}${_encode(entry.target!)}';
      }
      staged.add((file: file, content: lines.join(), original: original));
    }

    for (final item in staged) {
      final backup = File('${item.file.path}.game-translator.bak');
      if (createBackup && !await backup.exists()) await backup.writeAsString(item.original, encoding: utf8, flush: true);
      final temp = File('${item.file.path}.game-translator.tmp');
      await temp.writeAsString(item.content, encoding: utf8, flush: true);
      // Validate staged output before atomic replacement.
      await temp.readAsString(encoding: utf8);
      await temp.rename(item.file.path);
    }
  }

  List<String> _splitLines(String content) {
    final result = <String>[];
    var start = 0;
    for (var i = 0; i < content.length; i++) {
      if (content[i] == '\\n') {
        result.add(content.substring(start, i + 1));
        start = i + 1;
      }
    }
    if (start < content.length) result.add(content.substring(start));
    return result;
  }

  int _findSeparator(String line) {
    for (var i = 0; i < line.length; i++) {
      if (line[i] != '=') continue;
      var backslashes = 0;
      for (var j = i - 1; j >= 0 && line[j] == r'\\'; j--) {
        backslashes++;
      }
      if (backslashes.isEven) return i;
    }
    return -1;
  }

  String _decode(String value) => value
      .replaceAll(r'\\n', '\\n')
      .replaceAll(r'\\r', '\\r')
      .replaceAll(r'\\=', '=')
      .replaceAll(r'\\\\', r'\\');

  String _encode(String value) => value
      .replaceAll(r'\\', r'\\\\')
      .replaceAll('=', r'\\=')
      .replaceAll('\\n', r'\\n')
      .replaceAll('\\r', r'\\r');

  void _validateRelativePath(String path) {
    final normalized = p.normalize(path);
    if (p.isAbsolute(normalized) || normalized == '..' ||
        normalized.startsWith('..\\${p.separator}')) {
      throw FormatException('拒绝越界的 XUnity 文件路径：$path');
    }
  }

  Future<File> exportTranslations(
    String directoryUri,
    String targetLanguage,
    List<TranslationEntry> entries,
  ) async {
    if (targetLanguage.trim().isEmpty || targetLanguage.contains('/') ||
        targetLanguage.contains('\\\\') || targetLanguage == '.' || targetLanguage == '..') {
      throw FormatException('XUnity 目标语言目录名无效');
    }
    final output = File(p.join(
      directoryUri, 'BepInEx', 'Translation', targetLanguage, 'Text',
      '_GameTranslator-Export.txt',
    ));
    await output.parent.create(recursive: true);
    final rows = <String>['// GameTranslator-AI export'];
    final seen = <String>{};
    for (final entry in entries.where((e) => e.target?.isNotEmpty == true)) {
      if (seen.add(entry.source)) rows.add('${_encode(entry.source)}=${_encode(entry.target!)}');
    }
    final temp = File('${output.path}.tmp');
    await temp.writeAsString('${rows.join('\\n')}\\n', encoding: utf8, flush: true);
    if (await output.exists()) {
      final backup = File('${output.path}.game-translator.bak');
      if (!await backup.exists()) await output.copy(backup.path);
      await output.delete();
    }
    await temp.rename(output.path);
    return output;
  }
}
).firstMatch(entry.locator);
        if (match == null) throw FormatException('XUnity 定位信息无效：${entry.locator}');
        final index = int.parse(match.group(1)!) - 1;
        if (index < 0 || index >= lines.length || !used.add(index)) {
          throw FormatException('XUnity 行号越界或重复：${entry.locator}');
        }
        final split = _findSeparator(lines[index]);
        if (split <= 0) throw FormatException('XUnity 行格式已变化：${entry.locator}');
        final currentSource = _decode(lines[index].substring(0, split));
        if (currentSource != entry.source) {
          throw FormatException('XUnity 原文已变化，拒绝覆盖：${entry.source}');
        }
        lines[index] = '${lines[index].substring(0, split + 1)}${_encode(entry.target!)}';
      }
      staged.add((file: file, content: lines.join(), original: original));
    }

    for (final item in staged) {
      final backup = File('${item.file.path}.game-translator.bak');
      if (createBackup && !await backup.exists()) await backup.writeAsString(item.original, encoding: utf8, flush: true);
      final temp = File('${item.file.path}.game-translator.tmp');
      await temp.writeAsString(item.content, encoding: utf8, flush: true);
      // Validate staged output before atomic replacement.
      await temp.readAsString(encoding: utf8);
      await temp.rename(item.file.path);
    }
  }

  List<String> _splitLines(String content) {
    final result = <String>[];
    var start = 0;
    for (var i = 0; i < content.length; i++) {
      if (content[i] == '\\n') {
        result.add(content.substring(start, i + 1));
        start = i + 1;
      }
    }
    if (start < content.length) result.add(content.substring(start));
    return result;
  }

  int _findSeparator(String line) {
    for (var i = 0; i < line.length; i++) {
      if (line[i] != '=') continue;
      var backslashes = 0;
      for (var j = i - 1; j >= 0 && line[j] == r'\\'; j--) {
        backslashes++;
      }
      if (backslashes.isEven) return i;
    }
    return -1;
  }

  String _decode(String value) => value
      .replaceAll(r'\\n', '\\n')
      .replaceAll(r'\\r', '\\r')
      .replaceAll(r'\\=', '=')
      .replaceAll(r'\\\\', r'\\');

  String _encode(String value) => value
      .replaceAll(r'\\', r'\\\\')
      .replaceAll('=', r'\\=')
      .replaceAll('\\n', r'\\n')
      .replaceAll('\\r', r'\\r');

  void _validateRelativePath(String path) {
    final normalized = p.normalize(path);
    if (p.isAbsolute(normalized) || normalized == '..' ||
        normalized.startsWith('..\\${p.separator}')) {
      throw FormatException('拒绝越界的 XUnity 文件路径：$path');
    }
  }

  Future<File> exportTranslations(
    String directoryUri,
    String targetLanguage,
    List<TranslationEntry> entries,
  ) async {
    if (targetLanguage.trim().isEmpty || targetLanguage.contains('/') ||
        targetLanguage.contains('\\\\') || targetLanguage == '.' || targetLanguage == '..') {
      throw FormatException('XUnity 目标语言目录名无效');
    }
    final output = File(p.join(
      directoryUri, 'BepInEx', 'Translation', targetLanguage, 'Text',
      '_GameTranslator-Export.txt',
    ));
    await output.parent.create(recursive: true);
    final rows = <String>['// GameTranslator-AI export'];
    final seen = <String>{};
    for (final entry in entries.where((e) => e.target?.isNotEmpty == true)) {
      if (seen.add(entry.source)) rows.add('${_encode(entry.source)}=${_encode(entry.target!)}');
    }
    final temp = File('${output.path}.tmp');
    await temp.writeAsString('${rows.join('\\n')}\\n', encoding: utf8, flush: true);
    if (await output.exists()) {
      final backup = File('${output.path}.game-translator.bak');
      if (!await backup.exists()) await output.copy(backup.path);
      await output.delete();
    }
    await temp.rename(output.path);
    return output;
  }
}

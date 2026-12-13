import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import '../../core/models/entry.dart';
import '../engine_adapter.dart';

class XUnityAdapter implements EngineAdapter {
  @override String get id => 'xunity';
  @override String get displayName => 'Unity（XUnity.AutoTranslator）';
  List<Directory> _translationRoots(String directoryUri) => [
    Directory(p.join(directoryUri, 'BepInEx', 'Translation')),
    Directory(p.join(directoryUri, 'BepInEx', 'config', 'Translation')),
    Directory(p.join(directoryUri, 'AutoTranslator', 'Translation')),
    Directory(p.join(directoryUri, 'Translation')),
  ];

  @override
  Future<bool> detect(String directoryUri) async {
    if (await File(p.join(directoryUri, 'UnityCrashHandler64.exe')).exists() ||
        await File(p.join(directoryUri, 'UnityPlayer.dll')).exists() ||
        await File(p.join(directoryUri, 'GameAssembly.dll')).exists()) {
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
    for (final root in _translationRoots(directoryUri)) {
      if (!await root.exists()) continue;
      await for (final entity in root.list(recursive: true)) {
      if (entity is! File || !entity.path.toLowerCase().endsWith('.txt') || const {'_Substitutions.txt', '_Preprocessors.txt'}.contains(p.basename(entity.path))) continue;
      final lines = await entity.readAsLines();
      for (var i=0;i<lines.length;i++) {
        final line = lines[i];
        final split = _findSeparator(line);
        if (split <= 0) continue;
        final source = _decode(line.substring(0, split));
        if (source.trim().isEmpty) continue;
        final locator = 'line:${i+1}';
        entries.add(TranslationEntry(id: sha1.convert(utf8.encode('xunity|${p.relative(entity.path, from: directoryUri)}|$locator')).toString(), file: p.relative(entity.path, from: directoryUri), locator: locator, source: source));
      }
      }
    }
    return entries;
  }

  @override
  Future<void> apply(String directoryUri, List<TranslationEntry> entries, {required bool createBackup, String? targetLanguage}) async {
    final grouped = <String, List<TranslationEntry>>{};
    for (final entry in entries.where((e) => e.target?.isNotEmpty == true)) {
      final normalized = p.normalize(entry.file);
      if (p.isAbsolute(normalized) || normalized == '..' || normalized.startsWith('../') || normalized.startsWith('..\\\\')) {
        throw FormatException('XUnity 文件路径越界，拒绝写回: ' + entry.file);
      }
      grouped.putIfAbsent(normalized, () => []).add(entry);
    }

    // Validate every file and locator before creating backups or replacing files.
    final prepared = <({File file, String original, File temp})>[];
    try {
      for (final group in grouped.entries) {
        final file = File(p.join(directoryUri, group.key));
        if (!await file.exists()) throw FileSystemException('XUnity 翻译文件不存在', file.path);
        final original = await file.readAsString(encoding: utf8);
        final lines = original.split('\\n');
        final seen = <String>{};
        for (final entry in group.value) {
          if (!seen.add(entry.locator)) throw FormatException('XUnity 定位符重复，拒绝写回: ' + entry.locator);
          final match = RegExp(r'^line:(\\d+)$').firstMatch(entry.locator);
          if (match == null) throw FormatException('XUnity 行定位符无效: ' + entry.locator);
          final index = int.parse(match.group(1)!) - 1;
          if (index < 0 || index >= lines.length) throw FormatException('XUnity 行号越界: ' + entry.locator);
          final line = lines[index];
          final split = _findSeparator(line);
          if (split <= 0) throw FormatException('XUnity 行格式已变化: ' + entry.locator);
          if (_decode(line.substring(0, split)) != entry.source) throw FormatException('XUnity 原文已变化，拒绝覆盖: ' + entry.locator);
          final hadCr = line.endsWith('\\r');
          final content = hadCr ? line.substring(0, line.length - 1) : line;
          lines[index] = content.substring(0, split + 1) + _encode(entry.target!) + (hadCr ? '\\r' : '');
        }
        final updated = lines.join('\\n');
        final temp = File(file.path + '.game-translator.tmp');
        if (await temp.exists()) await temp.delete();
        prepared.add((file: file, original: original, temp: temp));
        await temp.writeAsString(updated, encoding: utf8, flush: true);
        await temp.readAsString(encoding: utf8);
      }

      if (createBackup) {
        for (final item in prepared) {
          final backup = File(item.file.path + '.game-translator.bak');
          if (!await backup.exists()) await backup.writeAsString(item.original, encoding: utf8, flush: true);
        }
      }
      for (final item in prepared) {
        await item.temp.rename(item.file.path);
      }
    } finally {
      for (final item in prepared) {
        if (await item.temp.exists()) await item.temp.delete();
      }
    }
  }
  int _findSeparator(String line) {
    for (var i = 0; i < line.length; i++) {
      if (line[i] != '=') continue;
      var backslashes = 0;
      for (var j = i - 1; j >= 0 && line[j] == r'\' ; j--) {
        backslashes++;
      }
      if (backslashes.isEven) return i;
    }
    return -1;
  }

  String _decode(String value) => value
      .replaceAll(r'\n', '\n')
      .replaceAll(r'\r', '\r')
      .replaceAll(r'\=', '=')
      .replaceAll(r'\\', r'\');

  String _encode(String value) => value
      .replaceAll(r'\', r'\\')
      .replaceAll('=', r'\=')
      .replaceAll('\n', r'\n')
      .replaceAll('\r', r'\r');

  /// Creates a standalone XUnity translation file in the selected language
  /// folder. Existing files are backed up before replacement.
  Future<File> exportTranslations(
    String directoryUri,
    String targetLanguage,
    List<TranslationEntry> entries,
  ) async {
    final output = File(p.join(
      directoryUri, 'BepInEx', 'Translation', targetLanguage, 'Text',
      '_GameTranslator-Export.txt',
    ));
    await output.parent.create(recursive: true);
    if (await output.exists()) {
      final backup = File('${output.path}.game-translator.bak');
      if (!await backup.exists()) await output.copy(backup.path);
    }
    final rows = <String>['// GameTranslator-AI export'];
    final seen = <String>{};
    for (final entry in entries.where((e) => e.target?.isNotEmpty == true)) {
      if (!seen.add(entry.source)) continue;
      rows.add('${_encode(entry.source)}=${_encode(entry.target!)}');
    }
    final temp = File('${output.path}.tmp');
    await temp.writeAsString('${rows.join('\n')}\n', encoding: utf8, flush: true);
    await temp.rename(output.path);
    return output;
  }
}

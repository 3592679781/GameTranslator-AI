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
  Future<bool> detect(String root) async {
    for (final marker in [
      'UnityCrashHandler64.exe', 'UnityCrashHandler64', 'UnityPlayer.dll',
      'GameAssembly.dll', 'globalgamemanagers',
    ]) {
      if (await File(p.join(root, marker)).exists()) return true;
    }
    for (final directory in _translationRoots(root)) {
      if (await directory.exists()) return true;
    }
    return false;
  }

  @override
  Future<List<TranslationEntry>> extract(String root) async {
    final result = <TranslationEntry>[];
    final seen = <String>{};
    for (final directory in _translationRoots(root)) {
      if (!await directory.exists()) continue;
      await for (final entity in directory.list(recursive: true, followLinks: false)) {
        if (entity is! File || !entity.path.toLowerCase().endsWith('.txt')) continue;
        final name = p.basename(entity.path).toLowerCase();
        if (name == '_substitutions.txt' || name == '_preprocessors.txt') continue;
        final relative = p.normalize(p.relative(entity.path, from: root));
        if (!seen.add(relative)) continue;
        final content = await entity.readAsString(encoding: utf8);
        final lines = _splitLines(content);
        for (var i = 0; i < lines.length; i++) {
          final line = _withoutNewline(lines[i]);
          if (line.trim().isEmpty || line.trimLeft().startsWith('//')) continue;
          final split = _findSeparator(line);
          if (split <= 0) continue;
          final source = _decode(line.substring(0, split));
          if (source.trim().isEmpty) continue;
          final locator = 'line:' + (i + 1).toString();
          result.add(TranslationEntry(
            id: sha1.convert(utf8.encode('xunity|' + relative + '|' + locator)).toString(),
            file: relative,
            locator: locator,
            source: source,
            context: 'XUnity translation cache',
          ));
        }
      }
    }
    return result;
  }

  @override
  Future<void> apply(String root, List<TranslationEntry> entries, {
    required bool createBackup,
    String? targetLanguage,
  }) async {
    final grouped = <String, List<TranslationEntry>>{};
    for (final entry in entries.where((e) => e.target?.isNotEmpty == true)) {
      _validateRelativePath(entry.file);
      grouped.putIfAbsent(entry.file, () => []).add(entry);
    }

    final staged = <({File file, String content, String original})>[];
    for (final group in grouped.entries) {
      final file = File(p.join(root, group.key));
      if (!await file.exists()) throw FormatException('XUnity 缓存文件不存在：' + group.key);
      final original = await file.readAsString(encoding: utf8);
      final lines = _splitLines(original);
      final used = <int>{};
      for (final entry in group.value) {
        final match = RegExp(r'^line:(\d+)$').firstMatch(entry.locator);
        if (match == null) throw FormatException('XUnity 定位信息无效：' + entry.locator);
        final index = int.parse(match.group(1)!) - 1;
        if (index < 0 || index >= lines.length || !used.add(index)) {
          throw FormatException('XUnity 行号越界或重复：' + entry.locator);
        }
        final line = _withoutNewline(lines[index]);
        final split = _findSeparator(line);
        if (split <= 0) throw FormatException('XUnity 行格式已变化：' + entry.locator);
        if (_decode(line.substring(0, split)) != entry.source) {
          throw FormatException('XUnity 原文已变化，拒绝覆盖：' + entry.source);
        }
        lines[index] = line.substring(0, split + 1) + _encode(entry.target! ) + _lineEnding(lines[index]);
      }
      staged.add((file: file, content: lines.join(), original: original));
    }

    // Every file has passed source/locator checks before any replacement begins.
    for (final item in staged) {
      final backup = File(item.file.path + '.game-translator.bak');
      if (createBackup && !await backup.exists()) {
        await backup.writeAsString(item.original, encoding: utf8, flush: true);
      }
      final temp = File(item.file.path + '.game-translator.tmp');
      await temp.writeAsString(item.content, encoding: utf8, flush: true);
      await temp.readAsString(encoding: utf8);
      if (await File(item.file.path).exists()) await File(item.file.path).delete();
      await temp.rename(item.file.path);
    }
  }

  List<String> _splitLines(String value) {
    final lines = <String>[];
    var start = 0;
    for (var i = 0; i < value.length; i++) {
      if (value[i] == '\n') {
        lines.add(value.substring(start, i + 1));
        start = i + 1;
      }
    }
    if (start < value.length) lines.add(value.substring(start));
    return lines;
  }

  String _withoutNewline(String line) =>
      line.endsWith('\r\n') ? line.substring(0, line.length - 2) :
      line.endsWith('\n') ? line.substring(0, line.length - 1) : line;

  String _lineEnding(String line) =>
      line.endsWith('\r\n') ? '\r\n' : line.endsWith('\n') ? '\n' : '';

  int _findSeparator(String line) {
    for (var i = 0; i < line.length; i++) {
      if (line[i] != '=') continue;
      var slashes = 0;
      for (var j = i - 1; j >= 0 && line[j] == r'\'; j--) {
        slashes++;
      }
      if (slashes.isEven) return i;
    }
    return -1;
  }

  /// Decode XUnity's escaped translation-line format in one pass.
  ///
  /// A one-pass decoder is important: replacing \\n before \\\\ would
  /// otherwise turn a literal backslash followed by "n" into a newline.
  String _decode(String value) {
    final output = StringBuffer();
    for (var i = 0; i < value.length; i++) {
      final char = value[i];
      if (char != r'\\' || i + 1 >= value.length) {
        output.write(char);
        continue;
      }
      final next = value[++i];
      switch (next) {
        case 'n':
          output.write('\\n');
          break;
        case 'r':
          output.write('\\r');
          break;
        case '=':
          output.write('=');
          break;
        case r'\\':
          output.write(r'\\');
          break;
        default:
          // Preserve unknown escapes instead of silently dropping data.
          output
            ..write(r'\\')
            ..write(next);
      }
    }
    return output.toString();
  }

  String _encode(String value) {
    final output = StringBuffer();
    for (final char in value.split('')) {
      switch (char) {
        case r'\\':
          output.write(r'\\\\');
          break;
        case '=':
          output.write(r'\\=');
          break;
        case '\\n':
          output.write(r'\\n');
          break;
        case '\\r':
          output.write(r'\\r');
          break;
        default:
          output.write(char);
      }
    }
    return output.toString();
  }

  void _validateRelativePath(String value) {
    final normalized = p.normalize(value);
    if (p.isAbsolute(normalized) || normalized == '..' ||
        normalized.startsWith('..' + p.separator)) {
      throw FormatException('拒绝越界的 XUnity 文件路径：' + value);
    }
  }

  Future<File> exportTranslations(String root, String targetLanguage,
      List<TranslationEntry> entries) async {
    if (targetLanguage.trim().isEmpty || targetLanguage.contains('/') ||
        targetLanguage.contains(r'\') || targetLanguage == '.' || targetLanguage == '..') {
      throw FormatException('XUnity 目标语言目录名无效');
    }
    final output = File(p.join(root, 'BepInEx', 'Translation', targetLanguage,
        'Text', '_GameTranslator-Export.txt'));
    await output.parent.create(recursive: true);
    final rows = <String>['// GameTranslator-AI export'];
    final seen = <String>{};
    for (final entry in entries.where((e) => e.target?.isNotEmpty == true)) {
      if (seen.add(entry.source)) {
        rows.add(_encode(entry.source) + '=' + _encode(entry.target!));
      }
    }
    final temp = File(output.path + '.tmp');
    await temp.writeAsString(rows.join('\n') + '\n', encoding: utf8, flush: true);
    if (await output.exists()) {
      final backup = File(output.path + '.game-translator.bak');
      if (!await backup.exists()) await output.copy(backup.path);
      await output.delete();
    }
    await temp.rename(output.path);
    return output;
  }
}

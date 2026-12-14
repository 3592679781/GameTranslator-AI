import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import '../../core/models/entry.dart';
import '../engine_adapter.dart';

class XUnityAdapter implements EngineAdapter {
  @override
  String get id => 'xunity';
  @override
  String get displayName => 'Unity（XUnity.AutoTranslator）';

  Future<List<Directory>> _translationRoots(String root) async {
    final roots = <Directory>[
      Directory(p.join(root, 'BepInEx', 'Translation')),
      Directory(p.join(root, 'BepInEx', 'config', 'Translation')),
      Directory(p.join(root, 'AutoTranslator', 'Translation')),
      Directory(p.join(root, 'Plugins', 'Translation')),
      Directory(p.join(root, 'UnityInjector', 'Config', 'Translation')),
      Directory(p.join(root, 'Translation')),
    ];

    // XUnity allows the cache directory to be customized in its [Files]
    // configuration section. Resolve the common {Lang} placeholder so games
    // using a non-default cache folder can still be imported.
    final configs = [
      File(p.join(root, 'BepInEx', 'config', 'AutoTranslatorConfig.ini')),
      File(p.join(root, 'AutoTranslatorConfig.ini')),
    ];
    for (final config in configs) {
      if (!await config.exists()) continue;
      final values = await config.readAsLines();
      var section = '';
      var language = 'en';
      String? directory;
      for (final raw in values) {
        final line = raw.trim();
        if (line.isEmpty || line.startsWith(';') || line.startsWith('#')) continue;
        if (line.startsWith('[') && line.endsWith(']')) {
          section = line.substring(1, line.length - 1).toLowerCase();
          continue;
        }
        final separator = line.indexOf('=');
        if (separator <= 0) continue;
        final key = line.substring(0, separator).trim().toLowerCase();
        final value = line.substring(separator + 1).split(';').first.trim();
        if (section == 'general' && key == 'language' && value.isNotEmpty) {
          language = value;
        } else if (section == 'files' && key == 'directory' && value.isNotEmpty) {
          directory = value;
        }
      }
      if (directory == null) continue;
      final configuredDirectory = directory;
      final expanded = configuredDirectory
          .replaceAll(String.fromCharCode(92), p.separator)
          .replaceAll('/', p.separator)
          .replaceAll('{Lang}', language)
          .replaceAll('{lang}', language);
      final normalized = p.normalize(expanded);
      if (p.isAbsolute(normalized) || normalized == '..' ||
          normalized.startsWith('..' + p.separator)) continue;
      roots.add(Directory(p.join(root, normalized)));
    }
    final unique = <String>{};
    return roots.where((dir) => unique.add(p.normalize(dir.path))).toList();
  }

  @override
  Future<bool> detect(String root) async {
    for (final marker in [
      'UnityCrashHandler64.exe', 'UnityCrashHandler64', 'UnityPlayer.dll',
      'GameAssembly.dll', 'globalgamemanagers',
    ]) {
      if (await File(p.join(root, marker)).exists()) return true;
    }
    for (final directory in await _translationRoots(root)) {
      if (await directory.exists()) return true;
    }
    return false;
  }

  @override
  Future<List<TranslationEntry>> extract(String root) async {
    final result = <TranslationEntry>[];
    final seen = <String>{};
    for (final directory in await _translationRoots(root)) {
      if (!await directory.exists()) continue;
      await for (final entity in directory.list(recursive: true, followLinks: false)) {
        if (entity is! File || (!entity.path.toLowerCase().endsWith('.txt') && !entity.path.toLowerCase().endsWith('.zip'))) continue;
        final name = p.basename(entity.path).toLowerCase();
        if (name == '_substitutions.txt' || name == '_preprocessors.txt') continue;
        final relative = p.normalize(p.relative(entity.path, from: root));
        if (!seen.add(relative)) continue;
        if (relative.toLowerCase().endsWith('.zip')) {
          final stat = await entity.stat();
          if (stat.size > 64 * 1024 * 1024) continue;
          final bytes = await entity.readAsBytes();
          final zip = ZipDecoder().decodeBytes(bytes, verify: true, throwOnError: true);
          for (final archived in zip) {
            if (!archived.isFile || !archived.name.toLowerCase().endsWith('.txt')) continue;
            final archivedName = p.posix.normalize(archived.name.replaceAll('\\\\', '/'));
            if (archivedName.startsWith('../') || archivedName == '..' || p.posix.isAbsolute(archivedName)) continue;
            final baseName = p.posix.basename(archivedName).toLowerCase();
            if (baseName == '_substitutions.txt' || baseName == '_preprocessors.txt') continue;
            final contentBytes = archived.content as List<int>;
            if (contentBytes.length > 8 * 1024 * 1024) continue;
            final content = utf8.decode(contentBytes, allowMalformed: true);
            final lines = _splitLines(content);
            for (var i = 0; i < lines.length; i++) {
              final line = _withoutNewline(lines[i]);
              if (line.trim().isEmpty || line.trimLeft().startsWith('//')) continue;
              final split = _findSeparator(line);
              if (split <= 0) continue;
              final source = _decode(line.substring(0, split));
              if (source.trim().isEmpty) continue;
              final locator = 'zip:' + archivedName + '|line:' + (i + 1).toString();
              result.add(TranslationEntry(
                id: sha1.convert(utf8.encode('xunity|' + relative + '|' + locator)).toString(),
                file: relative,
                locator: locator,
                source: source,
                context: 'XUnity ZIP translation package',
              ));
            }
          }
          continue;
        }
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

    final zipGroups = <String, List<TranslationEntry>>{};
    for (final group in grouped.entries.toList()) {
      final zipEntries = group.value
          .where((entry) => entry.locator.startsWith('zip:'))
          .toList();
      if (zipEntries.isNotEmpty) {
        if (zipEntries.length != group.value.length) {
          throw FormatException('XUnity 普通缓存与 ZIP 定位不能混合写入：' + group.key);
        }
        zipGroups[group.key] = zipEntries;
        grouped.remove(group.key);
      }
    }

    final stagedZips = <({File file, List<int> bytes, List<int> original})>[];
    for (final group in zipGroups.entries) {
      final file = File(p.join(root, group.key));
      if (!await file.exists()) {
        throw FormatException('XUnity ZIP 文件不存在：' + group.key);
      }
      final original = await file.readAsBytes();
      if (original.length > 64 * 1024 * 1024) {
        throw FormatException('XUnity ZIP 文件过大，拒绝在内存中重写：' + group.key);
      }
      final zip = ZipDecoder().decodeBytes(original, verify: true, throwOnError: true);
      final replacements = <String, Map<int, TranslationEntry>>{};
      for (final entry in group.value) {
        final match = RegExp(r'^zip:(.+)\|line:(\d+)$').firstMatch(entry.locator);
        if (match == null) {
          throw FormatException('XUnity ZIP 定位无效：' + entry.locator);
        }
        final name = p.posix.normalize(match.group(1)!);
        final line = int.parse(match.group(2)!) - 1;
        if (name.startsWith('../') || name == '..' ||
            p.posix.isAbsolute(name) || line < 0) {
          throw FormatException('XUnity ZIP 定位越界：' + entry.locator);
        }
        final byLine = replacements.putIfAbsent(
          name, () => <int, TranslationEntry>{});
        if (byLine.containsKey(line)) {
          throw FormatException('XUnity ZIP 定位重复：' + entry.locator);
        }
        byLine[line] = entry;
      }

      final rewritten = Archive();
      final foundNames = <String>{};
      for (final archived in zip) {
        final byLine = replacements[archived.name];
        if (byLine == null) {
          rewritten.add(archived);
          continue;
        }
        foundNames.add(archived.name);
        if (!archived.isFile) {
          throw FormatException('XUnity ZIP 条目不是文件：' + archived.name);
        }
        final content = utf8.decode(
          archived.content as List<int>, allowMalformed: true);
        final lines = _splitLines(content);
        for (final item in byLine.entries) {
          if (item.key >= lines.length) {
            throw FormatException('XUnity ZIP 行号越界：' + archived.name);
          }
          final line = _withoutNewline(lines[item.key]);
          final split = _findSeparator(line);
          if (split <= 0 ||
              _decode(line.substring(0, split)) != item.value.source) {
            throw FormatException('XUnity ZIP 原文已变化，拒绝覆盖：' + item.value.source);
          }
          lines[item.key] = line.substring(0, split + 1) +
              _encode(item.value.target!) + _lineEnding(lines[item.key]);
        }
        final replacement = ArchiveFile.bytes(
          archived.name, utf8.encode(lines.join()))
          ..mode = archived.mode
          ..lastModTime = archived.lastModTime
          ..comment = archived.comment;
        rewritten.add(replacement);
      }
      if (foundNames.length != replacements.length) {
        throw FormatException('XUnity ZIP 内部条目不存在：' + group.key);
      }
      stagedZips.add((
        file: file,
        bytes: ZipEncoder().encodeBytes(rewritten),
        original: original,
      ));
    }

    final staged = <({File file, String content, String original})>[];
    for (final group in grouped.entries) {
      final file = File(p.join(root, group.key));
      if (!await file.exists()) {
        throw FormatException('XUnity 缓存文件不存在：' + group.key);
      }
      final original = await file.readAsString(encoding: utf8);
      final lines = _splitLines(original);
      final used = <int>{};
      for (final entry in group.value) {
        final match = RegExp(r'^line:(\d+)$').firstMatch(entry.locator);
        if (match == null) {
          throw FormatException('XUnity 定位信息无效：' + entry.locator);
        }
        final index = int.parse(match.group(1)!) - 1;
        if (index < 0 || index >= lines.length || !used.add(index)) {
          throw FormatException('XUnity 行号越界或重复：' + entry.locator);
        }
        final line = _withoutNewline(lines[index]);
        final split = _findSeparator(line);
        if (split <= 0) {
          throw FormatException('XUnity 行格式已变化：' + entry.locator);
        }
        if (_decode(line.substring(0, split)) != entry.source) {
          throw FormatException('XUnity 原文已变化，拒绝覆盖：' + entry.source);
        }
        lines[index] = line.substring(0, split + 1) +
            _encode(entry.target!) + _lineEnding(lines[index]);
      }
      staged.add((file: file, content: lines.join(), original: original));
    }

    // All files are validated and staged before any replacement begins.
    for (final item in stagedZips) {
      final backup = File(item.file.path + '.game-translator.bak');
      if (createBackup && !await backup.exists()) {
        await backup.writeAsBytes(item.original, flush: true);
      }
      final temp = File(item.file.path + '.game-translator.tmp');
      await temp.writeAsBytes(item.bytes, flush: true);
      ZipDecoder().decodeBytes(
        await temp.readAsBytes(), verify: true, throwOnError: true);
      await temp.rename(item.file.path);
    }
    for (final item in staged) {
      final backup = File(item.file.path + '.game-translator.bak');
      if (createBackup && !await backup.exists()) {
        await backup.writeAsString(item.original, encoding: utf8, flush: true);
      }
      final temp = File(item.file.path + '.game-translator.tmp');
      await temp.writeAsString(item.content, encoding: utf8, flush: true);
      await temp.readAsString(encoding: utf8);
      if (await File(item.file.path).exists()) {
        await File(item.file.path).delete();
      }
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
).firstMatch(entry.locator);
        if (match == null) throw FormatException('XUnity ZIP 定位无效：' + entry.locator);
        final name = p.posix.normalize(match.group(1)!);
        final line = int.parse(match.group(2)!) - 1;
        if (name.startsWith('../') || name == '..' || p.posix.isAbsolute(name) || line < 0) {
          throw FormatException('XUnity ZIP 定位越界：' + entry.locator);
        }
        final byLine = replacements.putIfAbsent(name, () => <int, TranslationEntry>{});
        if (byLine.containsKey(line)) throw FormatException('XUnity ZIP 定位重复：' + entry.locator);
        byLine[line] = entry;
      }
      final rewritten = Archive();
      for (final archived in zip) {
        final byLine = replacements[archived.name];
        if (byLine == null) {
          rewritten.add(archived);
          continue;
        }
        if (!archived.isFile) throw FormatException('XUnity ZIP 条目不是文件：' + archived.name);
        final content = utf8.decode(archived.content as List<int>, allowMalformed: true);
        final lines = _splitLines(content);
        for (final item in byLine.entries) {
          if (item.key >= lines.length) throw FormatException('XUnity ZIP 行号越界：' + archived.name);
          final line = _withoutNewline(lines[item.key]);
          final split = _findSeparator(line);
          if (split <= 0 || _decode(line.substring(0, split)) != item.value.source) {
            throw FormatException('XUnity ZIP 原文已变化，拒绝覆盖：' + item.value.source);
          }
          lines[item.key] = line.substring(0, split + 1) + _encode(item.value.target!) + _lineEnding(lines[item.key]);
        }
        final replacement = ArchiveFile.bytes(archived.name, utf8.encode(lines.join()))
          ..mode = archived.mode
          ..lastModTime = archived.lastModTime
          ..comment = archived.comment;
        rewritten.add(replacement);
      }
      if (replacements.keys.any((name) => !zip.any((entry) => entry.name == name))) {
        throw FormatException('XUnity ZIP 内部条目不存在：' + group.key);
      }
      stagedZips.add((file: file, bytes: ZipEncoder().encodeBytes(rewritten), original: original));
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

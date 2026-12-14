import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import '../../core/models/entry.dart';
import '../engine_adapter.dart';

/// Parses Ren'Py translation string pairs while preserving unrelated script text.
class RenpyAdapter implements EngineAdapter {
  @override
  String get id => 'renpy';

  @override
  String get displayName => 'Ren\'Py';

  @override
  Future<bool> detect(String directoryUri) async {
    final game = Directory(p.join(directoryUri, 'game'));
    final root = await game.exists() ? game : Directory(directoryUri);
    if (!await root.exists()) return false;
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is File && entity.path.toLowerCase().endsWith('.rpy')) {
        final parts = p.split(p.relative(entity.path, from: root.path)).map((v) => v.toLowerCase());
        if (parts.contains('tl')) return true;
      }
    }
    return false;
  }

  @override
  Future<List<TranslationEntry>> extract(String directoryUri) async {
    final game = Directory(p.join(directoryUri, 'game'));
    final root = await game.exists() ? game : Directory(directoryUri);
    final entries = <TranslationEntry>[];
    if (!await root.exists()) return entries;

    await for (final entity in root.list(recursive: true)) {
      if (entity is! File || !entity.path.toLowerCase().endsWith('.rpy')) continue;
      final relativeToGame = p.relative(entity.path, from: root.path);
      if (!p.split(relativeToGame).map((v) => v.toLowerCase()).contains('tl')) continue;
      final lines = await entity.readAsLines();
      final relative = p.relative(entity.path, from: directoryUri);
      _QuotedText? oldText;

      for (var i = 0; i < lines.length; i++) {
        if (lines[i].trimLeft().startsWith('translate ')) oldText = null;
        final keyword = _keyword(lines[i]);
        if (keyword == null) continue;
        final parsed = _readQuoted(lines, i);
        if (parsed == null) continue;

        if (keyword == 'old') {
          oldText = parsed;
        } else if (oldText != null) {
          final locator = 'new:${parsed.startLine + 1}-${parsed.endLine + 1}';
          final id = sha1.convert(utf8.encode('renpy|$relative|$locator')).toString();
          entries.add(TranslationEntry(
            id: id,
            file: relative,
            locator: locator,
            source: oldText.value,
            context: 'Ren\'Py translation strings',
          ));
          oldText = null;
        }
        i = parsed.endLine;
      }
    }
    return entries;
  }

  int _locatorStart(String locator) {
    final match = RegExp(r'^new:(\\d+)-(\\d+)
      RegExp(r'^\s*(old|new)\s+').firstMatch(line)?.group(1);

  _QuotedText? _readQuoted(List<String> lines, int start) {
    final match = RegExp(r'^\s*(old|new)\s+').firstMatch(lines[start]);
    if (match == null) return null;
    final rest = lines[start].substring(match.end).trimLeft();
    final leading = lines[start].substring(match.end).length - rest.length;
    final prefix = lines[start].substring(0, match.end + leading);
    final delimiter = rest.startsWith('"""')
        ? '"""'
        : rest.startsWith("'''")
            ? "'''"
            : rest.startsWith('"')
                ? '"'
                : rest.startsWith("'")
                    ? "'"
                    : null;
    if (delimiter == null) return null;

    final firstContent = rest.substring(delimiter.length);
    if (delimiter.length == 1) {
      final close = _findClosing(firstContent, delimiter);
      if (close < 0) return null;
      return _QuotedText(
        value: _unescape(firstContent.substring(0, close)),
        startLine: start,
        endLine: start,
        prefix: prefix + delimiter,
        suffix: firstContent.substring(close + 1),
        delimiter: delimiter,
      );
    }

    final buffer = StringBuffer();
    for (var lineIndex = start; lineIndex < lines.length; lineIndex++) {
      final current = lineIndex == start ? firstContent : lines[lineIndex];
      final close = _findClosing(current, delimiter);
      if (close >= 0) {
        if (buffer.isNotEmpty) buffer.write('\n');
        buffer.write(current.substring(0, close));
        return _QuotedText(
          value: _unescape(buffer.toString()),
          startLine: start,
          endLine: lineIndex,
          prefix: prefix + delimiter,
          suffix: current.substring(close + delimiter.length),
          delimiter: delimiter,
        );
      }
      if (buffer.isNotEmpty) buffer.write('\n');
      buffer.write(current);
    }
    return null;
  }

  int _findClosing(String value, String delimiter) {
    for (var i = 0; i <= value.length - delimiter.length; i++) {
      if (!value.startsWith(delimiter, i)) continue;
      var slashes = 0;
      for (var j = i - 1; j >= 0 && value[j] == r'\' ; j--) {
        slashes++;
      }
      if (slashes.isEven) return i;
    }
    return -1;
  }

  String _unescape(String value) => value
      .replaceAll(r'\n', '\n')
      .replaceAll(r'\r', '\r')
      .replaceAll(r'\t', '\t')
      .replaceAll(r'\"', '"')
      .replaceAll(r"\'", "'")
      .replaceAll(r'\\', r'\');

  String _escape(String value, String delimiter) {
    var result = value.replaceAll(r'\', r'\\');
    if (delimiter.length == 1) {
      result = result
          .replaceAll('\n', r'\n')
          .replaceAll('\r', r'\r')
          .replaceAll('\t', r'\t');
      if (delimiter == '"') result = result.replaceAll('"', r'\"');
      if (delimiter == "'") result = result.replaceAll("'", r"\'");
    } else {
      result = result.replaceAll(delimiter, '\\$delimiter');
    }
    return result;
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
      grouped.putIfAbsent(entry.file, () => []).add(entry);
    }

    for (final group in grouped.entries) {
      final file = File(p.join(directoryUri, group.key));
      if (!await file.exists()) throw FileSystemException('Ren\'Py 文件不存在', file.path);
      final backup = File('${file.path}.game-translator.bak');
      if (createBackup && !await backup.exists()) await file.copy(backup.path);
      final lines = await file.readAsLines();

      // Apply from bottom to top so multiline replacements cannot shift
      // the line locators of entries that appear later in the script.
      final orderedEntries = [...group.value]
        ..sort((a, b) => _locatorStart(b.locator).compareTo(_locatorStart(a.locator)));
      for (final entry in orderedEntries) {
        final match = RegExp(r'^new:(\d+)-(\d+)$').firstMatch(entry.locator);
        if (match == null) throw FormatException('无效的 Ren\'Py 定位符: ${entry.locator}');
        final start = int.parse(match.group(1)!) - 1;
        final end = int.parse(match.group(2)!) - 1;
        if (start < 0 || end < start || end >= lines.length) {
          throw FormatException('Ren\'Py 行号越界: ${entry.locator}');
        }
        final parsed = _readQuoted(lines, start);
        if (parsed == null || parsed.endLine != end || _keyword(lines[start]) != 'new') {
          throw FormatException('Ren\'Py 文件结构已变化，请重新提取: ${entry.locator}');
        }

        final escaped = _escape(entry.target!, parsed.delimiter);
        final replacement = parsed.delimiter.length == 1
            ? ['${parsed.prefix}$escaped${parsed.delimiter}${parsed.suffix}']
            : ('${parsed.prefix}$escaped${parsed.delimiter}${parsed.suffix}').split('\n');
        lines.replaceRange(start, end + 1, replacement);
      }

      final temp = File('${file.path}.game-translator.tmp');
      await temp.writeAsString('${lines.join('\n')}\n', encoding: utf8, flush: true);
      await temp.readAsLines();
      await temp.rename(file.path);
    }
  }
}

class _QuotedText {
  const _QuotedText({
    required this.value,
    required this.startLine,
    required this.endLine,
    required this.prefix,
    required this.suffix,
    required this.delimiter,
  });

  final String value;
  final int startLine;
  final int endLine;
  final String prefix;
  final String suffix;
  final String delimiter;
}
).firstMatch(locator);
    if (match == null) throw FormatException('无效的 Ren\\'Py 定位符: $locator');
    return int.parse(match.group(1)!);
  }

  String? _keyword(String line) =>
      RegExp(r'^\s*(old|new)\s+').firstMatch(line)?.group(1);

  _QuotedText? _readQuoted(List<String> lines, int start) {
    final match = RegExp(r'^\s*(old|new)\s+').firstMatch(lines[start]);
    if (match == null) return null;
    final rest = lines[start].substring(match.end).trimLeft();
    final leading = lines[start].substring(match.end).length - rest.length;
    final prefix = lines[start].substring(0, match.end + leading);
    final delimiter = rest.startsWith('"""')
        ? '"""'
        : rest.startsWith("'''")
            ? "'''"
            : rest.startsWith('"')
                ? '"'
                : rest.startsWith("'")
                    ? "'"
                    : null;
    if (delimiter == null) return null;

    final firstContent = rest.substring(delimiter.length);
    if (delimiter.length == 1) {
      final close = _findClosing(firstContent, delimiter);
      if (close < 0) return null;
      return _QuotedText(
        value: _unescape(firstContent.substring(0, close)),
        startLine: start,
        endLine: start,
        prefix: prefix + delimiter,
        suffix: firstContent.substring(close + 1),
        delimiter: delimiter,
      );
    }

    final buffer = StringBuffer();
    for (var lineIndex = start; lineIndex < lines.length; lineIndex++) {
      final current = lineIndex == start ? firstContent : lines[lineIndex];
      final close = _findClosing(current, delimiter);
      if (close >= 0) {
        if (buffer.isNotEmpty) buffer.write('\n');
        buffer.write(current.substring(0, close));
        return _QuotedText(
          value: _unescape(buffer.toString()),
          startLine: start,
          endLine: lineIndex,
          prefix: prefix + delimiter,
          suffix: current.substring(close + delimiter.length),
          delimiter: delimiter,
        );
      }
      if (buffer.isNotEmpty) buffer.write('\n');
      buffer.write(current);
    }
    return null;
  }

  int _findClosing(String value, String delimiter) {
    for (var i = 0; i <= value.length - delimiter.length; i++) {
      if (!value.startsWith(delimiter, i)) continue;
      var slashes = 0;
      for (var j = i - 1; j >= 0 && value[j] == r'\' ; j--) {
        slashes++;
      }
      if (slashes.isEven) return i;
    }
    return -1;
  }

  String _unescape(String value) => value
      .replaceAll(r'\n', '\n')
      .replaceAll(r'\r', '\r')
      .replaceAll(r'\t', '\t')
      .replaceAll(r'\"', '"')
      .replaceAll(r"\'", "'")
      .replaceAll(r'\\', r'\');

  String _escape(String value, String delimiter) {
    var result = value.replaceAll(r'\', r'\\');
    if (delimiter.length == 1) {
      result = result
          .replaceAll('\n', r'\n')
          .replaceAll('\r', r'\r')
          .replaceAll('\t', r'\t');
      if (delimiter == '"') result = result.replaceAll('"', r'\"');
      if (delimiter == "'") result = result.replaceAll("'", r"\'");
    } else {
      result = result.replaceAll(delimiter, '\\$delimiter');
    }
    return result;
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
      grouped.putIfAbsent(entry.file, () => []).add(entry);
    }

    for (final group in grouped.entries) {
      final file = File(p.join(directoryUri, group.key));
      if (!await file.exists()) throw FileSystemException('Ren\'Py 文件不存在', file.path);
      final backup = File('${file.path}.game-translator.bak');
      if (createBackup && !await backup.exists()) await file.copy(backup.path);
      final lines = await file.readAsLines();

      // Apply from bottom to top so multiline replacements cannot shift
      // the line locators of entries that appear later in the script.
      final orderedEntries = [...group.value]
        ..sort((a, b) => _locatorStart(b.locator).compareTo(_locatorStart(a.locator)));
      for (final entry in orderedEntries) {
        final match = RegExp(r'^new:(\d+)-(\d+)$').firstMatch(entry.locator);
        if (match == null) throw FormatException('无效的 Ren\'Py 定位符: ${entry.locator}');
        final start = int.parse(match.group(1)!) - 1;
        final end = int.parse(match.group(2)!) - 1;
        if (start < 0 || end < start || end >= lines.length) {
          throw FormatException('Ren\'Py 行号越界: ${entry.locator}');
        }
        final parsed = _readQuoted(lines, start);
        if (parsed == null || parsed.endLine != end || _keyword(lines[start]) != 'new') {
          throw FormatException('Ren\'Py 文件结构已变化，请重新提取: ${entry.locator}');
        }

        final escaped = _escape(entry.target!, parsed.delimiter);
        final replacement = parsed.delimiter.length == 1
            ? ['${parsed.prefix}$escaped${parsed.delimiter}${parsed.suffix}']
            : ('${parsed.prefix}$escaped${parsed.delimiter}${parsed.suffix}').split('\n');
        lines.replaceRange(start, end + 1, replacement);
      }

      final temp = File('${file.path}.game-translator.tmp');
      await temp.writeAsString('${lines.join('\n')}\n', encoding: utf8, flush: true);
      await temp.readAsLines();
      await temp.rename(file.path);
    }
  }
}

class _QuotedText {
  const _QuotedText({
    required this.value,
    required this.startLine,
    required this.endLine,
    required this.prefix,
    required this.suffix,
    required this.delimiter,
  });

  final String value;
  final int startLine;
  final int endLine;
  final String prefix;
  final String suffix;
  final String delimiter;
}

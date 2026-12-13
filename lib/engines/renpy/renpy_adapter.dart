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
  Future<bool> detect(String directoryUri) async =>
      await Directory(p.join(directoryUri, 'game', 'tl')).exists();

  @override
  Future<List<TranslationEntry>> extract(String directoryUri) async {
    final root = Directory(p.join(directoryUri, 'game', 'tl'));
    final entries = <TranslationEntry>[];
    if (!await root.exists()) return entries;

    await for (final entity in root.list(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.rpy')) continue;
      final lines = await entity.readAsLines();
      final relative = p.relative(entity.path, from: directoryUri);
      _QuotedText? oldText;
      var inTranslationBlock = false;

      for (var i = 0; i < lines.length; i++) {
        // Translation pairs are only valid inside generated translate blocks.
        // Python blocks can contain triple-quoted strings that resemble pairs.
        if (RegExp(r'^translate\\s+.+:').hasMatch(lines[i])) {
          oldText = null;
          inTranslationBlock = !RegExp(r'\\bpython:').hasMatch(lines[i]);
          continue;
        }
        if (!inTranslationBlock) continue;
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
            context: jsonEncode({'old': oldText.value, 'new': parsed.value}),
          ));
          oldText = null;
        }
        i = parsed.endLine;
      }
    }
    return entries;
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

    final prepared = <({File file, String original, String updated, File temp})>[];
    try {
      // Preflight and stage every file before creating any backup or replacing
      // an original. This prevents a stale locator in a later file from leaving
      // earlier files partially translated.
      for (final group in grouped.entries) {
        final relative = p.normalize(group.key);
        final gameTlPrefix = 'game${p.separator}tl${p.separator}';
        if (p.isAbsolute(relative) ||
            relative == '..' ||
            relative.startsWith('..${p.separator}') ||
            !relative.startsWith(gameTlPrefix) ||
            !relative.toLowerCase().endsWith('.rpy')) {
          throw FormatException('Ren\'Py 路径无效或不在 game/tl 中: ${group.key}');
        }

        final file = File(p.join(directoryUri, relative));
        if (!await file.exists()) {
          throw FileSystemException('Ren\'Py 文件不存在', file.path);
        }
        final original = await file.readAsString(encoding: utf8);
        final lineEnding = original.contains('\r\n') ? '\r\n' : '\n';
        final hasTrailingNewline =
            original.endsWith('\n') || original.endsWith('\r');
        final lines = const LineSplitter().convert(original);
        final seenLocators = <String>{};
        final plans = <({int start, int end, _QuotedText parsed, String target})>[];

        for (final entry in group.value) {
          if (!seenLocators.add(entry.locator)) {
            throw FormatException('Ren\'Py 定位符重复，拒绝写回: ${entry.locator}');
          }
          final match = RegExp(r'^new:(\d+)-(\d+)$').firstMatch(entry.locator);
          if (match == null) {
            throw FormatException('无效的 Ren\'Py 定位符: ${entry.locator}');
          }
          final startLine = int.parse(match.group(1)!) - 1;
          final endLine = int.parse(match.group(2)!) - 1;
          if (startLine < 0 || endLine < startLine || endLine >= lines.length) {
            throw FormatException('Ren\'Py 行号越界: ${entry.locator}');
          }
          final parsed = _readQuoted(lines, startLine);
          if (parsed == null ||
              parsed.endLine != endLine ||
              _keyword(lines[startLine]) != 'new') {
            throw FormatException('Ren\'Py 文件结构已变化，请重新提取: ${entry.locator}');
          }
          Map<String, dynamic> snapshot;
          try {
            snapshot = jsonDecode(entry.context ?? '') as Map<String, dynamic>;
          } catch (_) {
            throw FormatException('Ren\'Py 条目缺少原文快照，请重新提取: ${entry.locator}');
          }
          if (snapshot['old'] is! String ||
              snapshot['new'] is! String ||
              parsed.value != snapshot['new']) {
            throw FormatException('Ren\'Py 原译文已变化，拒绝覆盖: ${entry.locator}');
          }
          plans.add((
            start: startLine,
            end: endLine,
            parsed: parsed,
            target: entry.target!,
          ));
        }

        plans.sort((a, b) => b.start.compareTo(a.start));
        for (var i = 1; i < plans.length; i++) {
          if (plans[i - 1].start <= plans[i].end) {
            throw const FormatException('Ren\'Py 定位范围重叠，拒绝写回。');
          }
        }

        for (final plan in plans) {
          final escaped = _escape(plan.target, plan.parsed.delimiter);
          final replacement = plan.parsed.delimiter.length == 1
              ? ['${plan.parsed.prefix}${escaped}${plan.parsed.delimiter}${plan.parsed.suffix}']
              : ('${plan.parsed.prefix}${escaped}${plan.parsed.delimiter}${plan.parsed.suffix}')
                  .split('\n');
          lines.replaceRange(plan.start, plan.end + 1, replacement);
        }

        final updated = lines.join(lineEnding) +
            (hasTrailingNewline ? lineEnding : '');
        if (updated == original) continue;

        final temp = File('${file.path}.game-translator.tmp');
        prepared.add((
          file: file,
          original: original,
          updated: updated,
          temp: temp,
        ));
        await temp.writeAsString(updated, encoding: utf8, flush: true);
        final staged = await temp.readAsString(encoding: utf8);
        if (staged != updated) {
          throw FormatException('Ren\'Py 临时文件校验失败: ${group.key}');
        }
      }

      // All files are now validated and staged. Backups are created only after
      // the complete batch has passed preflight.
      if (createBackup) {
        for (final item in prepared) {
          final backup = File('${item.file.path}.game-translator.bak');
          if (!await backup.exists()) {
            await backup.writeAsString(item.original, encoding: utf8, flush: true);
          }
        }
      }

      for (final item in prepared) {
        await item.temp.rename(item.file.path);
      }
    } catch (_) {
      for (final item in prepared) {
        if (await item.temp.exists()) await item.temp.delete();
      }
      rethrow;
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
).hasMatch(lines[i])) {
          oldText = null;
          inTranslationBlock =
              !RegExp(r'\bpython\s*:\s*(?:#.*)?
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
            context: jsonEncode({'old': oldText.value, 'new': parsed.value}),
          ));
          oldText = null;
        }
        i = parsed.endLine;
      }
    }
    return entries;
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
      if (!await file.exists()) {
        throw FileSystemException('Ren\'Py 文件不存在', file.path);
      }
      final original = await file.readAsString(encoding: utf8);
      final lines = const LineSplitter().convert(original);
      final seenLocators = <String>{};
      final plans = <({int start, int end, _QuotedText parsed, String target})>[];

      // Validate all saved source snapshots against the untouched file first.
      for (final entry in group.value) {
        if (!seenLocators.add(entry.locator)) {
          throw FormatException('Ren\'Py 定位符重复，拒绝写回: ${entry.locator}');
        }
        final match = RegExp(r'^new:(\d+)-(\d+)$').firstMatch(entry.locator);
        if (match == null) {
          throw FormatException('无效的 Ren\'Py 定位符: ${entry.locator}');
        }
        final startLine = int.parse(match.group(1)!) - 1;
        final endLine = int.parse(match.group(2)!) - 1;
        if (startLine < 0 || endLine < startLine || endLine >= lines.length) {
          throw FormatException('Ren\'Py 行号越界: ${entry.locator}');
        }
        final parsed = _readQuoted(lines, startLine);
        if (parsed == null || parsed.endLine != endLine || _keyword(lines[startLine]) != 'new') {
          throw FormatException('Ren\'Py 文件结构已变化，请重新提取: ${entry.locator}');
        }
        Map<String, dynamic> snapshot;
        try {
          snapshot = jsonDecode(entry.context ?? '') as Map<String, dynamic>;
        } catch (_) {
          throw FormatException('Ren\'Py 条目缺少原文快照，请重新提取: ${entry.locator}');
        }
        if (snapshot['old'] is! String ||
            snapshot['new'] is! String ||
            parsed.value != snapshot['new']) {
          throw FormatException('Ren\'Py 原译文已变化，拒绝覆盖: ${entry.locator}');
        }
        plans.add((
          start: startLine,
          end: endLine,
          parsed: parsed,
          target: entry.target!,
        ));
      }

      plans.sort((a, b) => b.start.compareTo(a.start));
      for (var i = 1; i < plans.length; i++) {
        if (plans[i - 1].start <= plans[i].end) {
          throw const FormatException('Ren\'Py 定位范围重叠，拒绝写回。');
        }
      }

      // Apply from bottom to top so multiline replacements do not shift
      // the saved line numbers of entries that have not yet been replaced.
      for (final plan in plans) {
        final escaped = _escape(plan.target, plan.parsed.delimiter);
        final replacement = plan.parsed.delimiter.length == 1
            ? ['${plan.parsed.prefix}$escaped${plan.parsed.delimiter}${plan.parsed.suffix}']
            : ('${plan.parsed.prefix}$escaped${plan.parsed.delimiter}${plan.parsed.suffix}').split('\n');
        lines.replaceRange(plan.start, plan.end + 1, replacement);
      }

      final updated = '${lines.join('\n')}\n';
      if (updated == original) continue;
      if (createBackup) {
        final backup = File('${file.path}.game-translator.bak');
        if (!await backup.exists()) await file.copy(backup.path);
      }
      final temp = File('${file.path}.game-translator.tmp');
      try {
        await temp.writeAsString(updated, encoding: utf8, flush: true);
        await temp.readAsLines();
        await temp.rename(file.path);
      } finally {
        if (await temp.exists()) await temp.delete();
      }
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
).hasMatch(lines[i]);
          continue;
        }
        if (!inTranslationBlock) continue;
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
            context: jsonEncode({'old': oldText.value, 'new': parsed.value}),
          ));
          oldText = null;
        }
        i = parsed.endLine;
      }
    }
    return entries;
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
      if (!await file.exists()) {
        throw FileSystemException('Ren\'Py 文件不存在', file.path);
      }
      final original = await file.readAsString(encoding: utf8);
      final lines = const LineSplitter().convert(original);
      final seenLocators = <String>{};
      final plans = <({int start, int end, _QuotedText parsed, String target})>[];

      // Validate all saved source snapshots against the untouched file first.
      for (final entry in group.value) {
        if (!seenLocators.add(entry.locator)) {
          throw FormatException('Ren\'Py 定位符重复，拒绝写回: ${entry.locator}');
        }
        final match = RegExp(r'^new:(\d+)-(\d+)$').firstMatch(entry.locator);
        if (match == null) {
          throw FormatException('无效的 Ren\'Py 定位符: ${entry.locator}');
        }
        final startLine = int.parse(match.group(1)!) - 1;
        final endLine = int.parse(match.group(2)!) - 1;
        if (startLine < 0 || endLine < startLine || endLine >= lines.length) {
          throw FormatException('Ren\'Py 行号越界: ${entry.locator}');
        }
        final parsed = _readQuoted(lines, startLine);
        if (parsed == null || parsed.endLine != endLine || _keyword(lines[startLine]) != 'new') {
          throw FormatException('Ren\'Py 文件结构已变化，请重新提取: ${entry.locator}');
        }
        Map<String, dynamic> snapshot;
        try {
          snapshot = jsonDecode(entry.context ?? '') as Map<String, dynamic>;
        } catch (_) {
          throw FormatException('Ren\'Py 条目缺少原文快照，请重新提取: ${entry.locator}');
        }
        if (snapshot['old'] is! String ||
            snapshot['new'] is! String ||
            parsed.value != snapshot['new']) {
          throw FormatException('Ren\'Py 原译文已变化，拒绝覆盖: ${entry.locator}');
        }
        plans.add((
          start: startLine,
          end: endLine,
          parsed: parsed,
          target: entry.target!,
        ));
      }

      plans.sort((a, b) => b.start.compareTo(a.start));
      for (var i = 1; i < plans.length; i++) {
        if (plans[i - 1].start <= plans[i].end) {
          throw const FormatException('Ren\'Py 定位范围重叠，拒绝写回。');
        }
      }

      // Apply from bottom to top so multiline replacements do not shift
      // the saved line numbers of entries that have not yet been replaced.
      for (final plan in plans) {
        final escaped = _escape(plan.target, plan.parsed.delimiter);
        final replacement = plan.parsed.delimiter.length == 1
            ? ['${plan.parsed.prefix}$escaped${plan.parsed.delimiter}${plan.parsed.suffix}']
            : ('${plan.parsed.prefix}$escaped${plan.parsed.delimiter}${plan.parsed.suffix}').split('\n');
        lines.replaceRange(plan.start, plan.end + 1, replacement);
      }

      final updated = '${lines.join('\n')}\n';
      if (updated == original) continue;
      if (createBackup) {
        final backup = File('${file.path}.game-translator.bak');
        if (!await backup.exists()) await file.copy(backup.path);
      }
      final temp = File('${file.path}.game-translator.tmp');
      try {
        await temp.writeAsString(updated, encoding: utf8, flush: true);
        await temp.readAsLines();
        await temp.rename(file.path);
      } finally {
        if (await temp.exists()) await temp.delete();
      }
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

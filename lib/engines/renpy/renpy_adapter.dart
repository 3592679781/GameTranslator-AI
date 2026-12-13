import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import '../../core/models/entry.dart';
import '../engine_adapter.dart';

/// Parses official Ren'Py tl/<language> .rpy old/new string pairs.
class RenpyAdapter implements EngineAdapter {
  @override String get id => 'renpy';
  @override String get displayName => 'Ren\'Py';
  @override Future<bool> detect(String directoryUri) async => await Directory(p.join(directoryUri, 'game', 'tl')).exists();

  @override
  Future<List<TranslationEntry>> extract(String directoryUri) async {
    final root = Directory(p.join(directoryUri, 'game', 'tl'));
    final entries = <TranslationEntry>[];
    if (!await root.exists()) return entries;
    await for (final entity in root.list(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.rpy')) continue;
      final lines = await entity.readAsLines();
      String? oldText;
      for (var i=0;i<lines.length;i++) {
        if (lines[i].trimLeft().startsWith('translate ')) oldText = null;
        final oldMatch = RegExp(r"""^\s*old\s+"((?:\\.|[^"])*)"\s*(?:#.*)?$""").firstMatch(lines[i]);
        if (oldMatch != null) { oldText = oldMatch.group(1); continue; }
        final newMatch = RegExp(r"""^\s*new\s+"((?:\\.|[^"])*)"\s*(?:#.*)?$""").firstMatch(lines[i]);
        if (newMatch != null && oldText != null) {
          final source = _unescape(oldText);
          final locator = 'line:${i+1}';
          entries.add(TranslationEntry(id: sha1.convert(utf8.encode('renpy|${p.relative(entity.path, from: directoryUri)}|$locator')).toString(), file: p.relative(entity.path, from: directoryUri), locator: locator, source: source));
          oldText = null;
        }
      }
    }
    return entries;
  }

  @override
  Future<void> apply(String directoryUri, List<TranslationEntry> entries, {required bool createBackup}) async {
    final grouped = <String,List<TranslationEntry>>{};
    for (final e in entries.where((e) => e.target?.isNotEmpty == true)) { grouped.putIfAbsent(e.file, () => []).add(e); }
    for (final group in grouped.entries) {
      final file = File(p.join(directoryUri, group.key));
      final backup = File('${file.path}.game-translator.bak');
      if (createBackup && !await backup.exists()) await file.copy(backup.path);
      final lines = await file.readAsLines();
      for (final e in group.value) {
        final line = int.parse(e.locator.substring(5))-1;
        if (line < 0 || line >= lines.length) throw FormatException('Ren\'Py 行号越界: ${e.locator}');
        final expression = RegExp(r'new\s+"(?:\\.|[^"])*"');
        if (!expression.hasMatch(lines[line])) {
          throw FormatException('Ren\'Py new 字符串格式已变化: ${e.locator}');
        }
        lines[line] = lines[line].replaceFirst(expression, 'new "${_escape(e.target!)}"');
      }
      final temp = File('${file.path}.game-translator.tmp');
      await temp.writeAsString('${lines.join('\n')}\n', encoding: utf8, flush: true);
      await temp.readAsLines();
      await temp.rename(file.path);
    }
  }

  String _unescape(String value) => value.replaceAll('\\"', '"').replaceAll('\\\\', '\\');
  String _escape(String value) => value.replaceAll('\\', '\\\\').replaceAll('"', '\\"').replaceAll('\n', '\\n');
}

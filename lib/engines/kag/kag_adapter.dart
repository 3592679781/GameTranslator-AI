import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../core/models/entry.dart';
import '../engine_adapter.dart';

/// Conservative KAG/TyranoScript dialogue parser. Tags are exposed to the
/// translator as stable placeholders and restored byte-for-byte on write-back.
abstract class _KagAdapter implements EngineAdapter {
  _KagAdapter(this.id, this.displayName);
  @override
  final String id;
  @override
  final String displayName;

  bool _isTyranoRoot(String root) =>
      Directory(p.join(root, 'data', 'scenario')).existsSync();

  @override
  Future<bool> detect(String directoryUri) async {
    if (id == 'tyranoscript') {
      return await Directory(p.join(directoryUri, 'data', 'scenario')).exists();
    }
    if (_isTyranoRoot(directoryUri)) return false;
    if (await File(p.join(directoryUri, 'startup.tjs')).exists()) return true;
    await for (final entity in Directory(directoryUri).list(followLinks: false)) {
      if (entity is File && entity.path.toLowerCase().endsWith('.ks')) return true;
    }
    return false;
  }

  bool _include(String relative) {
    final normalized = relative.replaceAll('\\', '/');
    if (!normalized.toLowerCase().endsWith('.ks')) return false;
    if (id == 'tyranoscript') return normalized.startsWith('data/scenario/');
    return true;
  }

  @override
  Future<List<TranslationEntry>> extract(String directoryUri) async {
    final root = Directory(directoryUri);
    final result = <TranslationEntry>[];
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final relative = p.relative(entity.path, from: root.path);
      if (!_include(relative)) continue;
      final lines = await entity.readAsLines();
      var inScript = false;
      for (var i = 0; i < lines.length; i++) {
        final raw = lines[i];
        final trimmed = raw.trimLeft();
        final lower = trimmed.toLowerCase();
        if (RegExp(r'^\[(iscript|script)\b').hasMatch(lower) ||
            RegExp(r'^@(iscript|script)\b').hasMatch(lower)) {
          inScript = true;
          continue;
        }
        if (RegExp(r'^\[(endscript|endscript)\]').hasMatch(lower) ||
            RegExp(r'^@endscript\b').hasMatch(lower)) {
          inScript = false;
          continue;
        }
        if (inScript || trimmed.isEmpty || trimmed.startsWith(';') ||
            trimmed.startsWith('//') || trimmed.startsWith('*') ||
            trimmed.startsWith('@') || trimmed.startsWith('#')) continue;
        final protected = _protect(raw);
        if (protected.text.replaceAll(RegExp(r'⟦TAG_\d+⟧'), '').trim().isEmpty) continue;
        final locator = 'line:${i + 1}';
        result.add(TranslationEntry(
          id: sha1.convert(utf8.encode('$id|$relative|$locator')).toString(),
          file: relative,
          locator: locator,
          source: protected.text,
          context: '$displayName dialogue (tags are protected placeholders)',
        ));
      }
    }
    return result;
  }

  _ProtectedLine _protect(String line) {
    final tags = <String>[];
    final buffer = StringBuffer();
    var cursor = 0;
    final regex = RegExp(r'\[[^\]\r\n]*\]');
    for (final match in regex.allMatches(line)) {
      buffer.write(line.substring(cursor, match.start));
      final index = tags.length;
      tags.add(match.group(0)!);
      buffer.write('⟦TAG_$index⟧');
      cursor = match.end;
    }
    buffer.write(line.substring(cursor));
    return _ProtectedLine(buffer.toString(), tags);
  }

  String _restore(String translated, List<String> tags) {
    final matches = RegExp(r'⟦TAG_(\d+)⟧').allMatches(translated).toList();
    final indexes = matches.map((m) => int.parse(m.group(1)!)).toList();
    if (indexes.length != tags.length ||
        indexes.toSet().length != tags.length ||
        indexes.any((i) => i < 0 || i >= tags.length) ||
        indexes.join(',') != List.generate(tags.length, (i) => i).join(',')) {
      throw const FormatException('译文中的脚本标签占位符缺失、重复或顺序改变，已拒绝写回。');
    }
    var output = translated;
    for (var i = 0; i < tags.length; i++) {
      output = output.replaceFirst('⟦TAG_$i⟧', tags[i]);
    }
    return output;
  }

  @override
  Future<void> apply(String directoryUri, List<TranslationEntry> entries,
      {required bool createBackup, String? targetLanguage}) async {
    final grouped = <String, List<TranslationEntry>>{};
    for (final entry in entries.where((e) => e.target?.isNotEmpty == true)) {
      grouped.putIfAbsent(entry.file, () => []).add(entry);
    }

    final prepared = <({File file, String original, File temp})>[];
    try {
      for (final group in grouped.entries) {
        final file = File(p.join(directoryUri, group.key));
        if (!await file.exists()) throw FileSystemException('脚本文件不存在', group.key);
        final original = await file.readAsString();
        final lines = original.split('\\n');
        final seen = <String>{};
        for (final entry in group.value) {
          if (!seen.add(entry.locator)) {
            throw FormatException('KAG 定位符重复，拒绝写回: ${entry.locator}');
          }
          final match = RegExp(r'^line:(\\d+)$').firstMatch(entry.locator);
          if (match == null) throw FormatException('脚本定位信息无效: ${entry.locator}');
          final index = int.parse(match.group(1)!) - 1;
          if (index < 0 || index >= lines.length) throw FormatException('脚本行号越界: ${entry.locator}');
          final hadCr = lines[index].endsWith('\\r');
          final raw = hadCr ? lines[index].substring(0, lines[index].length - 1) : lines[index];
          final protected = _protect(raw);
          if (protected.text != entry.source) {
            throw FormatException('脚本原文或标签已变化，拒绝覆盖: ${entry.locator}');
          }
          final restored = _restore(entry.target!, protected.tags);
          lines[index] = hadCr ? '$restored\\r' : restored;
        }
        final updated = lines.join('\\n');
        if (updated == original) continue;
        final temp = File('${file.path}.game-translator.tmp');
        if (await temp.exists()) await temp.delete();
        prepared.add((file: file, original: original, temp: temp));
        await temp.writeAsString(updated, flush: true);
        await temp.readAsString();
      }

      if (createBackup) {
        for (final item in prepared) {
          final backup = File('${item.file.path}.game-translator.bak');
          if (!await backup.exists()) {
            await backup.writeAsString(item.original, flush: true);
          }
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
}

class TyranoScriptAdapter extends _KagAdapter {
  TyranoScriptAdapter() : super('tyranoscript', 'TyranoScript（KAG）');
}

class KirikiriAdapter extends _KagAdapter {
  KirikiriAdapter() : super('kirikiri', 'Kirikiri / KAG');
}

class _ProtectedLine {
  const _ProtectedLine(this.text, this.tags);
  final String text;
  final List<String> tags;
}

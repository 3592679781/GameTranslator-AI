import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../core/models/entry.dart';
import '../engine_adapter.dart';

/// Conservative parser for user-facing string properties in Godot text scenes/resources.
/// It deliberately avoids resource paths, identifiers, scripts and binary .translation/.mo files.
class GodotSceneTextAdapter implements EngineAdapter {
  static final RegExp _textProperty = RegExp(
    r'^(\s*(?:text|placeholder_text|tooltip_text|title|dialog_text|hint_text)\s*=\s*)"(?:\\.|[^"\\])*"([ \t]*(?:#.*)?)$',
  );

  @override
  String get id => 'godot_scene_text';

  @override
  String get displayName => 'Godot 场景文本（TSCN/TRES）';

  @override
  Future<bool> detect(String directoryUri) async {
    final root = Directory(directoryUri);
    return await File(p.join(root.path, 'project.godot')).exists();
  }

  @override
  Future<List<TranslationEntry>> extract(String directoryUri) async {
    final root = Directory(directoryUri);
    if (!await root.exists()) return const [];
    final entries = <TranslationEntry>[];
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final lower = entity.path.toLowerCase();
      if (!lower.endsWith('.tscn') && !lower.endsWith('.tres')) continue;
      final relative = p.relative(entity.path, from: root.path);
      final lines = (await entity.readAsString(encoding: utf8)).split('\n');
      for (var index = 0; index < lines.length; index++) {
        final raw = lines[index].endsWith('\r') ? lines[index].substring(0, lines[index].length - 1) : lines[index];
        final match = _textProperty.firstMatch(raw);
        if (match == null) continue;
        final equals = raw.indexOf('=');
        final quoted = raw.substring(equals + 1).trimLeft();
        final quote = RegExp(r'^"(?:\\.|[^"\\])*"').firstMatch(quoted)?.group(0);
        if (quote == null) continue;
        final source = jsonDecode(quote) as String;
        if (source.trim().isEmpty) continue;
        final locator = 'godot:${index + 1}';
        entries.add(TranslationEntry(
          id: sha1.convert(utf8.encode('godot|$relative|$locator')).toString(),
          file: relative,
          locator: locator,
          source: source,
          context: 'Godot scene/resource property ${match.group(1)!.trim()}',
        ));
      }
    }
    return entries;
  }

  @override
  Future<void> apply(String directoryUri, List<TranslationEntry> entries, {required bool createBackup, String? targetLanguage}) async {
    final grouped = <String, List<TranslationEntry>>{};
    for (final entry in entries.where((entry) => entry.target?.isNotEmpty == true)) {
      grouped.putIfAbsent(entry.file, () => []).add(entry);
    }
    for (final group in grouped.entries) {
      final file = File(p.join(directoryUri, group.key));
      if (!await file.exists()) throw FileSystemException('Godot 场景文件不存在', group.key);
      final original = await file.readAsString(encoding: utf8);
      final lines = original.split('\n');
      final ordered = [...group.value]..sort((a, b) => _line(b).compareTo(_line(a)));
      for (final entry in ordered) {
        final lineIndex = _line(entry) - 1;
        if (lineIndex < 0 || lineIndex >= lines.length) throw FormatException('Godot 场景行号越界: ${entry.locator}');
        final hadCr = lines[lineIndex].endsWith('\r');
        final raw = hadCr ? lines[lineIndex].substring(0, lines[lineIndex].length - 1) : lines[lineIndex];
        final match = _textProperty.firstMatch(raw);
        if (match == null) throw FormatException('Godot 场景属性已变化，拒绝覆盖: ${entry.locator}');
        final equals = raw.indexOf('=');
        final prefix = raw.substring(0, equals + 1);
        final rest = raw.substring(equals + 1);
        final leading = RegExp(r'^\s*').firstMatch(rest)!.group(0)!;
        final quotedMatch = RegExp(r'^"(?:\\.|[^"\\])*"').firstMatch(rest.substring(leading.length));
        if (quotedMatch == null || jsonDecode(quotedMatch.group(0)!) != entry.source) {
          throw FormatException('Godot 场景原文已变化，拒绝覆盖: ${entry.locator}');
        }
        final start = equals + 1 + leading.length;
        final end = start + quotedMatch.end;
        lines[lineIndex] = '${raw.substring(0, start)}${jsonEncode(entry.target)}${raw.substring(end)}${hadCr ? '\r' : ''}';
      }
      final updated = lines.join('\n');
      if (updated == original) continue;
      final backup = File('${file.path}.game-translator.bak');
      if (createBackup && !await backup.exists()) await file.copy(backup.path);
      final temp = File('${file.path}.game-translator.tmp');
      await temp.writeAsString(updated, encoding: utf8, flush: true);
      await temp.readAsString(encoding: utf8);
      await temp.rename(file.path);
    }
  }

  int _line(TranslationEntry entry) {
    final match = RegExp(r'^godot:(\d+)$').firstMatch(entry.locator);
    if (match == null) throw FormatException('Godot 场景定位信息无效: ${entry.locator}');
    return int.parse(match.group(1)!);
  }
}
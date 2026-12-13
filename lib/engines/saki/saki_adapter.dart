import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../core/models/entry.dart';
import '../engine_adapter.dart';

/// Parser for SakiEngine's documented SKS dialogue, narration and menu syntax.
/// Existing language fragments are preserved; the selected target language
/// fragment is updated or appended without rewriting other language variants.
class SakiEngineAdapter implements EngineAdapter {
  @override
  String get id => 'saki';

  @override
  String get displayName => 'SakiEngine（SKS）';

  @override
  Future<bool> detect(String directoryUri) async =>
      await Directory(p.join(directoryUri, 'GameScript')).exists();

  Future<String> _defaultLanguage(String root) async {
    final config = File(p.join(root, 'GameScript', 'configs', 'configs.sks'));
    if (!await config.exists()) return 'zhs';
    final text = await config.readAsString();
    return RegExp(r'^\s*script_default_language\s*:\s*(zhs|zhc|en|jp)\b', multiLine: true)
            .firstMatch(text)?.group(1) ??
        'zhs';
  }

  @override
  Future<List<TranslationEntry>> extract(String directoryUri) async {
    final root = Directory(p.join(directoryUri, 'GameScript'));
    if (!await root.exists()) return const [];
    final defaultLanguage = await _defaultLanguage(directoryUri);
    final result = <TranslationEntry>[];
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is! File || !entity.path.toLowerCase().endsWith('.sks')) continue;
      final relative = p.relative(entity.path, from: Directory(directoryUri).path);
      if (relative.replaceAll('\\', '/').startsWith('GameScript/configs/')) continue;
      final lines = await entity.readAsLines();
      var inMenu = false;
      for (var lineIndex = 0; lineIndex < lines.length; lineIndex++) {
        final line = lines[lineIndex];
        final trimmed = line.trim();
        if (trimmed == 'menu') { inMenu = true; continue; }
        if (trimmed == 'endmenu') { inMenu = false; continue; }
        if (trimmed.isEmpty || trimmed.startsWith('//') || trimmed.startsWith('#')) continue;
        final quoteMatches = _quotedStrings(line);
        if (quoteMatches.isEmpty) continue;
        final prefix = line.substring(0, quoteMatches.first.start).trim();
        if (!_isDialogueLine(prefix, inMenu)) continue;
        for (var quoteIndex = 0; quoteIndex < quoteMatches.length; quoteIndex++) {
          final match = quoteMatches[quoteIndex];
          final raw = _decodeQuoted(match.group(0)!);
          if (raw == null || raw.trim().isEmpty) continue;
          final segments = _languageSegments(raw);
          String sourceLanguage = defaultLanguage;
          String sourceText = raw;
          if (segments.isNotEmpty) {
            final selected = _firstSegment(segments, defaultLanguage) ?? segments.first;
            sourceLanguage = selected.language;
            sourceText = selected.text;
          }
          if (sourceText.trim().isEmpty) continue;
          final locator = 'sks:${lineIndex + 1}:$quoteIndex';
          final context = jsonEncode({
            'raw': raw,
            'sourceLanguage': sourceLanguage,
            'defaultLanguage': defaultLanguage,
          });
          result.add(TranslationEntry(
            id: sha1.convert(utf8.encode('saki|$relative|$locator')).toString(),
            file: relative,
            locator: locator,
            source: sourceText,
            context: context,
          ));
        }
      }
    }
    return result;
  }

  bool _isDialogueLine(String prefix, bool inMenu) {
    if (prefix.isEmpty) return true; // narration or a menu choice
    if (inMenu && prefix.startsWith('"')) return true;
    final first = prefix.split(RegExp(r'\s+')).first.toLowerCase();
    const commands = {
      'label','scene','show','hide','play','stop','with','jump','call',
      'return','if','elif','else','menu','endmenu','define','image',
      'transform','screen','voice','sound','pause','wait','config',
    };
    return !commands.contains(first) &&
        RegExp(r'^[A-Za-z_]\w*(?:\s+[A-Za-z_]\w*)*$').hasMatch(prefix);
  }

  List<RegExpMatch> _quotedStrings(String line) =>
      RegExp(r'"(?:\\.|[^"\\])*"').allMatches(line).toList();

  String? _decodeQuoted(String quoted) {
    try {
      return jsonDecode(quoted) as String;
    } catch (_) {
      return null;
    }
  }

  List<_SakiSegment> _languageSegments(String value) {
    final regex = RegExp(r'/\s*(zhs|zhc|en|jp)\s+((?:\\.|[^/])+?)/');
    return regex.allMatches(value).map((m) => _SakiSegment(
      language: m.group(1)!,
      text: m.group(2)!,
      start: m.start,
      textStart: m.start + m.group(0)!.indexOf(m.group(2)!),
      textEnd: m.start + m.group(0)!.indexOf(m.group(2)!) + m.group(2)!.length,
      end: m.end,
    )).toList();
  }

  _SakiSegment? _firstSegment(List<_SakiSegment> segments, String language) {
    for (final segment in segments) {
      if (segment.language == language) return segment;
    }
    return null;
  }

  String _targetTag(String? language, String fallback) {
    final value = (language ?? '').toLowerCase().trim();
    if (const {'简体中文','zh-cn','zh_cn','zh','zhs','chinese','simplified chinese'}.contains(value)) return 'zhs';
    if (const {'繁体中文','zh-tw','zh_tw','zhc','traditional chinese'}.contains(value)) return 'zhc';
    if (const {'英语','english','en','en-us','en_us'}.contains(value)) return 'en';
    if (const {'日语','japanese','ja','jp'}.contains(value)) return 'jp';
    return const {'zhs','zhc','en','jp'}.contains(value) ? value : fallback;
  }

  String _updateLanguage(String raw, String sourceLanguage, String targetTag, String translated) {
    final segments = _languageSegments(raw);
    if (segments.isEmpty) {
      if (targetTag == sourceLanguage) return translated;
      return '$raw /$targetTag $translated/';
    }
    final target = _firstSegment(segments, targetTag);
    if (target == null) return '$raw /$targetTag $translated/';
    return raw.substring(0, target.textStart) + translated + raw.substring(target.textEnd);
  }

  @override
  Future<void> apply(String directoryUri, List<TranslationEntry> entries,
      {required bool createBackup, String? targetLanguage}) async {
    final grouped = <String, List<TranslationEntry>>{};
    for (final entry in entries.where((e) => e.target?.isNotEmpty == true)) {
      final normalized = p.normalize(entry.file);
      if (p.isAbsolute(normalized) || p.split(normalized).contains('..')) {
        throw FormatException('SKS 文件路径越界，拒绝写回: ${entry.file}');
      }
      grouped.putIfAbsent(normalized, () => []).add(entry);
    }
    final defaultLanguage = await _defaultLanguage(directoryUri);
    final targetTag = _targetTag(targetLanguage, defaultLanguage);
    final prepared = <({File file, String original, String updated, File temp})>[];
    try {
      for (final group in grouped.entries) {
        final file = File(p.join(directoryUri, group.key));
        if (!await file.exists()) throw FileSystemException('SKS 文件不存在', group.key);
        final original = await file.readAsString();
        final lines = original.split('\\n');
        final seen = <String>{};
        final edits = <int, List<({int start, int end, String replacement})>>{};
        for (final entry in group.value) {
          if (!seen.add(entry.locator)) throw FormatException('SKS 定位符重复，拒绝写回: ${entry.locator}');
          final locator = RegExp(r'^sks:(\\d+):(\\d+)$').firstMatch(entry.locator);
          if (locator == null) throw FormatException('SKS 定位信息无效: ${entry.locator}');
          final lineIndex = int.parse(locator.group(1)!) - 1;
          final quoteIndex = int.parse(locator.group(2)!);
          if (lineIndex < 0 || lineIndex >= lines.length) throw FormatException('SKS 行号越界: ${entry.locator}');
          final rawLine = lines[lineIndex];
          final quoted = _quotedStrings(rawLine);
          if (quoteIndex < 0 || quoteIndex >= quoted.length) throw FormatException('SKS 字符串位置已变化: ${entry.locator}');
          final matchQuote = quoted[quoteIndex];
          final currentRaw = _decodeQuoted(matchQuote.group(0)!);
          final metadata = jsonDecode(entry.context ?? '{}') as Map<String, dynamic>;
          if (currentRaw == null || currentRaw != metadata['raw']) {
            throw FormatException('SKS 原文已变化，拒绝覆盖: ${entry.locator}');
          }
          final sourceLanguage = metadata['sourceLanguage'] as String? ?? defaultLanguage;
          final segments = _languageSegments(currentRaw);
          final selected = segments.isEmpty ? currentRaw : (_firstSegment(segments, sourceLanguage) ?? segments.first).text;
          if (selected != entry.source) throw FormatException('SKS 源语言片段已变化，拒绝覆盖: ${entry.locator}');
          final updatedRaw = _updateLanguage(currentRaw, sourceLanguage, targetTag, entry.target!);
          edits.putIfAbsent(lineIndex, () => []).add((
            start: matchQuote.start, end: matchQuote.end, replacement: jsonEncode(updatedRaw),
          ));
        }
        for (final lineEdits in edits.entries) {
          final sorted = [...lineEdits.value]..sort((a, b) => b.start.compareTo(a.start));
          var line = lines[lineEdits.key];
          var previousStart = line.length + 1;
          for (final edit in sorted) {
            if (edit.end > previousStart) throw FormatException('SKS 字符串定位区间重叠: ${group.key}');
            line = line.substring(0, edit.start) + edit.replacement + line.substring(edit.end);
            previousStart = edit.start;
          }
          lines[lineEdits.key] = line;
        }
        final updated = lines.join('\\n');
        if (updated == original) continue;
        final temp = File(file.path + '.game-translator.tmp');
        if (await temp.exists()) await temp.delete();
        prepared.add((file: file, original: original, updated: updated, temp: temp));
        await temp.writeAsString(updated, flush: true);
        if (await temp.readAsString() != updated) throw const FormatException('SKS 临时文件校验失败。');
      }
      if (createBackup) {
        for (final item in prepared) {
          final backup = File(item.file.path + '.game-translator.bak');
          if (!await backup.exists()) await backup.writeAsString(item.original, flush: true);
        }
      }
      for (final item in prepared) { await item.temp.rename(item.file.path); }
    } finally {
      for (final item in prepared) { if (await item.temp.exists()) await item.temp.delete(); }
    }
  }
}

class _SakiSegment {
  const _SakiSegment({
    required this.language, required this.text, required this.start,
    required this.textStart, required this.textEnd, required this.end,
  });
  final String language;
  final String text;
  final int start;
  final int textStart;
  final int textEnd;
  final int end;
}

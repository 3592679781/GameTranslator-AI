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
            final selected = _firstSegment(segments, defaultLanguage);
            if (selected != null) {
              sourceLanguage = selected.language;
              sourceText = selected.text;
            } else {
              // When a file starts with plain default-language text and only
              // has an appended target-language fragment, keep the plain
              // prefix as the source instead of mistaking the translation
              // fragment for the source on the next extraction.
              final defaultText = raw.substring(0, segments.first.start).trim();
              if (defaultText.isNotEmpty) {
                sourceLanguage = defaultLanguage;
                sourceText = defaultText;
              } else {
                sourceLanguage = segments.first.language;
                sourceText = segments.first.text;
              }
            }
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
      grouped.putIfAbsent(entry.file, () => []).add(entry);
    }
    final defaultLanguage = await _defaultLanguage(directoryUri);
    final targetTag = _targetTag(targetLanguage, defaultLanguage);
    for (final group in grouped.entries) {
      final file = File(p.join(directoryUri, group.key));
      if (!await file.exists()) throw FileSystemException('SKS 文件不存在', group.key);
      final original = await file.readAsString();
      final lines = original.split('\n');
      // Apply entries on each source line from right to left. Replacing an
      // earlier quoted string changes the character offsets of later strings.
      final orderedEntries = [...group.value]..sort((left, right) {
        final leftMatch = RegExp(r'^sks:(\d+):(\d+)$').firstMatch(left.locator);
        final rightMatch = RegExp(r'^sks:(\d+):(\d+)$').firstMatch(right.locator);
        if (leftMatch == null || rightMatch == null) return 0;
        final lineOrder = int.parse(rightMatch.group(1)!).compareTo(int.parse(leftMatch.group(1)!));
        if (lineOrder != 0) return lineOrder;
        return int.parse(rightMatch.group(2)!).compareTo(int.parse(leftMatch.group(2)!));
      });
      for (final entry in orderedEntries) {
        final match = RegExp(r'^sks:(\d+):(\d+)$').firstMatch(entry.locator);
        if (match == null) throw FormatException('SKS 定位信息无效: ${entry.locator}');
        final lineIndex = int.parse(match.group(1)!) - 1;
        final quoteIndex = int.parse(match.group(2)!);
        if (lineIndex < 0 || lineIndex >= lines.length) throw FormatException('SKS 行号越界: ${entry.locator}');
        final rawLine = lines[lineIndex];
        final quoted = _quotedStrings(rawLine);
        final originalQuoted = _quotedStrings(original.split('\n')[lineIndex]);
        if (quoteIndex < 0 || quoteIndex >= quoted.length ||
            quoteIndex >= originalQuoted.length) {
          throw FormatException('SKS 字符串位置已变化: ${entry.locator}');
        }
        final matchQuote = quoted[quoteIndex];
        final originalRaw = _decodeQuoted(originalQuoted[quoteIndex].group(0)!);
        final currentRaw = _decodeQuoted(matchQuote.group(0)!);
        final metadata = jsonDecode(entry.context ?? '{}') as Map<String, dynamic>;
        // Several translatable strings can share one SKS line. Validate each
        // against the untouched source snapshot, not the line already edited
        // by an earlier (right-to-left) replacement in this same batch.
        if (originalRaw != metadata['raw'] || currentRaw == null || entry.source.isEmpty) {
          throw FormatException('SKS 原文已变化，拒绝覆盖: ${entry.locator}');
        }
        final updatedRaw = _updateLanguage(
          currentRaw!, metadata['sourceLanguage'] as String? ?? defaultLanguage,
          targetTag, entry.target!,
        );
        final updatedQuote = jsonEncode(updatedRaw);
        lines[lineIndex] = rawLine.substring(0, matchQuote.start) +
            updatedQuote + rawLine.substring(matchQuote.end);
      }
      final updated = lines.join('\n');
      if (updated == original) continue;
      final backup = File('${file.path}.game-translator.bak');
      if (createBackup && !await backup.exists()) await file.copy(backup.path);
      final temp = File('${file.path}.game-translator.tmp');
      await temp.writeAsString(updated, flush: true);
      await temp.readAsString();
      await temp.rename(file.path);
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

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../core/models/entry.dart';
import '../engine_adapter.dart';

/// CSV/PO exchange adapter shared by Godot localization resources and
/// Visionaire Studio's official text-export files.
abstract class _PoCsvAdapter implements EngineAdapter {
  _PoCsvAdapter(this.id, this.displayName, this.markerExtension);

  @override
  final String id;
  @override
  final String displayName;
  final String markerExtension;

  @override
  Future<bool> detect(String directoryUri) async {
    final root = Directory(directoryUri);
    if (!await root.exists()) return false;
    if (id == 'godot') {
      return await File(p.join(root.path, 'project.godot')).exists();
    }
    await for (final entity in root.list(followLinks: false)) {
      if (entity is File && entity.path.toLowerCase().endsWith(markerExtension)) return true;
    }
    return false;
  }

  bool _supported(String path) {
    final lower = path.toLowerCase();
    if (id == 'godot' && (lower.endsWith('.tscn') || lower.endsWith('.tres'))) return true;
    if (!lower.endsWith('.csv') && !lower.endsWith('.po')) return false;
    if (id == 'godot') {
      return lower.endsWith('.po') ||
          lower.contains('/translations/') ||
          lower.contains('/translation/') ||
          lower.contains('/locale/') ||
          lower.contains('/locales/') ||
          lower.contains('/l10n/') ||
          (lower.endsWith('.csv') && p.split(path).length <= 2);
    }
    // Visionaire CSV/PO are exported translation-exchange files. Restrict
    // them to the project root or a shallow export folder to avoid parsing
    // unrelated CSV assets.
    final depth = p.split(path).length;
    return depth <= 3;
  }

  @override
  Future<List<TranslationEntry>> extract(String directoryUri) async {
    final root = Directory(directoryUri);
    final result = <TranslationEntry>[];
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final relative = p.relative(entity.path, from: root.path);
      if (!_supported(relative)) continue;
      final text = await entity.readAsString(encoding: utf8);
      if (id == 'godot' && (entity.path.toLowerCase().endsWith('.tscn') || entity.path.toLowerCase().endsWith('.tres'))) {
        result.addAll(_extractGodotText(relative, text));
      } else if (entity.path.toLowerCase().endsWith('.po')) {
        result.addAll(_extractPo(relative, text));
      } else {
        result.addAll(_extractCsv(relative, text));
      }
    }
    return result;
  }

  List<TranslationEntry> _extractCsv(String file, String text) {
    final rows = _parseCsv(text, _detectDelimiter(text));
    if (rows.length < 2) return const [];
    final header = rows.first.map((v) => v.trim().toLowerCase()).toList();
    final keyColumn = header.indexWhere((v) => const {'keys','key','id','msgid','identifier'}.contains(v));
    final key = keyColumn < 0 ? 0 : keyColumn;
    if (rows.first.length < 2) return const [];
    final sourceColumn = _sourceColumn(header, key);
    final targetColumn = _targetColumn(header, key, sourceColumn, null);
    final out = <TranslationEntry>[];
    for (var rowIndex = 1; rowIndex < rows.length; rowIndex++) {
      final row = rows[rowIndex];
      if (sourceColumn >= row.length) continue;
      final source = row[sourceColumn];
      if (source.trim().isEmpty) continue;
      final stableKey = key < row.length && row[key].isNotEmpty
          ? row[key]
          : 'row:$rowIndex';
      final locator = 'csv:$rowIndex:$sourceColumn:$targetColumn';
      out.add(TranslationEntry(
        id: sha1.convert(utf8.encode('$id|$file|$stableKey|$sourceColumn')).toString(),
        file: file,
        locator: locator,
        source: source,
        context: '$displayName CSV column ${header[sourceColumn]}',
      ));
    }
    return out;
  }

  int _sourceColumn(List<String> header, int key) {
    for (var i = 0; i < header.length; i++) {
      if (i == key) continue;
      if (const {'source','original','source_text','en','en-us','en_us'}.contains(header[i])) return i;
    }
    for (var i = 0; i < header.length; i++) {
      if (i != key) return i;
    }
    return 0;
  }

  int _targetColumn(List<String> header, int key, int source, String? targetLanguage) {
    final normalizedTarget = (targetLanguage ?? '').toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
    final aliases = <String, String>{
      '简体中文': 'zh', '繁体中文': 'zhc', '英语': 'en', '日语': 'jp',
      'chinese': 'zh', 'simplifiedchinese': 'zh', 'traditionalchinese': 'zhc',
      'english': 'en', 'japanese': 'jp',
    };
    final wanted = aliases[targetLanguage?.toLowerCase() ?? ''] ?? normalizedTarget;
    if (wanted.isNotEmpty) {
      final wantedAliases = switch (wanted) {
        'zh' => {'zh','zhcn','zhhans','zhs','chinese','simplifiedchinese'},
        'zhc' => {'zhc','zhtw','zhhant','traditionalchinese'},
        'jp' => {'jp','ja','japanese'},
        _ => {wanted},
      };
      for (var i = 0; i < header.length; i++) {
        final normalizedHeader = header[i].replaceAll(RegExp(r'[^a-z]'), '');
        if (i != key && i != source && wantedAliases.contains(normalizedHeader)) return i;
      }
    }
    for (var i = 0; i < header.length; i++) {
      if (i == key || i == source) continue;
      if (const {'zh','zhcn','zh_cn','zhhans','zhs','chinese','translation','translated','target'}.contains(header[i])) return i;
    }
    for (var i = header.length - 1; i >= 0; i--) {
      if (i != key && i != source) return i;
    }
    return source;
  }

  List<TranslationEntry> _extractPo(String file, String text) {
    final lines = const LineSplitter().convert(text);
    final out = <TranslationEntry>[];
    var i = 0;
    while (i < lines.length) {
      final start = i;
      String? msgid;
      String? msgstr;
      String? context;
      var plural = false;
      while (i < lines.length && lines[i].trim().isNotEmpty) {
        final line = lines[i].trim();
        if (line.startsWith('msgctxt ')) {
          context = _poQuoted(line.substring(8));
        } else if (line.startsWith('msgid_plural ')) {
          plural = true;
        } else if (line.startsWith('msgid ')) {
          msgid = _poQuoted(line.substring(6));
        } else if (line.startsWith('msgstr[')) {
          plural = true;
        } else if (line.startsWith('msgstr ')) {
          msgstr = _poQuoted(line.substring(7));
        } else if (line.startsWith('"')) {
          final value = _poQuoted(line);
          if (value != null) {
            if (msgstr != null) {
              msgstr = msgstr + value;
            } else if (msgid != null) {
              msgid = msgid + value;
            }
          }
        }
        i++;
      }
      if (!plural && msgid != null && msgid.isNotEmpty && msgstr != null) {
        final locator = 'po:${start + 1}';
        out.add(TranslationEntry(
          id: sha1.convert(utf8.encode('$id|$file|$locator')).toString(),
          file: file,
          locator: locator,
          source: msgid,
          context: context,
        ));
      }
      while (i < lines.length && lines[i].trim().isEmpty) i++;
    }
    return out;
  }

  String? _poQuoted(String value) {
    final trimmed = value.trim();
    if (!trimmed.startsWith('"')) return null;
    try {
      return jsonDecode(trimmed) as String;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> apply(String directoryUri, List<TranslationEntry> entries,
      {required bool createBackup, String? targetLanguage}) async {
    final grouped = <String, List<TranslationEntry>>{};
    for (final entry in entries.where((e) => e.target?.isNotEmpty == true)) {
      grouped.putIfAbsent(entry.file, () => []).add(entry);
    }
    for (final group in grouped.entries) {
      final file = File(p.join(directoryUri, group.key));
      if (!await file.exists()) throw FileSystemException('待写回文件不存在', group.key);
      final original = await file.readAsString(encoding: utf8);
      String updated;
      if (id == 'godot' && (group.key.toLowerCase().endsWith('.tscn') || group.key.toLowerCase().endsWith('.tres'))) {
        updated = _applyGodotText(group.key, original, group.value);
      } else if (group.key.toLowerCase().endsWith('.po')) {
        updated = _applyPo(group.key, original, group.value);
      } else {
        updated = _applyCsv(group.key, original, group.value, targetLanguage);
      }
      if (updated == original) continue;
      final backup = File('${file.path}.game-translator.bak');
      if (createBackup && !await backup.exists()) await file.copy(backup.path);
      final temp = File('${file.path}.game-translator.tmp');
      await temp.writeAsString(updated, encoding: utf8, flush: true);
      // Parse the temporary result before replacing the source.
      if (id == 'godot' && (group.key.toLowerCase().endsWith('.tscn') || group.key.toLowerCase().endsWith('.tres'))) {
        _extractGodotText(group.key, await temp.readAsString(encoding: utf8));
      } else if (group.key.toLowerCase().endsWith('.csv')) {
        _parseCsv(await temp.readAsString(encoding: utf8), _detectDelimiter(updated));
      } else {
        _extractPo(group.key, await temp.readAsString(encoding: utf8));
      }
      await temp.rename(file.path);
    }
  }

  String _applyCsv(String file, String text, List<TranslationEntry> entries, String? targetLanguage) {
    final delimiter = _detectDelimiter(text);
    final rows = _parseCsv(text, delimiter);
    final header = rows.first.map((v) => v.trim().toLowerCase()).toList();
    final keyColumn = header.indexWhere((v) => const {'keys','key','id','msgid','identifier'}.contains(v));
    final key = keyColumn < 0 ? 0 : keyColumn;
    for (final entry in entries) {
      final match = RegExp(r'^csv:(\d+):(\d+):(\d+)$').firstMatch(entry.locator);
      if (match == null) throw FormatException('CSV 定位信息无效: ${entry.locator}');
      final row = int.parse(match.group(1)!);
      final sourceCol = int.parse(match.group(2)!);
      final targetCol = targetLanguage == null || targetLanguage.trim().isEmpty
          ? int.parse(match.group(3)!)
          : _targetColumn(header, key, sourceCol, targetLanguage);
      if (targetCol == sourceCol) {
        throw FormatException('CSV 缺少独立的目标语言列，拒绝覆盖原文: ${entry.locator}');
      }
      if (row >= rows.length || sourceCol >= rows[row].length || targetCol >= rows[row].length) {
        throw FormatException('CSV 文件结构已变化，拒绝写回: ${entry.locator}');
      }
      if (rows[row][sourceCol] != entry.source) {
        throw FormatException('CSV 原文已变化，拒绝覆盖: ${entry.locator}');
      }
      rows[row][targetCol] = entry.target!;
    }
    return rows.map((row) => _encodeCsvRow(row, delimiter)).join('\n') + '\n';
  }

  String _applyPo(String file, String text, List<TranslationEntry> entries) {
    final lines = const LineSplitter().convert(text);
    for (final entry in entries) {
      final match = RegExp(r'^po:(\d+)$').firstMatch(entry.locator);
      if (match == null) throw FormatException('PO 定位信息无效: ${entry.locator}');
      final start = int.parse(match.group(1)!) - 1;
      if (start < 0 || start >= lines.length) throw FormatException('PO 行号越界: ${entry.locator}');
      var end = start;
      while (end < lines.length && lines[end].trim().isNotEmpty) end++;
      var msgid = false;
      var replaced = false;
      for (var i = start; i < end; i++) {
        final line = lines[i].trimLeft();
        if (line.startsWith('msgid ')) {
          msgid = _poQuoted(line.substring(6)) == entry.source;
        }
        if (line.startsWith('msgstr ') && msgid) {
          final indent = lines[i].substring(0, lines[i].length - line.length);
          lines[i] = '${indent}msgstr ${jsonEncode(entry.target)}';
          var continuation = i + 1;
          while (continuation < end && lines[continuation].trimLeft().startsWith('"')) {
            lines.removeAt(continuation);
            end--;
          }
          replaced = true;
          break;
        }
      }
      if (!replaced) throw FormatException('PO 条目已变化或是复数条目，拒绝写回: ${entry.locator}');
    }
    return lines.join('\n') + '\n';
  }

  String _detectDelimiter(String text) {
    final firstLine = text.split(RegExp(r'\r?\n')).first;
    var quoted = false;
    var comma = 0, semicolon = 0, tab = 0;
    for (var i = 0; i < firstLine.length; i++) {
      final ch = firstLine[i];
      if (ch == '"') {
        if (quoted && i + 1 < firstLine.length && firstLine[i + 1] == '"') { i++; continue; }
        quoted = !quoted;
      } else if (!quoted) {
        if (ch == ',') comma++;
        if (ch == ';') semicolon++;
        if (ch == '\t') tab++;
      }
    }
    if (semicolon > comma && semicolon >= tab) return ';';
    if (tab > comma && tab > semicolon) return '\t';
    return ',';
  }

  static final RegExp _godotTextLine = RegExp(
    r'^(\s*(?:text|placeholder_text|tooltip_text|title|dialog_text|hint_text)\s*=\s*)("(?:\\.|[^"\\])*")([ \t]*(?:#.*)?)
    final rows = <List<String>>[];
    var row = <String>[];
    final cell = StringBuffer();
    var quoted = false;
    for (var i = 0; i < text.length; i++) {
      final char = text[i];
      if (quoted) {
        if (char == '"' && i + 1 < text.length && text[i + 1] == '"') {
          cell.write('"');
          i++;
        } else if (char == '"') {
          quoted = false;
        } else {
          cell.write(char);
        }
      } else if (char == '"' && cell.isEmpty) {
        quoted = true;
      } else if (char == delimiter) {
        row.add(cell.toString());
        cell.clear();
      } else if (char == '\n' || char == '\r') {
        if (char == '\r' && i + 1 < text.length && text[i + 1] == '\n') i++;
        row.add(cell.toString());
        cell.clear();
        if (row.any((v) => v.isNotEmpty)) rows.add(row);
        row = <String>[];
      } else {
        cell.write(char);
      }
    }
    if (quoted) throw const FormatException('CSV 引号未闭合');
    if (cell.isNotEmpty || row.isNotEmpty) {
      row.add(cell.toString());
      if (row.any((v) => v.isNotEmpty)) rows.add(row);
    }
    if (rows.isNotEmpty) {
      final width = rows.first.length;
      if (rows.any((r) => r.length != width)) {
        throw const FormatException('CSV 各行列数不一致，拒绝写回');
      }
    }
    return rows;
  }

  String _encodeCsvRow(List<String> row, String delimiter) => row.map((value) {
    if (value.contains('"') || value.contains(delimiter) ||
        value.contains('\n') || value.contains('\r')) {
      return '"${value.replaceAll('"', '""')}"';
    }
    return value;
  }).join(delimiter);
}

class GodotAdapter extends _PoCsvAdapter {
  GodotAdapter() : super('godot', 'Godot（CSV / PO / 场景文本）', '');
}

class VisionaireAdapter extends _PoCsvAdapter {
  VisionaireAdapter() : super('visionaire', 'Visionaire Studio（CSV / PO）', '.ved');
}
,
  );

  List<TranslationEntry> _extractGodotText(String file, String text) {
    final lines = text.split('\n');
    final result = <TranslationEntry>[];
    for (var index = 0; index < lines.length; index++) {
      final raw = lines[index].endsWith('\r')
          ? lines[index].substring(0, lines[index].length - 1)
          : lines[index];
      final match = _godotTextLine.firstMatch(raw);
      if (match == null) continue;
      final source = jsonDecode(match.group(2)!) as String;
      if (source.trim().isEmpty) continue;
      final locator = 'godot:$1';
      result.add(TranslationEntry(
        id: sha1.convert(utf8.encode('godot|$file|$locator')).toString(),
        file: file,
        locator: locator,
        source: source,
        context: 'Godot scene/resource property ${match.group(1)!.trim()}',
      ));
    }
    return result;
  }

  String _applyGodotText(String file, String text, List<TranslationEntry> entries) {
    final lines = text.split('\n');
    for (final entry in entries) {
      final match = RegExp(r'^godot:(\d+)
    final rows = <List<String>>[];
    var row = <String>[];
    final cell = StringBuffer();
    var quoted = false;
    for (var i = 0; i < text.length; i++) {
      final char = text[i];
      if (quoted) {
        if (char == '"' && i + 1 < text.length && text[i + 1] == '"') {
          cell.write('"');
          i++;
        } else if (char == '"') {
          quoted = false;
        } else {
          cell.write(char);
        }
      } else if (char == '"' && cell.isEmpty) {
        quoted = true;
      } else if (char == delimiter) {
        row.add(cell.toString());
        cell.clear();
      } else if (char == '\n' || char == '\r') {
        if (char == '\r' && i + 1 < text.length && text[i + 1] == '\n') i++;
        row.add(cell.toString());
        cell.clear();
        if (row.any((v) => v.isNotEmpty)) rows.add(row);
        row = <String>[];
      } else {
        cell.write(char);
      }
    }
    if (quoted) throw const FormatException('CSV 引号未闭合');
    if (cell.isNotEmpty || row.isNotEmpty) {
      row.add(cell.toString());
      if (row.any((v) => v.isNotEmpty)) rows.add(row);
    }
    if (rows.isNotEmpty) {
      final width = rows.first.length;
      if (rows.any((r) => r.length != width)) {
        throw const FormatException('CSV 各行列数不一致，拒绝写回');
      }
    }
    return rows;
  }

  String _encodeCsvRow(List<String> row, String delimiter) => row.map((value) {
    if (value.contains('"') || value.contains(delimiter) ||
        value.contains('\n') || value.contains('\r')) {
      return '"${value.replaceAll('"', '""')}"';
    }
    return value;
  }).join(delimiter);
}

class GodotAdapter extends _PoCsvAdapter {
  GodotAdapter() : super('godot', 'Godot（CSV / PO）', '');
}

class VisionaireAdapter extends _PoCsvAdapter {
  VisionaireAdapter() : super('visionaire', 'Visionaire Studio（CSV / PO）', '.ved');
}
).firstMatch(entry.locator);
      if (match == null) throw FormatException('Godot 场景定位信息无效: ${entry.locator}');
      final index = int.parse(match.group(1)!) - 1;
      if (index < 0 || index >= lines.length) throw FormatException('Godot 场景行号越界: ${entry.locator}');
      final hadCr = lines[index].endsWith('\r');
      final raw = hadCr ? lines[index].substring(0, lines[index].length - 1) : lines[index];
      final matchLine = _godotTextLine.firstMatch(raw);
      if (matchLine == null || jsonDecode(matchLine.group(2)!) != entry.source) {
        throw FormatException('Godot 场景原文或属性已变化，拒绝覆盖: ${entry.locator}');
      }
      lines[index] = '${matchLine.group(1)}${jsonEncode(entry.target)}${matchLine.group(3)}${hadCr ? '\r' : ''}';
    }
    return lines.join('\n');
  }

  List<List<String>> _parseCsv(String text, String delimiter) {
    final rows = <List<String>>[];
    var row = <String>[];
    final cell = StringBuffer();
    var quoted = false;
    for (var i = 0; i < text.length; i++) {
      final char = text[i];
      if (quoted) {
        if (char == '"' && i + 1 < text.length && text[i + 1] == '"') {
          cell.write('"');
          i++;
        } else if (char == '"') {
          quoted = false;
        } else {
          cell.write(char);
        }
      } else if (char == '"' && cell.isEmpty) {
        quoted = true;
      } else if (char == delimiter) {
        row.add(cell.toString());
        cell.clear();
      } else if (char == '\n' || char == '\r') {
        if (char == '\r' && i + 1 < text.length && text[i + 1] == '\n') i++;
        row.add(cell.toString());
        cell.clear();
        if (row.any((v) => v.isNotEmpty)) rows.add(row);
        row = <String>[];
      } else {
        cell.write(char);
      }
    }
    if (quoted) throw const FormatException('CSV 引号未闭合');
    if (cell.isNotEmpty || row.isNotEmpty) {
      row.add(cell.toString());
      if (row.any((v) => v.isNotEmpty)) rows.add(row);
    }
    if (rows.isNotEmpty) {
      final width = rows.first.length;
      if (rows.any((r) => r.length != width)) {
        throw const FormatException('CSV 各行列数不一致，拒绝写回');
      }
    }
    return rows;
  }

  String _encodeCsvRow(List<String> row, String delimiter) => row.map((value) {
    if (value.contains('"') || value.contains(delimiter) ||
        value.contains('\n') || value.contains('\r')) {
      return '"${value.replaceAll('"', '""')}"';
    }
    return value;
  }).join(delimiter);
}

class GodotAdapter extends _PoCsvAdapter {
  GodotAdapter() : super('godot', 'Godot（CSV / PO）', '');
}

class VisionaireAdapter extends _PoCsvAdapter {
  VisionaireAdapter() : super('visionaire', 'Visionaire Studio（CSV / PO）', '.ved');
}

import 'dart:convert';
import 'package:drift/drift.dart';
import 'app_database.dart';

class GlossaryTerm {
  const GlossaryTerm({required this.id, required this.source, required this.target, this.note});
  final int id;
  final String source;
  final String target;
  final String? note;
}

class GlossaryRepository {
  GlossaryRepository(this.database);
  final AppDatabase database;

  Future<List<GlossaryTerm>> load() async {
    final rows = await database.customSelect(
      'SELECT id, source, target, note FROM glossary ORDER BY source COLLATE NOCASE',
    ).get();
    return rows.map((row) => GlossaryTerm(
      id: row.read<int>('id'),
      source: row.read<String>('source'),
      target: row.read<String>('target'),
      note: row.readNullable<String>('note'),
    )).toList();
  }

  Future<void> save({int? id, required String source, required String target, String? note}) async {
    if (id == null) {
      await database.customStatement(
        'INSERT INTO glossary(project_id, source, target, note) VALUES(NULL, ?, ?, ?)',
        [source.trim(), target.trim(), note?.trim()],
      );
    } else {
      await database.customStatement(
        'UPDATE glossary SET source = ?, target = ?, note = ? WHERE id = ?',
        [source.trim(), target.trim(), note?.trim(), id],
      );
    }
  }

  Future<void> delete(int id) async {
    await database.customStatement('DELETE FROM glossary WHERE id = ?', [id]);
  }

  Future<String> exportJson() async {
    final terms = await load();
    return const JsonEncoder.withIndent('  ').convert(terms.map((term) => {
      'source': term.source,
      'target': term.target,
      'note': term.note,
    }).toList());
  }

  Future<String> exportCsv() async {
    final terms = await load();
    final rows = <List<String>>[
      ['source', 'target', 'note'],
      ...terms.map((term) => [term.source, term.target, term.note ?? '']),
    ];
    return rows.map((row) => row.map(_csvCell).join(',')).join('\r\n');
  }

  Future<int> importJson(String content) async {
    final decoded = jsonDecode(content);
    if (decoded is! List) throw const FormatException('JSON 必须是术语数组');
    final terms = <({String source, String target, String? note})>[];
    for (final item in decoded) {
      if (item is! Map) throw const FormatException('JSON 术语项必须是对象');
      final source = item['source']?.toString().trim() ?? '';
      final target = item['target']?.toString().trim() ?? '';
      final note = item['note']?.toString();
      if (source.isEmpty || target.isEmpty) {
        throw const FormatException('每条术语都必须包含 source 和 target');
      }
      terms.add((source: source, target: target, note: note));
    }
    return _merge(terms);
  }

  Future<int> importCsv(String content) async {
    final rows = _parseCsv(content);
    if (rows.isEmpty) return 0;
    final header = rows.first.map((value) => value.trim().toLowerCase()).toList();
    final sourceIndex = header.indexOf('source');
    final targetIndex = header.indexOf('target');
    final noteIndex = header.indexOf('note');
    if (sourceIndex < 0 || targetIndex < 0) {
      throw const FormatException('CSV 第一行必须包含 source,target，可选 note');
    }
    final terms = <({String source, String target, String? note})>[];
    for (final row in rows.skip(1)) {
      if (row.every((value) => value.trim().isEmpty)) continue;
      final source = sourceIndex < row.length ? row[sourceIndex].trim() : '';
      final target = targetIndex < row.length ? row[targetIndex].trim() : '';
      final note = noteIndex >= 0 && noteIndex < row.length ? row[noteIndex] : null;
      if (source.isEmpty || target.isEmpty) {
        throw const FormatException('CSV 中存在空原文或空译文');
      }
      terms.add((source: source, target: target, note: note));
    }
    return _merge(terms);
  }

  Future<int> _merge(List<({String source, String target, String? note})> terms) async {
    var inserted = 0;
    await database.transaction(() async {
      for (final term in terms) {
        final existing = await database.customSelect(
          'SELECT id FROM glossary WHERE source = ? LIMIT 1',
          variables: [Variable.withString(term.source)],
        ).getSingleOrNull();
        if (existing == null) {
          await database.customStatement(
            'INSERT INTO glossary(project_id, source, target, note) VALUES(NULL, ?, ?, ?)',
            [term.source, term.target, term.note],
          );
          inserted++;
        } else {
          await database.customStatement(
            'UPDATE glossary SET target = ?, note = ? WHERE id = ?',
            [term.target, term.note, existing.read<int>('id')],
          );
        }
      }
    });
    return inserted;
  }

  String _csvCell(String value) {
    if (!value.contains(',') && !value.contains('"') && !value.contains('\n') && !value.contains('\r')) {
      return value;
    }
    return '"\${value.replaceAll('"', '""')}"';
  }

  List<List<String>> _parseCsv(String input) {
    final rows = <List<String>>[];
    var row = <String>[];
    final cell = StringBuffer();
    var quoted = false;
    for (var i = 0; i < input.length; i++) {
      final char = input[i];
      if (quoted) {
        if (char == '"' && i + 1 < input.length && input[i + 1] == '"') {
          cell.write('"');
          i++;
        } else if (char == '"') {
          quoted = false;
        } else {
          cell.write(char);
        }
      } else if (char == '"' && cell.isEmpty) {
        quoted = true;
      } else if (char == ',') {
        row.add(cell.toString());
        cell.clear();
      } else if (char == '\n' || char == '\r') {
        if (char == '\r' && i + 1 < input.length && input[i + 1] == '\n') i++;
        row.add(cell.toString());
        cell.clear();
        rows.add(row);
        row = <String>[];
      } else {
        cell.write(char);
      }
    }
    if (quoted) throw const FormatException('CSV 引号未闭合');
    if (cell.isNotEmpty || row.isNotEmpty) {
      row.add(cell.toString());
      rows.add(row);
    }
    return rows;
  }
}

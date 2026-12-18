import 'dart:convert';
import 'package:drift/drift.dart';
import 'package:flutter/services.dart';
import 'app_database.dart';

class GlossaryTerm {
  const GlossaryTerm({required this.id, required this.source, required this.target, this.note, this.category = '自定义', this.lang = 'all', this.protect = false, this.enabled = true});
  final int id;
  final String source;
  final String target;
  final String? note;
  final String category;
  final String lang;
  final bool protect;
  final bool enabled;
}

class GlossaryRepository {
  GlossaryRepository(this.database);
  final AppDatabase database;

  Future<void> ensureBuiltInTerms() async {
    final rows = _parseCsv(await rootBundle.loadString('assets/glossary/game-glossary.csv'));
    if (rows.isEmpty) throw const FormatException('内置术语 CSV 为空');
    final header = rows.first.map((v) => v.trim().toLowerCase()).toList();
    int index(String name) => header.indexOf(name);
    final langIndex = index('lang');
    final sourceIndex = index('source');
    final targetIndex = index('target');
    final categoryIndex = index('category');
    final noteIndex = index('note');
    final enabledIndex = index('enabled');
    if ([langIndex, sourceIndex, targetIndex, categoryIndex, noteIndex].any((i) => i < 0)) {
      throw const FormatException('内置术语 CSV 必须包含 lang,source,target,category,note');
    }
    final terms = <({String source, String target, String? note, String category, String lang, bool protect, bool enabled})>[];
    for (final row in rows.skip(1)) {
      if (row.every((v) => v.trim().isEmpty)) continue;
      String field(int i) => i < row.length ? row[i].trim() : '';
      final lang = field(langIndex);
      final source = field(sourceIndex);
      final target = field(targetIndex);
      final category = field(categoryIndex);
      final note = field(noteIndex);
      if (lang.isEmpty || source.isEmpty || target.isEmpty || category.isEmpty) {
        throw const FormatException('内置术语 CSV 存在空语言、原文、译文或分类');
      }
      final protect = lang == 'protect' || category == 'protect';
      if (protect && source != target) throw FormatException('保护型术语必须保持原文不变：$source');
      terms.add((source: source, target: target, note: note.isEmpty ? null : note, category: category, lang: lang, protect: protect, enabled: enabledIndex < 0 || field(enabledIndex).toLowerCase() != 'false'));
    }
    await _merge(terms, updateExisting: false);
  }

  Future<List<GlossaryTerm>> load() async {
    final rows = await database.customSelect(
      'SELECT id, source, target, note, category, lang, is_protected, is_enabled FROM glossary ORDER BY category COLLATE NOCASE, source COLLATE NOCASE',
    ).get();
    return rows.map((row) => GlossaryTerm(
      id: row.read<int>('id'),
      source: row.read<String>('source'),
      target: row.read<String>('target'),
      note: row.readNullable<String>('note'),
      category: row.read<String>('category'),
      lang: row.read<String>('lang'),
      protect: row.read<int>('is_protected') != 0,
      enabled: row.read<int>('is_enabled') != 0,
    )).toList();
  }

  /// Only terms found in this batch are sent to the model, reducing prompt size.
  static Map<String, String> selectPromptTerms(List<GlossaryTerm> terms, Iterable<String> sourceTexts, String sourceLanguage) {
    final language = _languageCode(sourceLanguage);
    final texts = sourceTexts.where((s) => s.isNotEmpty).toList();

    // Group eligible terms by matching class, then build ONE compiled matcher
    // per class and scan each text once. This replaces the previous
    // O(terms × texts) scan that recompiled a RegExp on every single check and
    // was the main cause of slow补全 runs on large projects.
    final asciiTerms = <String>[];
    final plainTerms = <String>[];
    final bySource = <String, GlossaryTerm>{};
    for (final term in terms) {
      if (!term.enabled) continue;
      if (term.protect || term.category == 'protect') continue;
      if (term.lang != 'all' && language.isNotEmpty && term.lang != language) continue;
      if (term.lang != 'all' && language.isEmpty && term.lang != 'en' && term.lang != 'ja') continue;
      bySource.putIfAbsent(term.source, () => term);
      final needle = term.source;
      // Mirrors the old _containsTerm: pure-ASCII needles used a whole-word
      // regex, everything else (Japanese, CJK, symbols) used plain contains.
      if (RegExp(r'^[A-Za-z0-9 _+.-]+$').hasMatch(needle)) {
        asciiTerms.add(needle);
      } else {
        plainTerms.add(needle);
      }
    }

    // ASCII whole-word matcher (one compiled alternation for all terms).
    final matchedWords = <String>{};
    if (asciiTerms.isNotEmpty) {
      final sorted = [...asciiTerms]..sort((a, b) => b.length.compareTo(a.length));
      final re = RegExp(
        sorted.map((t) => r'(?<![A-Za-z0-9_])' + RegExp.escape(t) + r'(?![A-Za-z0-9_])').join('|'),
        caseSensitive: false,
      );
      final lowerByWord = <String, List<String>>{};
      for (final t in asciiTerms) {
        lowerByWord.putIfAbsent(t.toLowerCase(), () => <String>[]).add(t);
      }
      for (final text in texts) {
        for (final match in re.allMatches(text)) {
          final word = match.group(0);
          if (word == null) continue;
          // A case-insensitive hit applies to every registered casing variant,
          // matching the old per-term hasMatch behaviour exactly.
          final variants = lowerByWord[word.toLowerCase()];
          if (variants != null) matchedWords.addAll(variants);
        }
      }
    }
    // Plain substring and Japanese terms: scan each text once per needle set.
    final matchedPlain = <String>{};
    for (final text in texts) {
      for (final needle in plainTerms) {
        if (text.contains(needle)) matchedPlain.add(needle);
      }
    }

    final matched = <String>{...matchedWords, ...matchedPlain};
    final candidates = matched.where(bySource.containsKey).map((source) => bySource[source]!).toList()
      ..sort((a, b) {
        final priority = (a.lang == 'all' ? 0 : 1).compareTo(b.lang == 'all' ? 0 : 1);
        return priority != 0 ? priority : b.source.length.compareTo(a.source.length);
      });
    final selected = <String, String>{};
    for (final term in candidates) {
      selected[term.source] = term.target;
    }
    return selected;
  }

  static String _languageCode(String language) {
    final value = language.trim().toLowerCase();
    if (value == '日本語' || value == 'japanese' || value == 'ja' || value.contains('日语')) return 'ja';
    if (value == 'english' || value == 'en' || value.contains('英语')) return 'en';
    if (value == 'auto' || value.isEmpty || value.contains('自动')) return '';
    return value;
  }

  Future<void> save({int? id, required String source, required String target, String? note, String category = '自定义', String lang = 'all', bool protect = false, bool enabled = true}) async {
    if (id == null) {
      await database.customStatement(
        'INSERT INTO glossary(project_id, source, target, note, category, lang, is_protected, is_enabled) VALUES(NULL, ?, ?, ?, ?, ?, ?, ?)',
        [source.trim(), target.trim(), note?.trim(), category, lang, protect ? 1 : 0, enabled ? 1 : 0],
      );
    } else {
      await database.customStatement(
        'UPDATE glossary SET source = ?, target = ?, note = ?, category = ?, lang = ?, is_protected = ?, is_enabled = ? WHERE id = ?',
        [source.trim(), target.trim(), note?.trim(), category, lang, protect ? 1 : 0, enabled ? 1 : 0, id],
      );
    }
  }

  Future<void> delete(int id) async {
    await database.customStatement('DELETE FROM glossary WHERE id = ?', [id]);
  }

  Future<void> deleteMany(Iterable<int> ids) async {
    await database.transaction(() async {
      for (final id in ids) {
        await database.customStatement('DELETE FROM glossary WHERE id = ?', [id]);
      }
    });
  }

  Future<void> setCategoryMany(Iterable<int> ids, String category) async {
    await database.transaction(() async {
      for (final id in ids) {
        await database.customStatement('UPDATE glossary SET category = ? WHERE id = ?', [category, id]);
      }
    });
  }

  Future<void> clearAll() async {
    await database.customStatement('DELETE FROM glossary');
  }

  Future<String> exportJson() async {
    final terms = await load();
    return const JsonEncoder.withIndent('  ').convert(terms.map((term) => {
      'lang': term.lang, 'source': term.source, 'target': term.target,
      'category': term.category, 'note': term.note ?? '', 'protect': term.protect, 'enabled': term.enabled,
    }).toList());
  }

  Future<String> exportText() async {
    final terms = await load();
    return terms.where((term) => !term.protect && term.category != 'protect')
        .map((term) => '${term.source}=${term.target}').join('\n');
  }

  Future<String> exportCsv() async {
    final terms = await load();
    final rows = <List<String>>[
      ['lang', 'source', 'target', 'category', 'note', 'protect', 'enabled'],
      ...terms.map((term) => [term.lang, term.source, term.target, term.category, term.note ?? '', term.protect ? 'true' : 'false', term.enabled ? 'true' : 'false']),
    ];
    return rows.map((row) => row.map(_csvCell).join(',')).join('\r\n');
  }

  Future<int> importJson(String content, {bool overwriteConflicts = true}) async {
    final decoded = jsonDecode(content);
    if (decoded is! List) throw const FormatException('JSON 必须是术语数组');
    final terms = <({String source, String target, String? note, String category, String lang, bool protect, bool enabled})>[];
    for (final item in decoded) {
      if (item is! Map) throw const FormatException('JSON 术语项必须是对象');
      final source = item['source']?.toString().trim() ?? '';
      final target = item['target']?.toString().trim() ?? '';
      if (source.isEmpty || target.isEmpty) throw const FormatException('每条术语都必须包含 source 和 target');
      final lang = item['lang']?.toString() ?? 'all';
      final category = item['category']?.toString() ?? '自定义';
      final protect = item['protect'] == true || lang == 'protect' || category == 'protect';
      if (protect && source != target) throw FormatException('保护型术语必须保持原文不变：$source');
      terms.add((source: source, target: target, note: item['note']?.toString(), category: category, lang: lang, protect: protect, enabled: item['enabled'] != false));
    }
    return _merge(terms, updateExisting: overwriteConflicts);
  }

  Future<int> importCsv(String content) async {
    final rows = _parseCsv(content.replaceFirst('\uFEFF', ''));
    if (rows.isEmpty) return 0;
    final header = rows.first.map((value) => value.trim().toLowerCase()).toList();
    final sourceIndex = header.indexOf('source');
    final targetIndex = header.indexOf('target');
    final noteIndex = header.indexOf('note');
    final categoryIndex = header.indexOf('category');
    final langIndex = header.indexOf('lang');
    final protectIndex = header.indexOf('protect');
    final enabledIndex = header.indexOf('enabled');
    if (sourceIndex < 0 || targetIndex < 0) throw const FormatException('CSV 第一行必须包含 source,target，可选 lang,note,category,protect');
    final terms = <({String source, String target, String? note, String category, String lang, bool protect, bool enabled})>[];
    for (final row in rows.skip(1)) {
      if (row.every((value) => value.trim().isEmpty)) continue;
      String field(int i, [String fallback = '']) => i >= 0 && i < row.length ? row[i].trim() : fallback;
      final source = field(sourceIndex);
      final target = field(targetIndex);
      final lang = field(langIndex, 'all');
      final category = field(categoryIndex, '自定义');
      final protect = field(protectIndex).toLowerCase() == 'true' || lang == 'protect' || category == 'protect';
      if (source.isEmpty || target.isEmpty) throw const FormatException('CSV 中存在空原文或空译文');
      if (protect && source != target) throw FormatException('保护型术语必须保持原文不变：$source');
      terms.add((source: source, target: target, note: noteIndex >= 0 ? field(noteIndex) : null, category: category, lang: lang, protect: protect, enabled: field(enabledIndex).toLowerCase() != 'false'));
    }
    return _merge(terms);
  }

  Future<int> _merge(List<({String source, String target, String? note, String category, String lang, bool protect, bool enabled})> terms, {bool updateExisting = true}) async {
    var inserted = 0;
    await database.transaction(() async {
      for (final term in terms) {
        final existing = await database.customSelect(
          'SELECT id FROM glossary WHERE source = ? AND lang = ? LIMIT 1',
          variables: [Variable.withString(term.source), Variable.withString(term.lang)],
        ).getSingleOrNull();
        if (existing == null) {
          await database.customStatement(
            'INSERT INTO glossary(project_id, source, target, note, category, lang, is_protected, is_enabled) VALUES(NULL, ?, ?, ?, ?, ?, ?, ?)',
            [term.source, term.target, term.note, term.category, term.lang, term.protect ? 1 : 0, term.enabled ? 1 : 0],
          );
          inserted++;
        } else if (updateExisting) {
          await database.customStatement(
            'UPDATE glossary SET target = ?, note = ?, category = ?, is_protected = ?, is_enabled = ? WHERE id = ?',
            [term.target, term.note, term.category, term.protect ? 1 : 0, term.enabled ? 1 : 0, existing.read<int>('id')],
          );
        }
      }
    });
    return inserted;
  }

  String _csvCell(String value) {
    if (!value.contains(',') && !value.contains('"') && !value.contains('\n') && !value.contains('\r')) return value;
    return '"${value.replaceAll('"', '""')}"';
  }

  List<List<String>> _parseCsv(String input) {
    final rows = <List<String>>[];
    var row = <String>[];
    final cell = StringBuffer();
    var quoted = false;
    for (var i = 0; i < input.length; i++) {
      final char = input[i];
      if (quoted) {
        if (char == '"' && i + 1 < input.length && input[i + 1] == '"') { cell.write('"'); i++; }
        else if (char == '"') { quoted = false; }
        else { cell.write(char); }
      } else if (char == '"' && cell.isEmpty) { quoted = true; }
      else if (char == ',') { row.add(cell.toString()); cell.clear(); }
      else if (char == '\n' || char == '\r') {
        if (char == '\r' && i + 1 < input.length && input[i + 1] == '\n') i++;
        row.add(cell.toString()); cell.clear(); rows.add(row); row = <String>[];
      } else { cell.write(char); }
    }
    if (quoted) throw const FormatException('CSV 引号未闭合');
    if (cell.isNotEmpty || row.isNotEmpty) { row.add(cell.toString()); rows.add(row); }
    return rows;
  }
}

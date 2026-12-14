import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import '../translation/translation_service.dart';
import 'app_database.dart';

class TranslationCacheEntry {
  const TranslationCacheEntry({
    required this.source, required this.sourceLanguage, required this.targetLanguage,
    required this.target, required this.model, required this.updatedAt,
  });
  final String source, sourceLanguage, targetLanguage, target, model;
  final int updatedAt;
}

class CacheImportPreview {
  const CacheImportPreview({required this.added, required this.updated, required this.unchanged, required this.entries});
  final int added, updated, unchanged;
  final List<Map<String, dynamic>> entries;
  int get conflicts => updated;
}

class TranslationMemoryRepository implements TranslationCache {
  TranslationMemoryRepository(this.database);
  final AppDatabase database;

  String _hash(String source, String sourceLanguage, String targetLanguage) {
    final normalized = TranslationTextNormalizer.normalize(source);
    return sha256.convert(utf8.encode('$sourceLanguage|$targetLanguage|$normalized')).toString();
  }

  @override
  Future<String?> lookup(String source, String sourceLanguage, String targetLanguage) async {
    final normalized = TranslationTextNormalizer.normalize(source);
    return (await lookupMany([normalized], sourceLanguage, targetLanguage))[normalized];
  }

  @override
  Future<Map<String, String>> lookupMany(List<String> sources, String sourceLanguage, String targetLanguage) async {
    final normalizedSources = sources.map(TranslationTextNormalizer.normalize).where((s) => s.isNotEmpty).toSet().toList();
    final results = <String, String>{};
    for (var offset = 0; offset < normalizedSources.length; offset += 500) {
      final chunk = normalizedSources.skip(offset).take(500).toList();
      final placeholders = List.filled(chunk.length, '?').join(',');
      final variables = <Variable<Object>>[
        Variable.withString(sourceLanguage), Variable.withString(targetLanguage),
        for (final source in chunk) Variable.withString(_hash(source, sourceLanguage, targetLanguage)),
      ];
      final rows = await database.customSelect(
        'SELECT source_text, target FROM cache WHERE source_language = ? AND target_language = ? AND source_hash IN ($placeholders)',
        variables: variables,
      ).get();
      for (final row in rows) { results[row.read<String>('source_text')] = row.read<String>('target'); }
    }
    return results;
  }

  @override
  Future<void> save(String source, String target, String sourceLanguage, String targetLanguage, String model) async {
    final normalized = TranslationTextNormalizer.normalize(source);
    if (normalized.isEmpty || target.trim().isEmpty) return;
    await database.customStatement('''
      INSERT INTO cache(source_hash, source_text, source_language, target_language, target, model, updated_at)
      VALUES(?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(source_hash) DO UPDATE SET source_text=excluded.source_text,
      target=excluded.target, model=excluded.model, updated_at=excluded.updated_at
    ''', [_hash(normalized, sourceLanguage, targetLanguage), normalized, sourceLanguage,
      targetLanguage, target, model, DateTime.now().millisecondsSinceEpoch]);
  }

  Future<int> count({String query = ''}) async {
    final q = query.trim();
    final row = await database.customSelect(
      'SELECT COUNT(*) AS total FROM cache ${q.isEmpty ? '' : 'WHERE source_text LIKE ? OR target LIKE ?'}',
      variables: [
        if (q.isNotEmpty) Variable.withString('%$q%'),
        if (q.isNotEmpty) Variable.withString('%$q%'),
      ],
    ).getSingle();
    return row.read<int>('total');
  }

  Future<int> countContainingSource(String term) async {
    final row = await database.customSelect(
      'SELECT COUNT(*) AS total FROM cache WHERE source_text LIKE ?',
      variables: [Variable.withString('%$term%')],
    ).getSingle();
    return row.read<int>('total');
  }

  Future<int> deleteContainingSource(String term) async {
    final count = await countContainingSource(term);
    await database.customStatement('DELETE FROM cache WHERE source_text LIKE ?', ['%$term%']);
    return count;
  }

  Future<List<TranslationCacheEntry>> list({int limit = 100, int offset = 0, String query = ''}) async {
    final q = query.trim();
    final rows = await database.customSelect(
      'SELECT source_text, source_language, target_language, target, model, updated_at FROM cache '
      '${q.isEmpty ? '' : 'WHERE source_text LIKE ? OR target LIKE ?'} ORDER BY updated_at DESC LIMIT ? OFFSET ?',
      variables: [
        if (q.isNotEmpty) Variable.withString('%$q%'),
        if (q.isNotEmpty) Variable.withString('%$q%'),
        Variable.withInt(limit), Variable.withInt(offset),
      ],
    ).get();
    return rows.map((r) => TranslationCacheEntry(
      source: r.read<String>('source_text'), sourceLanguage: r.read<String>('source_language'),
      targetLanguage: r.read<String>('target_language'), target: r.read<String>('target'),
      model: r.read<String>('model'), updatedAt: r.read<int>('updated_at'),
    )).toList();
  }

  Future<void> updateEntry(TranslationCacheEntry entry, String target) async {
    await database.customStatement(
      'UPDATE cache SET target = ?, updated_at = ? WHERE source_hash = ?',
      [target, DateTime.now().millisecondsSinceEpoch, _hash(entry.source, entry.sourceLanguage, entry.targetLanguage)],
    );
  }

  Future<void> deleteEntry(TranslationCacheEntry entry) async {
    await database.customStatement('DELETE FROM cache WHERE source_hash = ?',
      [_hash(entry.source, entry.sourceLanguage, entry.targetLanguage)]);
  }

  Future<int> clear() async {
    final before = await count();
    await database.customStatement('DELETE FROM cache');
    return before;
  }

  Future<String> exportJson() async {
    final rows = await database.customSelect(
      'SELECT source_text, source_language, target_language, target, model, updated_at FROM cache ORDER BY updated_at DESC',
    ).get();
    return const JsonEncoder.withIndent('  ').convert({
      'format': 'game-translator-memory-v1',
      'entries': rows.where((r) => r.read<String>('source_text').isNotEmpty).map((r) => {
        'source': r.read<String>('source_text'), 'sourceLanguage': r.read<String>('source_language'),
        'targetLanguage': r.read<String>('target_language'), 'target': r.read<String>('target'),
        'model': r.read<String>('model'), 'updatedAt': r.read<int>('updated_at'),
      }).toList(),
    });
  }

  Future<CacheImportPreview> previewImport(String content) async {
    final decoded = jsonDecode(content);
    final raw = decoded is Map ? decoded['entries'] : decoded;
    if (raw is! List) throw const FormatException('缓存 JSON 必须包含 entries 数组');
    final unique = <String, Map<String, dynamic>>{};
    for (final item in raw) {
      if (item is! Map) throw const FormatException('缓存条目格式无效');
      final source = TranslationTextNormalizer.normalize(item['source']?.toString() ?? '');
      final target = item['target']?.toString() ?? '';
      if (source.isEmpty || target.trim().isEmpty) continue;
      final sl = item['sourceLanguage']?.toString() ?? 'auto';
      final tl = item['targetLanguage']?.toString() ?? '简体中文';
      unique[_hash(source, sl, tl)] = {
        'source': source, 'sourceLanguage': sl, 'targetLanguage': tl, 'target': target,
        'model': item['model']?.toString() ?? 'imported',
        'updatedAt': (item['updatedAt'] as num?)?.toInt() ?? DateTime.now().millisecondsSinceEpoch,
      };
    }
    final existingTargets = <String, String>{};
    final hashes = unique.keys.toList();
    for (var offset = 0; offset < hashes.length; offset += 500) {
      final chunk = hashes.skip(offset).take(500).toList();
      final placeholders = List.filled(chunk.length, '?').join(',');
      final rows = await database.customSelect(
        'SELECT source_hash, target FROM cache WHERE source_hash IN ($placeholders)',
        variables: [for (final hash in chunk) Variable.withString(hash)],
      ).get();
      for (final row in rows) {
        existingTargets[row.read<String>('source_hash')] = row.read<String>('target');
      }
    }
    var added = 0, updated = 0, unchanged = 0;
    for (final item in unique.entries) {
      final oldTarget = existingTargets[item.key];
      if (oldTarget == null) { added++; }
      else if (oldTarget == item.value['target']) { unchanged++; }
      else { updated++; }
    }
    return CacheImportPreview(added: added, updated: updated, unchanged: unchanged, entries: unique.values.toList());
  }

  Future<int> applyImport(CacheImportPreview preview, {required bool overwrite}) async {
    await database.transaction(() async {
      for (final item in preview.entries) {
        final source = item['source'] as String;
        final sl = item['sourceLanguage'] as String;
        final tl = item['targetLanguage'] as String;
        final hash = _hash(source, sl, tl);
        final statement = overwrite
            ? '''
              INSERT INTO cache(source_hash, source_text, source_language, target_language, target, model, updated_at)
              VALUES(?, ?, ?, ?, ?, ?, ?)
              ON CONFLICT(source_hash) DO UPDATE SET source_text=excluded.source_text,
              target=excluded.target, model=excluded.model, updated_at=excluded.updated_at
            '''
            : '''
              INSERT OR IGNORE INTO cache(source_hash, source_text, source_language, target_language, target, model, updated_at)
              VALUES(?, ?, ?, ?, ?, ?, ?)
            ''';
        await database.customStatement(statement, [
          hash, source, sl, tl, item['target'], item['model'], item['updatedAt'],
        ]);
      }
    });
    return preview.added + (overwrite ? preview.updated : 0);
  }

  Future<int> importJson(String content) async {
    final preview = await previewImport(content);
    return applyImport(preview, overwrite: true);
  }
}

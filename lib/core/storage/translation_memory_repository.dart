import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import '../translation/translation_service.dart';
import 'app_database.dart';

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
  Future<Map<String, String>> lookupMany(
    List<String> sources,
    String sourceLanguage,
    String targetLanguage,
  ) async {
    final normalizedSources = sources
        .map(TranslationTextNormalizer.normalize)
        .where((source) => source.isNotEmpty)
        .toSet()
        .toList();
    final results = <String, String>{};
    // SQLite builds commonly cap bound variables at 999; leave room for language args.
    for (var offset = 0; offset < normalizedSources.length; offset += 500) {
      final chunk = normalizedSources.skip(offset).take(500).toList();
      final placeholders = List.filled(chunk.length, '?').join(',');
      final variables = <Variable<Object>>[
        Variable.withString(sourceLanguage),
        Variable.withString(targetLanguage),
        for (final source in chunk)
          Variable.withString(_hash(source, sourceLanguage, targetLanguage)),
      ];
      final rows = await database.customSelect(
        'SELECT source_text, target FROM cache WHERE source_language = ? AND target_language = ? AND source_hash IN ($placeholders)',
        variables: variables,
      ).get();
      for (final row in rows) {
        results[row.read<String>('source_text')] = row.read<String>('target');
      }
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

  Future<String> exportJson() async {
    final rows = await database.customSelect(
      'SELECT source_text, source_language, target_language, target, model, updated_at FROM cache ORDER BY updated_at DESC',
    ).get();
    return const JsonEncoder.withIndent('  ').convert({
      'format': 'game-translator-memory-v1',
      'entries': rows.map((row) => {
        'source': row.read<String>('source_text'),
        'sourceLanguage': row.read<String>('source_language'),
        'targetLanguage': row.read<String>('target_language'),
        'target': row.read<String>('target'),
        'model': row.read<String>('model'),
        'updatedAt': row.read<int>('updated_at'),
      }).toList(),
    });
  }

  Future<int> importJson(String content) async {
    final decoded = jsonDecode(content);
    final entries = decoded is Map ? decoded['entries'] : decoded;
    if (entries is! List) throw const FormatException('缓存 JSON 必须包含 entries 数组');
    var count = 0;
    await database.transaction(() async {
      for (final item in entries) {
        if (item is! Map) throw const FormatException('缓存条目格式无效');
        final source = TranslationTextNormalizer.normalize(item['source']?.toString() ?? '');
        final target = item['target']?.toString() ?? '';
        final sourceLanguage = item['sourceLanguage']?.toString() ?? 'auto';
        final targetLanguage = item['targetLanguage']?.toString() ?? '简体中文';
        if (source.isEmpty || target.trim().isEmpty) continue;
        await database.customStatement('''
          INSERT INTO cache(source_hash, source_text, source_language, target_language, target, model, updated_at)
          VALUES(?, ?, ?, ?, ?, ?, ?)
          ON CONFLICT(source_hash) DO UPDATE SET source_text=excluded.source_text,
          target=excluded.target, model=excluded.model, updated_at=excluded.updated_at
        ''', [_hash(source, sourceLanguage, targetLanguage), source, sourceLanguage, targetLanguage,
          target, item['model']?.toString() ?? 'imported',
          (item['updatedAt'] as num?)?.toInt() ?? DateTime.now().millisecondsSinceEpoch]);
        count++;
      }
    });
    return count;
  }
}

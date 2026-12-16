import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import '../translation/translation_service.dart';
import 'app_database.dart';

class TranslationCacheEntry {
  const TranslationCacheEntry({
    required this.source, required this.sourceLanguage, required this.targetLanguage,
    required this.target, required this.model, required this.updatedAt,
    this.projectId = 'global', this.isLocked = false, this.lastUsedAt = 0, this.glossaryStale = false,
  });
  final String source, sourceLanguage, targetLanguage, target, model;
  final int updatedAt;
  final String projectId;
  final bool isLocked;
  final int lastUsedAt;
  final bool glossaryStale;
}

class CacheImportPreview {
  const CacheImportPreview({required this.added, required this.updated, required this.unchanged, required this.entries});
  final int added, updated, unchanged;
  final List<Map<String, dynamic>> entries;
  int get conflicts => updated;
}

enum CacheRetentionMode { none, session, bounded, days7, days30, days90, unlimited }

class CachePolicy {
  const CachePolicy({this.mode = CacheRetentionMode.bounded, this.maxEntries = 20000, this.maxBytes = 50 * 1024 * 1024});
  final CacheRetentionMode mode;
  final int maxEntries;
  final int maxBytes;
  Map<String, dynamic> toJson() => {'mode': mode.name, 'maxEntries': maxEntries, 'maxBytes': maxBytes};
  factory CachePolicy.fromJson(Map<String, dynamic> json) => CachePolicy(
    mode: CacheRetentionMode.values.firstWhere((v) => v.name == json['mode'], orElse: () => CacheRetentionMode.bounded),
    maxEntries: ((json['maxEntries'] as num?)?.toInt() ?? 20000).clamp(100, 1000000).toInt(),
    maxBytes: ((json['maxBytes'] as num?)?.toInt() ?? 50 * 1024 * 1024).clamp(1024 * 1024, 2 * 1024 * 1024 * 1024).toInt(),
  );
}

class CacheUsage {
  const CacheUsage({required this.entries, required this.bytes});
  final int entries;
  final int bytes;
  String get formattedBytes => bytes < 1024 * 1024
      ? '${(bytes / 1024).toStringAsFixed(1)} KB'
      : '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

Map<String, Object?> _decodeCacheImport(String content, String projectId) {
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
    final key = projectId == 'global' ? '$sl|$tl|$source' : '$projectId|$sl|$tl|$source';
    final hash = sha256.convert(utf8.encode(key)).toString();
    unique[hash] = {
      'source': source, 'sourceLanguage': sl, 'targetLanguage': tl, 'target': target,
      'model': item['model']?.toString() ?? 'imported',
      'updatedAt': (item['updatedAt'] as num?)?.toInt() ?? DateTime.now().millisecondsSinceEpoch,
      'isLocked': item['isLocked'] == true,
    };
  }
  return {'entries': unique.values.toList(), 'hashes': unique.keys.toList()};
}

class TranslationMemoryRepository implements TranslationCache, LockAwareTranslationCache, GlossaryAwareTranslationCache, TranslationCacheWritePolicy, BatchTranslationCache {
  TranslationMemoryRepository(this.database);
  final AppDatabase database;
  String _projectId = 'global';
  static bool _sessionInitialized = false;
  static const _policyKey = 'translation_cache_policy_v1';
  static const _activeProjectKey = 'translation_cache_active_project_v1';
  CachePolicy? _cachedPolicy;
  int _pendingSaves = 0;
  Future<void> _activationQueue = Future<void>.value();

  Future<void> activateProject(String projectId) {
    final completer = Completer<void>();
    _activationQueue = _activationQueue.then((_) async {
      await _activateProjectNow(projectId);
    }).then((_) {
      if (!completer.isCompleted) completer.complete();
    }, onError: (Object error, StackTrace stack) {
      if (!completer.isCompleted) completer.completeError(error, stack);
    });
    return completer.future;
  }

  Future<void> _activateProjectNow(String projectId) async {
    final policy = await loadPolicy();
    if (policy.mode == CacheRetentionMode.session) {
      if (!_sessionInitialized) {
        await database.customStatement("DELETE FROM cache WHERE project_id <> 'global'");
        _sessionInitialized = true;
      }
      final rows = await database.customSelect('SELECT value FROM settings WHERE key = ?', variables: [Variable.withString(_activeProjectKey)]).get();
      final previous = rows.isEmpty ? null : rows.first.read<String>('value');
      if (previous != null && previous != projectId) {
        await database.customStatement('DELETE FROM cache WHERE project_id = ?', [previous]);
      }
      await database.customStatement('INSERT INTO settings(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value', [_activeProjectKey, projectId]);
    }
    _projectId = projectId;
    await _enforcePolicy(policy);
  }

  Future<CachePolicy> loadPolicy() async {
    final cached = _cachedPolicy;
    if (cached != null) return cached;
    final rows = await database.customSelect('SELECT value FROM settings WHERE key = ?', variables: [Variable.withString(_policyKey)]).get();
    if (rows.isEmpty) return _cachedPolicy = const CachePolicy();
    try { return _cachedPolicy = CachePolicy.fromJson(Map<String, dynamic>.from(jsonDecode(rows.first.read<String>('value')) as Map)); }
    catch (_) { return _cachedPolicy = const CachePolicy(); }
  }

  Future<void> savePolicy(CachePolicy policy) async {
    _cachedPolicy = policy;
    await database.customStatement('INSERT INTO settings(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value', [_policyKey, jsonEncode(policy.toJson())]);
    _pendingSaves = 0;
    await _enforcePolicy(policy);
  }

  String _hash(String source, String sourceLanguage, String targetLanguage, [String? projectId]) {
    final normalized = TranslationTextNormalizer.normalize(source);
    final scope = projectId ?? _projectId;
    final key = scope == 'global' ? '$sourceLanguage|$targetLanguage|$normalized' : '$scope|$sourceLanguage|$targetLanguage|$normalized';
    return sha256.convert(utf8.encode(key)).toString();
  }

  @override
  Future<String?> lookup(String source, String sourceLanguage, String targetLanguage) async {
    final normalized = TranslationTextNormalizer.normalize(source);
    return (await lookupMany([normalized], sourceLanguage, targetLanguage))[normalized];
  }

  @override
  Future<Map<String, String>> lookupLockedMany(List<String> sources, String sourceLanguage, String targetLanguage) async {
    final normalized = sources.map(TranslationTextNormalizer.normalize).where((s) => s.isNotEmpty).toSet().toList();
    final results = <String, String>{};
    for (var offset = 0; offset < normalized.length; offset += 500) {
      final chunk = normalized.skip(offset).take(500).toList();
      if (chunk.isEmpty) continue;
      final hashes = chunk.map((source) => _hash(source, sourceLanguage, targetLanguage)).toList();
      final placeholders = List.filled(hashes.length, '?').join(',');
      final rows = await database.customSelect(
        'SELECT source_text, target FROM cache WHERE project_id = ? AND is_locked = 1 AND source_hash IN ($placeholders)',
        variables: [Variable.withString(_projectId), for (final hash in hashes) Variable.withString(hash)],
      ).get();
      for (final row in rows) results[row.read<String>('source_text')] = row.read<String>('target');
      await database.customStatement('UPDATE cache SET last_used_at = ? WHERE project_id = ? AND is_locked = 1 AND source_hash IN ($placeholders)',
        [DateTime.now().millisecondsSinceEpoch, _projectId, ...hashes]);
    }
    return results;
  }

  @override
  Future<Map<String, String>> lookupMany(List<String> sources, String sourceLanguage, String targetLanguage) async {
    final normalizedSources = sources.map(TranslationTextNormalizer.normalize).where((s) => s.isNotEmpty).toSet().toList();
    final results = <String, String>{};
    for (var offset = 0; offset < normalizedSources.length; offset += 500) {
      final chunk = normalizedSources.skip(offset).take(500).toList();
      final placeholders = List.filled(chunk.length, '?').join(',');
      final variables = <Variable<Object>>[
        Variable.withString(_projectId), Variable.withString(sourceLanguage), Variable.withString(targetLanguage),
        for (final source in chunk) Variable.withString(_hash(source, sourceLanguage, targetLanguage)),
      ];
      final rows = await database.customSelect(
        'SELECT source_text, target FROM cache WHERE project_id = ? AND source_language = ? AND target_language = ? AND source_hash IN ($placeholders)',
        variables: variables,
      ).get();
      for (final row in rows) { results[row.read<String>('source_text')] = row.read<String>('target'); }
      if (chunk.isNotEmpty) {
        await database.customStatement('UPDATE cache SET last_used_at = ? WHERE project_id = ? AND source_hash IN ($placeholders)', [DateTime.now().millisecondsSinceEpoch, _projectId, ...chunk.map((s) => _hash(s, sourceLanguage, targetLanguage))]);
      }
    }
    final policy = await loadPolicy();
    if (policy.mode == CacheRetentionMode.days7 || policy.mode == CacheRetentionMode.days30 || policy.mode == CacheRetentionMode.days90) {
      await _enforcePolicy(policy);
    }
    return results;
  }

  @override
  @override
  Future<bool> canWrite() async => (await loadPolicy()).mode != CacheRetentionMode.none;

  Future<void> save(String source, String target, String sourceLanguage, String targetLanguage, String model) async {
    final normalized = TranslationTextNormalizer.normalize(source);
    if (normalized.isEmpty || target.trim().isEmpty) return;
    final policy = await loadPolicy();
    if (policy.mode == CacheRetentionMode.none) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await database.customStatement('''
      INSERT INTO cache(source_hash, source_text, source_language, target_language, target, model, updated_at, project_id, is_locked, last_used_at, glossary_stale)
      VALUES(?, ?, ?, ?, ?, ?, ?, ?, 0, ?, 0)
      ON CONFLICT(source_hash) DO UPDATE SET source_text=excluded.source_text,
      target=excluded.target, model=excluded.model, updated_at=excluded.updated_at,
      last_used_at=excluded.last_used_at
      WHERE cache.is_locked = 0
    ''', [_hash(normalized, sourceLanguage, targetLanguage), normalized, sourceLanguage,
      targetLanguage, target, model, now, _projectId, now]);
    _pendingSaves++;
    if (_pendingSaves >= 50) {
      _pendingSaves = 0;
      await _enforcePolicy(policy);
    }
  }

  @override
  Future<void> saveMany(List<TranslationCacheWrite> entries, {
    required String sourceLanguage,
    required String targetLanguage,
    required String model,
  }) async {
    if (entries.isEmpty) return;
    final policy = await loadPolicy();
    if (policy.mode == CacheRetentionMode.none) return;
    const chunkSize = 80;
    final now = DateTime.now().millisecondsSinceEpoch;
    await database.transaction(() async {
      for (var offset = 0; offset < entries.length; offset += chunkSize) {
        final chunk = entries.skip(offset).take(chunkSize).where((entry) =>
          TranslationTextNormalizer.normalize(entry.source).isNotEmpty && entry.target.trim().isNotEmpty
        ).toList();
        if (chunk.isEmpty) continue;
        final valuesSql = List.filled(chunk.length, '(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0)').join(',');
        final variables = <Object?>[];
        for (final entry in chunk) {
          final source = TranslationTextNormalizer.normalize(entry.source);
          variables.addAll([
            _hash(source, sourceLanguage, targetLanguage), source, sourceLanguage,
            targetLanguage, entry.target, model, now, _projectId, entry.locked ? 1 : 0, now,
          ]);
        }
        await database.customStatement('''
          INSERT INTO cache(source_hash, source_text, source_language, target_language, target, model, updated_at, project_id, is_locked, last_used_at, glossary_stale)
          VALUES $valuesSql
          ON CONFLICT(source_hash) DO UPDATE SET source_text=excluded.source_text,
          target=excluded.target, model=excluded.model, updated_at=excluded.updated_at,
          last_used_at=excluded.last_used_at,
          is_locked=MAX(cache.is_locked, excluded.is_locked), glossary_stale=0
          WHERE cache.is_locked = 0 OR excluded.is_locked = 1
        ''', variables);
      }
    });
    _pendingSaves += entries.length;
    if (_pendingSaves >= 50) {
      _pendingSaves = 0;
      await _enforcePolicy(policy);
    }
  }

  Future<int> count({String query = '', bool allProjects = false}) async {
    final q = query.trim();
    final row = await database.customSelect(
      'SELECT COUNT(*) AS total FROM cache WHERE ${allProjects ? '1=1' : 'project_id = ?'}${q.isEmpty ? '' : ' AND (source_text LIKE ? OR target LIKE ?)'}',
      variables: [
        if (!allProjects) Variable.withString(_projectId),
        if (q.isNotEmpty) Variable.withString('%$q%'),
        if (q.isNotEmpty) Variable.withString('%$q%'),
      ],
    ).getSingle();
    return row.read<int>('total');
  }

  Future<int> countContainingSource(String term) async {
    final row = await database.customSelect(
      'SELECT COUNT(*) AS total FROM cache WHERE project_id = ? AND source_text LIKE ?',
      variables: [Variable.withString(_projectId), Variable.withString('%$term%')],
    ).getSingle();
    return row.read<int>('total');
  }

  Future<int> markContainingSourceStale(String term) async {
    final row = await database.customSelect(
      'SELECT COUNT(*) AS total FROM cache WHERE project_id = ? AND source_text LIKE ?',
      variables: [Variable.withString(_projectId), Variable.withString('%$term%')],
    ).getSingle();
    await database.customStatement(
      'UPDATE cache SET glossary_stale = 1 WHERE project_id = ? AND source_text LIKE ?',
      [_projectId, '%$term%'],
    );
    return row.read<int>('total');
  }

  Future<int> deleteContainingSource(String term) async {
    final countRow = await database.customSelect('SELECT COUNT(*) AS total FROM cache WHERE project_id = ? AND is_locked = 0 AND source_text LIKE ?', variables: [Variable.withString(_projectId), Variable.withString('%$term%')]).getSingle();
    final count = countRow.read<int>('total');
    await database.customStatement('DELETE FROM cache WHERE project_id = ? AND is_locked = 0 AND source_text LIKE ?', [_projectId, '%$term%']);
    return count;
  }

  Future<List<TranslationCacheEntry>> list({int limit = 100, int offset = 0, String query = '', bool allProjects = false}) async {
    final q = query.trim();
    final rows = await database.customSelect(
      'SELECT source_text, source_language, target_language, target, model, updated_at, project_id, is_locked, last_used_at, glossary_stale FROM cache '
      'WHERE ${allProjects ? '1=1' : 'project_id = ?'}${q.isEmpty ? '' : ' AND (source_text LIKE ? OR target LIKE ?)'} ORDER BY updated_at DESC LIMIT ? OFFSET ?',
      variables: [
        if (!allProjects) Variable.withString(_projectId),
        if (q.isNotEmpty) Variable.withString('%$q%'),
        if (q.isNotEmpty) Variable.withString('%$q%'),
        Variable.withInt(limit), Variable.withInt(offset),
      ],
    ).get();
    return rows.map((r) => TranslationCacheEntry(
      source: r.read<String>('source_text'), sourceLanguage: r.read<String>('source_language'),
      targetLanguage: r.read<String>('target_language'), target: r.read<String>('target'),
      model: r.read<String>('model'), updatedAt: r.read<int>('updated_at'),
      projectId: r.read<String>('project_id'), isLocked: r.read<int>('is_locked') != 0,
      lastUsedAt: r.read<int>('last_used_at'), glossaryStale: r.read<int>('glossary_stale') != 0,
    )).toList();
  }

  Future<void> updateEntry(TranslationCacheEntry entry, String target) async {
    await database.customStatement(
      'UPDATE cache SET target = ?, updated_at = ?, last_used_at = ?, is_locked = 1, glossary_stale = 0 WHERE source_hash = ? AND project_id = ?',
      [target, DateTime.now().millisecondsSinceEpoch, DateTime.now().millisecondsSinceEpoch, _hash(entry.source, entry.sourceLanguage, entry.targetLanguage, entry.projectId), entry.projectId],
    );
  }

  Future<void> deleteEntry(TranslationCacheEntry entry) async {
    await database.customStatement('DELETE FROM cache WHERE source_hash = ?',
      [_hash(entry.source, entry.sourceLanguage, entry.targetLanguage, entry.projectId)]);
  }

  Future<CacheUsage> usage({bool allProjects = false}) async {
    final rows = await database.customSelect(
      'SELECT COUNT(*) AS total, COALESCE(SUM(length(CAST(source_text AS BLOB)) + length(CAST(target AS BLOB))), 0) AS bytes FROM cache WHERE ${allProjects ? '1=1' : 'project_id = ?'}',
      variables: [if (!allProjects) Variable.withString(_projectId)],
    ).get();
    return CacheUsage(entries: rows.first.read<int>('total'), bytes: rows.first.read<int>('bytes'));
  }

  Future<int> clear({bool allProjects = false, bool onlyUnlocked = false, bool onlyStale = false}) async {
    final where = <String>[];
    final vars = <Variable<Object>>[];
    if (!allProjects) { where.add('project_id = ?'); vars.add(Variable.withString(_projectId)); }
    if (onlyUnlocked) where.add('is_locked = 0');
    if (onlyStale) where.add('glossary_stale = 1');
    final clause = where.isEmpty ? '' : ' WHERE ${where.join(' AND ')}';
    final before = await database.customSelect('SELECT COUNT(*) AS total FROM cache$clause', variables: vars).getSingle();
    await database.customStatement('DELETE FROM cache$clause', vars.map((v) => v.value).toList());
    return before.read<int>('total');
  }

  Future<void> replaceAfterRetranslation(TranslationCacheEntry entry, String target, String model) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await database.customStatement(
      'UPDATE cache SET target = ?, model = ?, updated_at = ?, last_used_at = ?, is_locked = 0, glossary_stale = 0 WHERE source_hash = ? AND project_id = ?',
      [target, model, now, now, _hash(entry.source, entry.sourceLanguage, entry.targetLanguage, entry.projectId), entry.projectId],
    );
    await _enforcePolicy(await loadPolicy());
  }

  Future<int> markAllStale() async {
    final row = await database.customSelect('SELECT COUNT(*) AS total FROM cache WHERE project_id = ?', variables: [Variable.withString(_projectId)]).getSingle();
    await database.customStatement('UPDATE cache SET glossary_stale = 1 WHERE project_id = ?', [_projectId]);
    return row.read<int>('total');
  }

  Future<void> markGlossaryStale(TranslationCacheEntry entry) async {
    await database.customStatement('UPDATE cache SET glossary_stale = 1 WHERE source_hash = ? AND project_id = ?',
      [_hash(entry.source, entry.sourceLanguage, entry.targetLanguage, entry.projectId), entry.projectId]);
  }

  Future<void> saveLocked(String source, String target, String sourceLanguage, String targetLanguage, String model) async {
    if ((await loadPolicy()).mode == CacheRetentionMode.none) return;
    final normalized = TranslationTextNormalizer.normalize(source);
    if (normalized.isEmpty || target.trim().isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    await database.customStatement('''
      INSERT INTO cache(source_hash, source_text, source_language, target_language, target, model, updated_at, project_id, is_locked, last_used_at, glossary_stale)
      VALUES(?, ?, ?, ?, ?, ?, ?, ?, 1, ?, 0)
      ON CONFLICT(source_hash) DO UPDATE SET target=excluded.target, model=excluded.model,
      updated_at=excluded.updated_at, last_used_at=excluded.last_used_at, is_locked=1, glossary_stale=0
    ''', [_hash(normalized, sourceLanguage, targetLanguage), normalized, sourceLanguage, targetLanguage, target, model, now, _projectId, now]);
  }

  Future<void> _enforcePolicy(CachePolicy policy) async {
    // "none" disables future writes only. Existing entries remain readable
    // and are preserved until the user explicitly clears the cache.
    if (policy.mode == CacheRetentionMode.none) return;
    if (policy.mode == CacheRetentionMode.days7 || policy.mode == CacheRetentionMode.days30 || policy.mode == CacheRetentionMode.days90) {
      final days = policy.mode == CacheRetentionMode.days7 ? 7 : policy.mode == CacheRetentionMode.days30 ? 30 : 90;
      final cutoff = DateTime.now().subtract(Duration(days: days)).millisecondsSinceEpoch;
      await database.customStatement('DELETE FROM cache WHERE project_id = ? AND is_locked = 0 AND last_used_at < ?', [_projectId, cutoff]);
      return;
    }
    if (policy.mode != CacheRetentionMode.bounded) return;
    final totals = await database.customSelect(
      'SELECT COUNT(*) AS total, COALESCE(SUM(length(CAST(source_text AS BLOB)) + length(CAST(target AS BLOB))), 0) AS bytes FROM cache WHERE project_id = ? AND is_locked = 0',
      variables: [Variable.withString(_projectId)],
    ).getSingle();
    if (totals.read<int>('total') <= policy.maxEntries && totals.read<int>('bytes') <= policy.maxBytes) return;
    final rows = await database.customSelect(
      'SELECT source_hash, length(CAST(source_text AS BLOB)) + length(CAST(target AS BLOB)) AS bytes FROM cache WHERE project_id = ? AND is_locked = 0 ORDER BY CASE WHEN length(source_text) <= 120 THEN 0 ELSE 1 END, last_used_at DESC',
      variables: [Variable.withString(_projectId)],
    ).get();
    var kept = 0;
    var bytes = 0;
    final remove = <String>[];
    for (final row in rows) {
      final size = row.read<int>('bytes');
      if (kept >= policy.maxEntries || bytes + size > policy.maxBytes) {
        remove.add(row.read<String>('source_hash'));
      } else {
        kept++;
        bytes += size;
      }
    }
    for (var i = 0; i < remove.length; i += 400) {
      final chunk = remove.skip(i).take(400).toList();
      if (chunk.isEmpty) continue;
      final placeholders = List.filled(chunk.length, '?').join(',');
      await database.customStatement('DELETE FROM cache WHERE project_id = ? AND source_hash IN ($placeholders)', [_projectId, ...chunk]);
    }
  }

  Future<String> exportJson() async {
    final rows = await database.customSelect(
      'SELECT source_text, source_language, target_language, target, model, updated_at, project_id, is_locked FROM cache WHERE project_id = ? ORDER BY updated_at DESC',
      variables: [Variable.withString(_projectId)],
    ).get();
    return const JsonEncoder.withIndent('  ').convert({
      'format': 'game-translator-memory-v1',
      'entries': rows.where((r) => r.read<String>('source_text').isNotEmpty).map((r) => {
        'source': r.read<String>('source_text'), 'sourceLanguage': r.read<String>('source_language'),
        'targetLanguage': r.read<String>('target_language'), 'target': r.read<String>('target'),
        'model': r.read<String>('model'), 'updatedAt': r.read<int>('updated_at'),
        'projectId': r.read<String>('project_id'), 'isLocked': r.read<int>('is_locked') != 0,
      }).toList(),
    });
  }

  Future<CacheImportPreview> previewImport(String content) async {
    // Capture only sendable values. Reading _projectId inside the closure would
    // capture `this`, which also carries the Drift database connection and cannot
    // be sent to another isolate.
    final projectId = _projectId;
    final parsed = await Isolate.run(() => _decodeCacheImport(content, projectId));
    final entries = (parsed['entries'] as List).cast<Map<String, dynamic>>();
    final hashes = (parsed['hashes'] as List).cast<String>();
    final existingTargets = <String, String>{};
    for (var offset = 0; offset < hashes.length; offset += 500) {
      final chunk = hashes.skip(offset).take(500).toList();
      final placeholders = List.filled(chunk.length, '?').join(',');
      final rows = await database.customSelect(
        'SELECT source_hash, target FROM cache WHERE project_id = ? AND source_hash IN ($placeholders)',
        variables: [Variable.withString(_projectId), for (final hash in chunk) Variable.withString(hash)],
      ).get();
      for (final row in rows) {
        existingTargets[row.read<String>('source_hash')] = row.read<String>('target');
      }
    }
    var added = 0, updated = 0, unchanged = 0;
    for (var i = 0; i < entries.length; i++) {
      final oldTarget = existingTargets[hashes[i]];
      final target = entries[i]['target'];
      if (oldTarget == null) { added++; }
      else if (oldTarget == target) { unchanged++; }
      else { updated++; }
    }
    return CacheImportPreview(added: added, updated: updated, unchanged: unchanged, entries: entries);
  }

  Future<int> applyImport(CacheImportPreview preview, {required bool overwrite}) async {
    // 80 rows x 10 bound values stays below SQLite's conservative 999-variable limit.
    const chunkSize = 80;
    final entries = preview.entries;
    await database.transaction(() async {
      for (var offset = 0; offset < entries.length; offset += chunkSize) {
        final chunk = entries.skip(offset).take(chunkSize).toList();
        if (chunk.isEmpty) continue;
        final valuesSql = List.filled(chunk.length, '(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0)').join(',');
        final statement = overwrite
            ? '''
              INSERT INTO cache(source_hash, source_text, source_language, target_language, target, model, updated_at, project_id, is_locked, last_used_at, glossary_stale)
              VALUES $valuesSql
              ON CONFLICT(source_hash) DO UPDATE SET source_text=excluded.source_text,
              target=excluded.target, model=excluded.model, updated_at=excluded.updated_at,
              last_used_at=excluded.last_used_at, is_locked=excluded.is_locked, glossary_stale=0
              WHERE cache.is_locked = 0
            '''
            : '''
              INSERT OR IGNORE INTO cache(source_hash, source_text, source_language, target_language, target, model, updated_at, project_id, is_locked, last_used_at, glossary_stale)
              VALUES $valuesSql
            ''';
        final variables = <Object?>[];
        for (final item in chunk) {
          final source = item['source'] as String;
          final sl = item['sourceLanguage'] as String;
          final tl = item['targetLanguage'] as String;
          variables.addAll([
            _hash(source, sl, tl), source, sl, tl, item['target'], item['model'],
            item['updatedAt'], _projectId, item['isLocked'] == true ? 1 : 0, item['updatedAt'],
          ]);
        }
        await database.customStatement(statement, variables);
      }
    });
    await _enforcePolicy(await loadPolicy());
    return preview.added + (overwrite ? preview.updated : 0);
  }

  Future<int> importJson(String content) async {
    final preview = await previewImport(content);
    return applyImport(preview, overwrite: true);
  }
}

import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import '../models/entry.dart';
import 'app_database.dart';

class EntryRepository {
  EntryRepository(this.database);
  final AppDatabase database;

  String projectIdFor(String rootUri) => sha1.convert(utf8.encode(rootUri)).toString();

  Future<List<TranslationEntry>> loadEntries(String projectId) async {
    final rows = await database.customSelect(
      'SELECT id, file, locator, speaker, source, target, context, status FROM entries WHERE project_id = ? ORDER BY rowid',
      variables: [Variable.withString(projectId)],
    ).get();
    return rows.map((row) {
      final statusName = row.read<String>('status');
      final matching = EntryStatus.values.where((e) => e.name == statusName);
      final status = matching.isEmpty ? EntryStatus.fresh : matching.first;
      return TranslationEntry(
        id: row.read<String>('id'), file: row.read<String>('file'), locator: row.read<String>('locator'),
        speaker: row.readNullable<String>('speaker'), source: row.read<String>('source'),
        target: row.readNullable<String>('target'), context: row.readNullable<String>('context'), status: status,
      );
    }).toList();
  }

  Future<void> deleteProject(String projectId) async {
    await database.transaction(() async {
      await database.customStatement('DELETE FROM entries WHERE project_id = ?', [projectId]);
      await database.customStatement('DELETE FROM task_logs WHERE project_id = ?', [projectId]);
      await database.customStatement('DELETE FROM projects WHERE id = ?', [projectId]);
    });
  }

  /// Re-extraction updates changed text, preserves translations for unchanged
  /// source hashes, and removes entries that disappeared from the game files.
  Future<void> replaceEntries(String projectId, List<TranslationEntry> entries) async {
    await database.transaction(() async {
      final oldRows = await database.customSelect(
        'SELECT id FROM entries WHERE project_id = ?',
        variables: [Variable.withString(projectId)],
      ).get();
      await _upsertEntries(projectId, entries, preserveExistingTranslations: true);
      final keep = entries.map((e) => e.id).toSet();
      final stale = oldRows.map((row) => row.read<String>('id')).where((id) => !keep.contains(id)).toList();
      for (var offset = 0; offset < stale.length; offset += 400) {
        final chunk = stale.skip(offset).take(400).toList();
        if (chunk.isEmpty) continue;
        final placeholders = List.filled(chunk.length, '?').join(', ');
        await database.customStatement(
          'DELETE FROM entries WHERE project_id = ? AND id IN ($placeholders)',
          [projectId, ...chunk],
        );
      }
    });
  }

  /// Saves completed batches without deleting entries from other batches.
  Future<void> saveEntries(String projectId, List<TranslationEntry> entries) async {
    await database.transaction(() => _upsertEntries(projectId, entries, preserveExistingTranslations: false));
  }

  Future<void> _upsertEntries(String projectId, List<TranslationEntry> entries, {required bool preserveExistingTranslations}) async {
    if (entries.isEmpty) return;
    final targetUpdate = preserveExistingTranslations ? "CASE WHEN entries.source_hash = excluded.source_hash THEN entries.target ELSE NULL END" : "excluded.target";
    final statusUpdate = preserveExistingTranslations ? "CASE WHEN entries.source_hash = excluded.source_hash THEN entries.status ELSE 'fresh' END" : "excluded.status";
    // Batch rows into multi-value INSERTs. The previous version issued one
    // customStatement + one SHA-1 per row, which dominated write-back and
    // per-batch saves on projects with tens of thousands of entries.
    const chunkSize = 200;
    final rowPlaceholder = '(?, ?, ?, ?, ?, ?, ?, ?, ?, ?)';
    for (var offset = 0; offset < entries.length; offset += chunkSize) {
      final chunk = entries.skip(offset).take(chunkSize).toList();
      if (chunk.isEmpty) continue;
      final valuesSql = List.filled(chunk.length, rowPlaceholder).join(', ');
      final variables = <Object?>[];
      for (final entry in chunk) {
        final sourceHash = sha1.convert(utf8.encode(entry.source)).toString();
        variables.addAll([
          entry.id, projectId, entry.file, entry.locator, entry.speaker,
          entry.source, entry.target, entry.context, entry.status.name, sourceHash,
        ]);
      }
      await database.customStatement('''
        INSERT INTO entries(id, project_id, file, locator, speaker, source, target, context, status, source_hash)
        VALUES $valuesSql
        ON CONFLICT(id) DO UPDATE SET
          project_id=excluded.project_id,
          file=excluded.file,
          locator=excluded.locator,
          speaker=excluded.speaker,
          source=excluded.source,
          target=$targetUpdate,
          context=excluded.context,
          status=$statusUpdate,
          source_hash=excluded.source_hash
      ''', variables);
    }
  }
}

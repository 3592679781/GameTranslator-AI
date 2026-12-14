import 'dart:io';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Drift-backed SQLite store. Tables are created explicitly to keep this starter
/// independent of generated code; schema changes are versioned in this class.
class AppDatabase extends GeneratedDatabase {
  AppDatabase() : super(_openConnection());
  @override int get schemaVersion => 7;
  @override Iterable<TableInfo<Table, dynamic>> get allTables => const [];
  @override List<DatabaseSchemaEntity> get allSchemaEntities => const [];

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await customStatement('''CREATE TABLE projects(id TEXT PRIMARY KEY, name TEXT NOT NULL, engine TEXT NOT NULL, directory_uri TEXT NOT NULL, created_at INTEGER NOT NULL)''');
      await customStatement('''CREATE TABLE entries(id TEXT PRIMARY KEY, project_id TEXT NOT NULL, file TEXT NOT NULL, locator TEXT NOT NULL, speaker TEXT, source TEXT NOT NULL, target TEXT, context TEXT, status TEXT NOT NULL, source_hash TEXT NOT NULL)''');
      await customStatement('''CREATE TABLE glossary(id INTEGER PRIMARY KEY AUTOINCREMENT, project_id TEXT, source TEXT NOT NULL, target TEXT NOT NULL, note TEXT, category TEXT NOT NULL DEFAULT '自定义', lang TEXT NOT NULL DEFAULT 'all', is_protected INTEGER NOT NULL DEFAULT 0, is_enabled INTEGER NOT NULL DEFAULT 1)''');
      await customStatement('''CREATE TABLE cache(source_hash TEXT PRIMARY KEY, source_text TEXT NOT NULL, source_language TEXT NOT NULL, target_language TEXT NOT NULL, target TEXT NOT NULL, model TEXT NOT NULL, updated_at INTEGER NOT NULL, project_id TEXT NOT NULL DEFAULT 'global', is_locked INTEGER NOT NULL DEFAULT 0, last_used_at INTEGER NOT NULL DEFAULT 0, glossary_stale INTEGER NOT NULL DEFAULT 0)''');
      await customStatement('''CREATE TABLE settings(key TEXT PRIMARY KEY, value TEXT NOT NULL)''');
      await customStatement('''CREATE TABLE task_logs(id INTEGER PRIMARY KEY AUTOINCREMENT, task_id TEXT NOT NULL, project_id TEXT NOT NULL, project_name TEXT NOT NULL, event TEXT NOT NULL, message TEXT NOT NULL, completed INTEGER, total INTEGER, created_at INTEGER NOT NULL)''');
      await customStatement('''CREATE INDEX task_logs_project_id_id ON task_logs(project_id, id DESC)''');
      await customStatement('CREATE INDEX cache_project_id_idx ON cache(project_id)');
      await customStatement('CREATE INDEX cache_lru_idx ON cache(project_id, is_locked, last_used_at DESC)');
    },
    onUpgrade: (m, from, to) async {
      if (from < 2) {
      await customStatement('''CREATE TABLE task_logs(id INTEGER PRIMARY KEY AUTOINCREMENT, task_id TEXT NOT NULL, project_id TEXT NOT NULL, project_name TEXT NOT NULL, event TEXT NOT NULL, message TEXT NOT NULL, completed INTEGER, total INTEGER, created_at INTEGER NOT NULL)''');
      await customStatement('''CREATE INDEX task_logs_project_id_id ON task_logs(project_id, id DESC)''');
      }
      if (from < 3) {
        await customStatement("ALTER TABLE glossary ADD COLUMN category TEXT NOT NULL DEFAULT '自定义'");
      }
      if (from < 4) {
        await customStatement("ALTER TABLE glossary ADD COLUMN lang TEXT NOT NULL DEFAULT 'all'");
        await customStatement('ALTER TABLE glossary ADD COLUMN is_protected INTEGER NOT NULL DEFAULT 0');
      }
      if (from < 5) {
        await customStatement("ALTER TABLE cache ADD COLUMN source_text TEXT NOT NULL DEFAULT ''");
        await customStatement("ALTER TABLE cache ADD COLUMN source_language TEXT NOT NULL DEFAULT 'auto'");
        await customStatement("ALTER TABLE cache ADD COLUMN target_language TEXT NOT NULL DEFAULT '简体中文'");
      }
      if (from < 6) {
        await customStatement('ALTER TABLE glossary ADD COLUMN is_enabled INTEGER NOT NULL DEFAULT 1');
        await customStatement('CREATE INDEX cache_updated_at_idx ON cache(updated_at DESC)');
      }
      if (from < 7) {
        await customStatement("ALTER TABLE cache ADD COLUMN project_id TEXT NOT NULL DEFAULT 'global'");
        await customStatement('ALTER TABLE cache ADD COLUMN is_locked INTEGER NOT NULL DEFAULT 0');
        await customStatement('ALTER TABLE cache ADD COLUMN last_used_at INTEGER NOT NULL DEFAULT 0');
        await customStatement('ALTER TABLE cache ADD COLUMN glossary_stale INTEGER NOT NULL DEFAULT 0');
        await customStatement('UPDATE cache SET last_used_at = updated_at WHERE last_used_at = 0');
        await customStatement('CREATE INDEX cache_project_id_idx ON cache(project_id)');
        await customStatement('CREATE INDEX cache_lru_idx ON cache(project_id, is_locked, last_used_at DESC)');
      }
    },
  );
}

LazyDatabase _openConnection() => LazyDatabase(() async {
  final dir = await getApplicationDocumentsDirectory();
  return NativeDatabase.createInBackground(File(p.join(dir.path, 'game_translator.sqlite')));
});

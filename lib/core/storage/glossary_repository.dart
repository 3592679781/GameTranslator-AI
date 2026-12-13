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
}

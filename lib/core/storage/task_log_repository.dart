import 'package:drift/drift.dart';
import 'app_database.dart';

class TranslationTaskLog {
  const TranslationTaskLog({
    required this.id,
    required this.taskId,
    required this.projectId,
    required this.projectName,
    required this.event,
    required this.message,
    required this.createdAt,
    this.completed,
    this.total,
  });

  final int id;
  final String taskId;
  final String projectId;
  final String projectName;
  final String event;
  final String message;
  final int? completed;
  final int? total;
  final int createdAt;

  DateTime get createdAtDateTime =>
      DateTime.fromMillisecondsSinceEpoch(createdAt);
}

class TaskLogRepository {
  TaskLogRepository(this.database);

  final AppDatabase database;

  Future<void> add({
    required String taskId,
    required String projectId,
    required String projectName,
    required String event,
    required String message,
    int? completed,
    int? total,
  }) async {
    await database.customStatement(
      'INSERT INTO task_logs(task_id, project_id, project_name, event, message, completed, total, created_at) VALUES(?, ?, ?, ?, ?, ?, ?, ?)',
      [
        taskId,
        projectId,
        projectName,
        event,
        message,
        completed,
        total,
        DateTime.now().millisecondsSinceEpoch,
      ],
    );

    // Keep the local history bounded without touching translation entries.
    await database.customStatement(
      'DELETE FROM task_logs WHERE project_id = ? AND id NOT IN (SELECT id FROM task_logs WHERE project_id = ? ORDER BY id DESC LIMIT 200)',
      [projectId, projectId],
    );
  }

  Future<List<TranslationTaskLog>> loadRecent(
    String projectId, {
    int limit = 12,
  }) async {
    final rows = await database.customSelect(
      'SELECT id, task_id, project_id, project_name, event, message, completed, total, created_at FROM task_logs WHERE project_id = ? ORDER BY id DESC LIMIT ?',
      variables: [
        Variable.withString(projectId),
        Variable.withInt(limit.clamp(1, 100).toInt()),
      ],
    ).get();

    return rows.map((row) => TranslationTaskLog(
      id: row.read<int>('id'),
      taskId: row.read<String>('task_id'),
      projectId: row.read<String>('project_id'),
      projectName: row.read<String>('project_name'),
      event: row.read<String>('event'),
      message: row.read<String>('message'),
      completed: row.readNullable<int>('completed'),
      total: row.readNullable<int>('total'),
      createdAt: row.read<int>('created_at'),
    )).toList();
  }
}

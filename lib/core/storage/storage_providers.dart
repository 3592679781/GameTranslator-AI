import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'app_database.dart';
import 'entry_repository.dart';
import 'glossary_repository.dart';
import 'settings_repository.dart';
import 'task_log_repository.dart';
import 'translation_memory_repository.dart';

final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final database = AppDatabase();
  ref.onDispose(database.close);
  return database;
});
final entryRepositoryProvider = Provider<EntryRepository>((ref) => EntryRepository(ref.watch(appDatabaseProvider)));
final glossaryRepositoryProvider = Provider<GlossaryRepository>((ref) => GlossaryRepository(ref.watch(appDatabaseProvider)));
final translationMemoryRepositoryProvider = Provider<TranslationMemoryRepository>((ref) => TranslationMemoryRepository(ref.watch(appDatabaseProvider)));
final settingsRepositoryProvider = Provider<SettingsRepository>((ref) => SettingsRepository());

final taskLogRepositoryProvider = Provider<TaskLogRepository>(
  (ref) => TaskLogRepository(ref.watch(appDatabaseProvider)),
);

final taskLogsProvider = FutureProvider.family<List<TranslationTaskLog>, String>(
  (ref, projectId) =>
      ref.watch(taskLogRepositoryProvider).loadRecent(projectId, limit: 12),
);

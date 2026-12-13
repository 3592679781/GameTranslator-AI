import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/models/entry.dart';
import '../../core/storage/saf_game_project_service.dart';

class ProjectSession {
  const ProjectSession({this.project, this.entries = const []});
  final GameProjectWorkspace? project;
  final List<TranslationEntry> entries;
}

class ProjectSessionNotifier extends Notifier<ProjectSession> {
  @override ProjectSession build() => const ProjectSession();
  void setProject(GameProjectWorkspace? project) => state = ProjectSession(project: project);
  void setEntries(List<TranslationEntry> entries) => state = ProjectSession(project: state.project, entries: entries);
  void updateEntries(List<TranslationEntry> entries) => state = ProjectSession(project: state.project, entries: entries);
}

final projectSessionProvider = NotifierProvider<ProjectSessionNotifier, ProjectSession>(ProjectSessionNotifier.new);

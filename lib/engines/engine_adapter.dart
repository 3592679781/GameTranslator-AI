import '../core/models/entry.dart';

abstract interface class EngineAdapter {
  String get id;
  String get displayName;
  Future<bool> detect(String directoryUri);
  Future<List<TranslationEntry>> extract(String directoryUri);
  Future<void> apply(String directoryUri, List<TranslationEntry> entries, {required bool createBackup, String? targetLanguage});
}

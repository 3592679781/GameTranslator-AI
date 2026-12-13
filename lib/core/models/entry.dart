enum EntryStatus { fresh, translated, edited, skipped }

class TranslationEntry {
  const TranslationEntry({
    required this.id,
    required this.file,
    required this.locator,
    required this.source,
    this.speaker,
    this.target,
    this.context,
    this.status = EntryStatus.fresh,
  });

  final String id;
  final String file;
  final String locator;
  final String source;
  final String? speaker;
  final String? target;
  final String? context;
  final EntryStatus status;

  TranslationEntry copyWith({String? target, EntryStatus? status}) => TranslationEntry(
        id: id, file: file, locator: locator, source: source, speaker: speaker,
        target: target ?? this.target, context: context, status: status ?? this.status,
      );
}

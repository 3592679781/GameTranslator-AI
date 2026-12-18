import 'dart:core';

/// Decides whether a source string carries any translatable language content.
///
/// Real game scripts contain many rows that are only control codes, symbols
/// or punctuation (`...`, `?!`, `[mc]!`, `\C[1]`). Sending those to a model
/// reliably produces an empty translation, which the batch validator rejects
/// as a `FormatException`. Splitting the batch down to one row does not help,
/// so the task retries forever and stalls on "the last few entries".
///
/// Such rows are marked skipped instead of being sent to the model.
class TranslationEligibility {
  /// Control codes / placeholders that must not count as language content.
  static final _control = RegExp(
    r'\\[A-Za-z]+(?:\[[^\]]*\])?'
    r'|\[[^\]]*\]'
    r'|\{[^}]*\}'
    r'|<[^>]*>'
    r'|⟦\d+⟧'
    r'|%[sdif]'
    r'|\$\{[^}]*\}'
    r'|&[A-Za-z0-9#]+;',
  );

  /// Any letter (Latin, CJK, kana, Hangul, Cyrillic, ...) or digit.
  static final _languageChar = RegExp(r'[A-Za-z0-9\u00C0-\u024F\u0370-\u03FF'
      r'\u0400-\u04FF\u3040-\u30FF\u3400-\u4DBF\u4E00-\u9FFF'
      r'\uAC00-\uD7AF\uF900-\uFAFF]');

  static bool isTranslatable(String source) {
    var stripped = source.replaceAll(_control, '');
    if (stripped.trim().isEmpty) return false;
    return _languageChar.hasMatch(stripped);
  }

  /// True when [target] is a meaningful translation (not blank, not only
  /// punctuation). Mirrors the "pending" test used across the UI.
  static bool hasTranslation(String? target) =>
      target != null && target.trim().isNotEmpty;

  /// True when the entry no longer needs any model work: it either already
  /// has a translation, or its source carries no language to translate.
  static bool isDone(String source, String? target) =>
      hasTranslation(target) || !isTranslatable(source);
}

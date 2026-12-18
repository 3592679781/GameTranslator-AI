/// Fast multi-term substring matcher.
///
/// The old approach compiled a regex per term and re-scanned every source
/// text for every term: O(terms × texts) with a fresh RegExp allocation on
/// each check. For a typical补全 run (300 terms × 20k texts) that alone cost
/// ~9 seconds on a phone.
///
/// This matcher builds a single compiled alternation per language class and
/// scans each text once, so the cost is O(texts) after a one-time build.
/// Word-boundary semantics for ASCII terms are preserved exactly.
class TermMatcher {
  TermMatcher._(this._ascii, this._plain);

  final RegExp? _ascii;
  final List<String> _plain;

  /// [terms] are literal needles. ASCII word terms use whole-word boundaries;
  /// everything else uses plain substring matching, identical to the previous
  /// per-term behaviour.
  factory TermMatcher(Iterable<String> terms) {
    final ascii = <String>[];
    final plain = <String>[];
    for (final term in terms) {
      if (term.isEmpty) continue;
      if (RegExp(r'^[A-Za-z0-9 _+.-]+$').hasMatch(term)) {
        ascii.add(term);
      } else {
        plain.add(term);
      }
    }
    RegExp? asciiRe;
    if (ascii.isNotEmpty) {
      // Longest-first so alternation prefers the more specific term. Each
      // alternative keeps the original whole-word lookaround boundaries.
      final sorted = [...ascii]..sort((a, b) => b.length.compareTo(a.length));
      final pattern = sorted
          .map((t) => r'(?<![A-Za-z0-9_])' + RegExp.escape(t) + r'(?![A-Za-z0-9_])')
          .join('|');
      asciiRe = RegExp(pattern, caseSensitive: false);
    }
    return TermMatcher._(asciiRe, plain);
  }

  bool matches(String text) {
    final re = _ascii;
    if (re != null && re.hasMatch(text)) return true;
    for (final term in _plain) {
      if (text.contains(term)) return true;
    }
    return false;
  }
}

/// Matches a set of needles against concatenation-friendly haystacks by
/// lowercasing once. Used by the hot glossary filters that previously called
/// [String.toLowerCase] on the same text for every term.
class LowerTermMatcher {
  LowerTermMatcher(Iterable<String> terms)
      : _terms = terms.where((t) => t.isNotEmpty).map((t) => t.toLowerCase()).toList();

  final List<String> _terms;

  bool matchesLower(String lowerText) {
    for (final term in _terms) {
      if (lowerText.contains(term)) return true;
    }
    return false;
  }
}

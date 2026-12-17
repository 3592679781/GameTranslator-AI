class ProtectedText {
  const ProtectedText(this.text, this.tokens);
  final String text;
  final Map<String, String> tokens;
}

/// Protects engine control sequences from accidental model rewriting.
class PlaceholderGuard {
  static final _patterns = <RegExp>[
    // RPG Maker / RenPy (uppercase) and WOLF (lowercase) control
    // codes. WOLF is case-sensitive: \sysS is a distinct command, so
    // both cases are enumerated rather than using a case-insensitive
    // alternation that would also swallow prose like \EAh (\E + 'Ah').
    RegExp(r'\\(?:C|V|N|I|P|G|T|W|cself|c|cdb|sdb|udb|sys|sysS|self|v|s|f|sp|E)(?:\[[^\]]*\])?'),
    RegExp(r'\[[A-Za-z_][A-Za-z0-9_.]*\]'),
    RegExp(r'\{/?[A-Za-z][^}]*\}'),
    RegExp(r'%(?:\d+\$)?[sdif]'),
    RegExp(r'<br\s*/?>', caseSensitive: false),
  ];

  ProtectedText protect(String input) {
    final matches = <Match>[];
    for (final pattern in _patterns) { matches.addAll(pattern.allMatches(input)); }
    matches.sort((a, b) => a.start.compareTo(b.start));
    final unique = <Match>[];
    var end = -1;
    for (final match in matches) {
      if (match.start >= end) { unique.add(match); end = match.end; }
    }
    final tokens = <String, String>{};
    var output = input;
    for (var i = unique.length - 1; i >= 0; i--) {
      final match = unique[i];
      final token = '⟦${i + 1}⟧';
      tokens[token] = match.group(0)!;
      output = output.replaceRange(match.start, match.end, token);
    }
    return ProtectedText(output, tokens);
  }

  String restore(String translated, ProtectedText protected) {
    final actual = RegExp(r'⟦\d+⟧').allMatches(translated).map((m) => m.group(0)!).toList();
    final expected = protected.tokens.keys.toList()..sort((a, b) => int.parse(a.substring(1, a.length - 1)).compareTo(int.parse(b.substring(1, b.length - 1))));
    if (actual.length != expected.length) throw const FormatException('占位符数量不一致');
    for (var i = 0; i < expected.length; i++) {
      if (actual[i] != expected[i]) throw const FormatException('占位符顺序不一致');
    }
    var output = translated;
    for (final entry in protected.tokens.entries) {
      output = output.replaceAll(entry.key, entry.value);
    }
    if (RegExp(r'⟦\d+⟧').hasMatch(output)) throw const FormatException('存在未还原的占位符');
    return output;
  }
}

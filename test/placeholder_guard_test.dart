import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/core/translation/placeholder_guard.dart';

void main() {
  group('PlaceholderGuard', () {
    final guard = PlaceholderGuard();
    test('protects and restores RPG Maker / RenPy tokens', () {
      const input = r'Hello \\C[2] [player_name] {i}world{/i} %s';
      final protected = guard.protect(input);
      expect(protected.text, isNot(contains(r'\\C[2]')));
      expect(guard.restore(protected.text, protected), input);
    });
    test('protects HTML break tags including self-closing variants', () {
      const input = 'first<br>second<br/>third<br />fourth';
      final protected = guard.protect(input);
      expect(guard.restore(protected.text, protected), input);
    });
    test('rejects a missing token', () {
      final protected = guard.protect(r'Hello \\V[1]');
      expect(() => guard.restore('Hello', protected), throwsFormatException);
    });
    test('rejects tokens returned in a different order', () {
      final protected = guard.protect(r'\\C[1] one \\V[2] two');
      expect(() => guard.restore('⟦2⟧ one ⟦1⟧ two', protected), throwsFormatException);
    });
  });
}

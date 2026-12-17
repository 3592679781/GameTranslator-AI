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

    test('protects WOLF control codes without swallowing body prose', () {
      const input = r'\\E【系统错误】\\c[1]战斗\\c[0]\\cdb[21:78:0]\\cself[8]\\f[12]';
      final protected = guard.protect(input);
      expect(protected.text, isNot(contains(r'\\c[1]')));
      expect(protected.text, isNot(contains(r'\\cdb[21:78:0]')));
      expect(protected.text, contains('【系统错误】'));
      expect(protected.text, contains('战斗'));
      expect(guard.restore(protected.text, protected), input);
    });

    test('\\E followed by English prose is not swallowed', () {
      const input = r'\\EAh, welcome to the world of WOLF';
      final protected = guard.protect(input);
      expect(protected.text, contains('Ah, welcome'));
      expect(guard.restore(protected.text, protected), input);
    });
  });
}

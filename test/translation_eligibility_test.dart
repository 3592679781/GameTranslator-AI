import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/core/translation/translation_eligibility.dart';

void main() {
  group('TranslationEligibility', () {
    test('treats pure punctuation and control codes as untranslatable', () {
      for (final source in ['...', '?!', '[mc]!', '!!!', '?', '[sn]...', '\\C[1]']) {
        expect(TranslationEligibility.isTranslatable(source), isFalse,
            reason: 'source should be skipped: $source');
      }
    });

    test('keeps rows that contain any language character', () {
      for (final source in [
        'Hello world',
        '...but wait!',
        '「オーク」が現れた',
        '[mc] 你好',
        'Cock skill [cockskill]/[maxskill]',
      ]) {
        expect(TranslationEligibility.isTranslatable(source), isTrue,
            reason: 'source should be translated: $source');
      }
    });

    test('isDone covers translated rows and untranslatable rows', () {
      expect(TranslationEligibility.isDone('Hello', '你好'), isTrue);
      expect(TranslationEligibility.isDone('...', '...'), isTrue);
      expect(TranslationEligibility.isDone('...', null), isTrue);
      expect(TranslationEligibility.isDone('Hello', null), isFalse);
      expect(TranslationEligibility.isDone('Hello', '   '), isFalse);
    });
  });
}

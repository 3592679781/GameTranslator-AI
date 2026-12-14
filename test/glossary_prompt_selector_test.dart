import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/core/storage/glossary_repository.dart';

void main() {
  group('GlossaryRepository.selectPromptTerms', () {
    final terms = [
      const GlossaryTerm(id: 1, source: 'Orc', target: '兽人', category: 'monster', lang: 'en'),
      const GlossaryTerm(id: 2, source: 'オーク', target: '兽人', category: 'monster', lang: 'ja'),
      const GlossaryTerm(id: 3, source: 'Run', target: '逃跑', category: 'battle', lang: 'en'),
      const GlossaryTerm(id: 4, source: '<br>', target: '<br>', category: 'protect', lang: 'protect', protect: true),
      const GlossaryTerm(id: 5, source: 'Runaway', target: '逃亡者', category: 'custom', lang: 'en'),
      const GlossaryTerm(id: 6, source: 'Boss', target: 'BOSS', category: 'battle', lang: 'all'),
    ];

    test('injects only matching English terms and keeps whole-word boundaries', () {
      final selected = GlossaryRepository.selectPromptTerms(
        terms,
        ['An ORC attacks. Run away from the Boss.'],
        'English',
      );
      expect(selected, {'Boss': 'BOSS', 'Orc': '兽人', 'Run': '逃跑'});
      expect(selected.containsKey('<br>'), isFalse);
      expect(selected.containsKey('Runaway'), isFalse);
      expect(selected.containsKey('オーク'), isFalse);
    });

    test('selects Japanese terms for Japanese source text', () {
      final selected = GlossaryRepository.selectPromptTerms(
        terms,
        ['オークが現れた。'],
        '日本語',
      );
      expect(selected, {'オーク': '兽人'});
    });

    test('auto language can match both supported source languages', () {
      final selected = GlossaryRepository.selectPromptTerms(
        terms,
        ['Orc and オーク'],
        'auto',
      );
      expect(selected.keys, containsAll(['Orc', 'オーク']));
    });
  });
}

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

    test('matches every casing variant registered for the same term', () {
      final variants = [
        const GlossaryTerm(id: 10, source: 'Hero', target: '英雄A', lang: 'en'),
        const GlossaryTerm(id: 11, source: 'hero', target: '英雄B', lang: 'en'),
      ];
      final selected = GlossaryRepository.selectPromptTerms(
        variants,
        ['the HERO appears'],
        'English',
      );
      expect(selected, {'Hero': '英雄A', 'hero': '英雄B'});
    });
  });
  _termBenchmarkGroup();
}

void _termBenchmarkGroup() {
  group('GlossaryRepository.selectPromptTerms performance', () {
    test('selects terms across a large text set without per-term rescanning', () {
      final terms = List.generate(120, (i) => GlossaryTerm(
        id: i, source: 'term$i', target: '译$i', lang: 'en',
      ));
      final texts = List.generate(6000, (i) =>
        'line $i ordinary dialogue with no special words here');
      // Inject a few real matches so the result is meaningful.
      texts[10] = 'hero meets term7 in the forest';
      texts[500] = 'watch out for term99 ahead';
      final sw = Stopwatch()..start();
      final selected = GlossaryRepository.selectPromptTerms(terms, texts, 'English');
      sw.stop();
      expect(selected, {'term7': '译7', 'term99': '译99'});
      // One compiled alternation + single pass: must stay well below the old
      // O(terms x texts) cost (which was seconds for this size).
      expect(sw.elapsedMilliseconds, lessThan(2000),
        reason: 'took ${sw.elapsedMilliseconds}ms; glossary scan regressed to per-term rescanning');
    });
  });
}

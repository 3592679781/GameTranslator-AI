import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/core/agent/game_translation_agent.dart';
import 'package:game_translator_ai/core/models/entry.dart';
import 'package:game_translator_ai/core/storage/glossary_repository.dart';

void main() {
  group('AgentProjectContext', () {
    test('summarizes project and translation progress', () {
      final context = AgentProjectContext(
        projectName: 'Sample Game',
        engineName: 'Ren\'Py',
        entries: [
          const TranslationEntry(id: '1', file: 'script.rpy', locator: '1', source: 'Hello', target: '你好', status: EntryStatus.translated),
          const TranslationEntry(id: '2', file: 'script.rpy', locator: '2', source: 'World'),
        ],
        glossary: const [
          GlossaryTerm(id: 1, source: 'Hello', target: '你好'),
        ],
      );

      expect(context.summary, contains('项目：Sample Game'));
      expect(context.summary, contains('引擎：Ren\'Py'));
      expect(context.summary, contains('文本条目：2'));
      expect(context.summary, contains('已有译文：1'));
      expect(context.summary, contains('待翻译：1'));
    });

    test('flags translated entries that omit required glossary terms', () {
      final context = AgentProjectContext(
        entries: [
          const TranslationEntry(
            id: '1',
            file: 'script.rpy',
            locator: 'line 1',
            source: 'Meet Alice',
            target: '见面吧',
            status: EntryStatus.translated,
          ),
        ],
        glossary: const [
          GlossaryTerm(id: 1, source: 'Alice', target: '爱丽丝'),
        ],
      );

      expect(context.glossaryAudit(), contains('Alice'));
      expect(context.glossaryAudit(), contains('爱丽丝'));
    });

    test('selects only translations with placeholder or number mismatches', () async {
      final context = AgentProjectContext(
        entries: [
          const TranslationEntry(
            id: '1',
            file: 'script.rpy',
            locator: 'line 1',
            source: 'Hello {player}, level 12',
            target: '你好，等级 13',
            status: EntryStatus.translated,
          ),
          const TranslationEntry(
            id: '2',
            file: 'script.rpy',
            locator: 'line 2',
            source: 'Good morning',
            target: '早上好',
            status: EntryStatus.translated,
          ),
        ],
      );

      final findings = await context.qualityCandidates();
      expect(findings.length, 1);
      expect(findings.single.entry.id, '1');
      expect(findings.single.reasons.join(' '), contains('占位符'));
      expect(findings.single.reasons.join(' '), contains('数字'));
    });

    test('does not flag entries without applicable glossary terms', () {
      final context = AgentProjectContext(
        entries: [
          const TranslationEntry(
            id: '1',
            file: 'script.rpy',
            locator: 'line 1',
            source: 'Good morning',
            target: '早上好',
            status: EntryStatus.translated,
          ),
        ],
        glossary: const [
          GlossaryTerm(id: 1, source: 'Alice', target: '爱丽丝'),
        ],
      );

      expect(context.glossaryAudit(), contains('未发现明显不一致'));
    });
  });
}

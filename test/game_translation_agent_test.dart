import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/core/agent/game_translation_agent.dart';
import 'package:game_translator_ai/core/agent/agent_tool_protocol.dart';
import 'package:game_translator_ai/core/models/entry.dart';
import 'package:game_translator_ai/core/storage/glossary_repository.dart';
import 'package:game_translator_ai/core/translation/llm_client.dart';

void main() {

  group('Agent glossary safety rules', () {
    const protectedFlag = GlossaryTerm(
      id: 1, source: 'No', target: 'No', protect: true,
    );
    const protectedCategory = GlossaryTerm(
      id: 2, source: 'KEEP', target: 'KEEP', category: 'protect',
    );
    const protectedLanguage = GlossaryTerm(
      id: 3, source: 'KEEP', target: 'KEEP', lang: 'protect',
    );
    const softByContext = GlossaryTerm(
      id: 4, source: 'Cum', target: '精液', note: '按语境可译',
    );
    const softAlternative = GlossaryTerm(
      id: 5, source: 'NTR', target: '被绿', note: '亦可译“被绿”',
    );
    const notSoft = GlossaryTerm(
      id: 6, source: 'Term', target: '术语', note: '不可译',
    );

    test('recognizes protected terms from all persisted markers', () {
      expect(AgentGlossaryRules.isProtected(protectedFlag), isTrue);
      expect(AgentGlossaryRules.isProtected(protectedCategory), isTrue);
      expect(AgentGlossaryRules.isProtected(protectedLanguage), isTrue);
      expect(AgentGlossaryRules.isEnforced(protectedFlag), isFalse);
    });

    test('treats contextual and alternative notes as soft, not hard rules', () {
      expect(AgentGlossaryRules.isSoft(softByContext), isTrue);
      expect(AgentGlossaryRules.isSoft(softAlternative), isTrue);
      expect(AgentGlossaryRules.isEnforced(softByContext), isFalse);
      expect(AgentGlossaryRules.isSoft(notSoft), isFalse);
      expect(AgentGlossaryRules.isEnforced(notSoft), isTrue);
    });

    test('uses English word boundaries instead of unsafe substring matches', () {
      expect(AgentGlossaryRules.contains('Nooo…', 'No'), isFalse);
      expect(AgentGlossaryRules.contains('Nothiiiing!', 'Nothing'), isFalse);
      expect(AgentGlossaryRules.contains('Brat.', 'Brat'), isTrue);
      expect(AgentGlossaryRules.contains('YOUR cum', 'cum'), isTrue);
      expect(AgentGlossaryRules.contains('your CUM!', 'cum'), isTrue);
    });
  });



  group('WorkBuddy SSE chat response normalization', () {
    test('collects streamed assistant text into a chat completion', () {
      final decoded = decodeOpenAiChatResponse(
        'data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"Hello"},"finish_reason":null}]}\n'
        'data: {"choices":[{"index":0,"delta":{"content":" world"},"finish_reason":null}]}\n'
        'data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}\n'
        'data: [DONE]\n',
        operation: 'Agent',
      );
      final choices = decoded['choices'] as List;
      final message = (choices.first as Map)['message'] as Map;
      expect(message['content'], 'Hello world');
      expect((choices.first as Map)['finish_reason'], 'stop');
    });

    test('reassembles fragmented streamed tool calls and arguments', () {
      final decoded = decodeOpenAiChatResponse(
        'data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"read_project_","arguments":"{"}}]},"finish_reason":null}]}\n'
        'data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"name":"info","arguments":"}"}}]},"finish_reason":null}]}\n'
        'data: {"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}\n'
        'data: [DONE]\n',
        operation: 'Agent',
      );
      final message = ((decoded['choices'] as List).first as Map)['message'] as Map;
      final calls = message['tool_calls'] as List;
      expect(calls, hasLength(1));
      expect((calls.first as Map)['id'], 'call_1');
      expect(((calls.first as Map)['function'] as Map)['name'], 'read_project_info');
      expect(((calls.first as Map)['function'] as Map)['arguments'], '{}');
    });

    test('keeps multiple parallel tool calls in index order with CRLF events', () {
      final decoded = decodeOpenAiChatResponse(
        'data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"id":"call_b","type":"function","function":{"name":"search_glossary","arguments":"{}"}},{"index":0,"id":"call_a","type":"function","function":{"name":"read_project_info","arguments":"{}"}}]},"finish_reason":null}]}\r\n'
        'data: {"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}\r\n'
        'data: [DONE]\r\n',
        operation: 'Agent',
      );
      final message = ((decoded['choices'] as List).first as Map)['message'] as Map;
      final calls = message['tool_calls'] as List;
      expect(calls, hasLength(2));
      expect((calls[0] as Map)['id'], 'call_a');
      expect((calls[1] as Map)['id'], 'call_b');
      final parsed = AgentToolCallResponse.fromChatCompletion(decoded);
      expect(parsed.toolCalls.map((call) => call.name).toList(),
          ['read_project_info', 'search_glossary']);
    });

    test('rejects an invalid non-JSON non-SSE relay body clearly', () {
      expect(
        () => decodeOpenAiChatResponse('upstream unavailable', operation: 'Agent'),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('OpenAI relay response normalization', () {
    test('accepts an already decoded JSON object', () {
      expect(
        decodeOpenAiResponseObject({'choices': []}, operation: 'test')['choices'],
        isEmpty,
      );
    });

    test('decodes JSON returned as a string by a relay', () {
      final decoded = decodeOpenAiResponseObject(
        '{"choices":[{"message":{"content":"ok"}}]}',
        operation: 'Agent',
      );
      expect((decoded['choices'] as List).length, 1);
    });

    test('decodes a JSON string nested inside a string response', () {
      final decoded = decodeOpenAiResponseObject(
        '"{\\"choices\\":[]}"',
        operation: 'Agent',
      );
      expect(decoded['choices'], isEmpty);
    });

    test('returns a readable format error for plain text relay errors', () {
      expect(
        () => decodeOpenAiResponseObject('upstream unavailable', operation: 'Agent'),
        throwsA(isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('upstream unavailable'),
        )),
      );
    });
  });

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

    test('never selects manually edited entries for automatic QA', () async {
      final context = AgentProjectContext(
        entries: [
          const TranslationEntry(
            id: 'manual',
            file: 'script.rpy',
            locator: 'line 1',
            source: 'Hello {player}',
            target: '你好 {player}',
            status: EntryStatus.edited,
          ),
          const TranslationEntry(
            id: 'translated',
            file: 'script.rpy',
            locator: 'line 2',
            source: 'Hello {player}',
            target: '你好',
            status: EntryStatus.translated,
          ),
        ],
      );

      final findings = await context.qualityCandidates();
      expect(findings.map((item) => item.entry.id), ['translated']);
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
  group('Agent proofread score normalization', () {
    test('falls back to the same entry assessment when a suggestion omits scores', () {
      expect(AgentScoreNormalizer.resolve(null, max: 30, fallback: 24), 24);
      expect(AgentScoreNormalizer.resolve('not-a-number', max: 25, fallback: 18), 18);
      expect(AgentScoreNormalizer.resolve(12, max: 20, fallback: 18), 12);
    });

    test('clamps model scores to the documented dimension range', () {
      expect(AgentScoreNormalizer.resolve(99, max: 30, fallback: 0), 30);
      expect(AgentScoreNormalizer.resolve(-4, max: 25, fallback: 0), 0);
    });
  });

  group('Agent Function Calling protocol', () {
    test('publishes all seven tools using standard OpenAI function schema', () {
      final tools = AgentToolProtocol.openAiTools;
      expect(tools.length, 7);
      expect(tools.map((tool) => (tool['function'] as Map)['name']),
          containsAll(['read_project_info','read_text_entry','search_glossary','compare_translation','save_translation','supplement_untranslated','export_file']));
      expect(tools.every((tool) => tool['type'] == 'function'), isTrue);
      expect(
        tools.every((tool) {
          final fn = tool['function'] as Map;
          final params = fn['parameters'];
          return fn['description'] is String &&
              (fn['description'] as String).isNotEmpty &&
              params is Map &&
              params['type'] == 'object' &&
              params['properties'] is Map &&
              params['required'] is List;
        }),
        isTrue,
      );
    });

    test('supplement_untranslated takes no arguments and requires confirmation', () {
      final definition = AgentToolProtocol.byName['supplement_untranslated']!;
      expect(definition.requiresConfirmation, isTrue);
      expect(definition.parameters['type'], 'object');
      expect((definition.parameters['properties'] as Map).isEmpty, isTrue);
      expect((definition.parameters['required'] as List).isEmpty, isTrue);
      expect(definition.parameters['additionalProperties'], isFalse);
      const validator = AgentToolArgumentValidator();
      expect(validator.decodeAndValidate(definition, '{}'), isEmpty);
      expect(
        () => validator.decodeAndValidate(definition, '{"entry_id":"x"}'),
        throwsA(isA<FormatException>()),
      );
      final tool = AgentToolProtocol.openAiTools
          .firstWhere((item) => (item['function'] as Map)['name'] == 'supplement_untranslated');
      expect((tool['function'] as Map)['parameters'], definition.parameters);
    });

    test('validates required arguments and rejects unknown keys', () {
      const validator = AgentToolArgumentValidator();
      final definition = AgentToolProtocol.byName['read_text_entry']!;
      expect(
        () => validator.decodeAndValidate(definition, '{}'),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => validator.decodeAndValidate(definition, '{"entry_id":"abc","path":"../../game.exe"}'),
        throwsA(isA<FormatException>()),
      );
      expect(
        validator.decodeAndValidate(definition, '{"entry_id":"entry-1"}')['entry_id'],
        'entry-1',
      );
    });

    test('requires confirmation metadata for write tools', () {
      expect(AgentToolProtocol.byName['save_translation']!.requiresConfirmation, isTrue);
      expect(AgentToolProtocol.byName['export_file']!.requiresConfirmation, isTrue);
      expect(AgentToolProtocol.byName['read_project_info']!.requiresConfirmation, isFalse);
    });

    test('parses standard tool_calls response', () {
      final parsed = AgentToolCallResponse.fromChatCompletion({
        'choices': [{
          'message': {
            'role': 'assistant',
            'content': null,
            'tool_calls': [{
              'id': 'call-1',
              'type': 'function',
              'function': {'name':'read_project_info','arguments':'{}'},
            }],
          },
          'finish_reason': 'tool_calls',
        }],
      });
      expect(parsed.hasToolCalls, isTrue);
      expect(parsed.toolCalls.single.name, 'read_project_info');
    });
  });


    test('rejects malformed JSON, wrong types, bounds and enum values', () {
      const validator = AgentToolArgumentValidator();
      final readEntry = AgentToolProtocol.byName['read_text_entry']!;
      final glossary = AgentToolProtocol.byName['search_glossary']!;
      final export = AgentToolProtocol.byName['export_file']!;
      expect(() => validator.decodeAndValidate(readEntry, '{not-json'), throwsA(isA<FormatException>()));
      expect(() => validator.decodeAndValidate(readEntry, '{"entry_id":12}'), throwsA(isA<FormatException>()));
      expect(() => validator.decodeAndValidate(glossary, '{"query":"hero","limit":31}'), throwsA(isA<FormatException>()));
      expect(() => validator.decodeAndValidate(export, '{"format":"exe"}'), throwsA(isA<FormatException>()));
    });

    test('rejects malformed tool call envelopes and empty model responses', () {
      expect(() => AgentToolCall.fromJson({
        'id': 'call-1', 'type': 'custom',
        'function': {'name': 'read_project_info', 'arguments': '{}'},
      }), throwsA(isA<FormatException>()));
      expect(() => AgentToolCallResponse.fromChatCompletion({
        'choices': [{'message': {'role': 'assistant', 'content': null}}],
      }), throwsA(isA<FormatException>()));
    });

    test('cancellation is idempotent and exposes the cancelled state', () {
      final control = AgentRunControl();
      expect(control.isCancelled, isFalse);
      control.cancel();
      expect(control.isCancelled, isTrue);
      control.cancel();
      expect(control.isCancelled, isTrue);
    });


  group('AgentContextWindow', () {
    test('retains recent turns and labels older excerpts', () {
      const window = AgentContextWindow(
        maxCharacters: 1200,
        recentMessageCount: 2,
        recentMessageCharacters: 300,
        olderExcerptCharacters: 80,
      );
      final history = List.generate(10, (index) => '用户：第 $index 条请求 ' + ('内容' * 40));
      final compacted = window.compactHistory(history);
      expect(compacted.join(' '), contains('历史摘录'));
      expect(compacted.join(' '), contains('第 8 条请求'));
      expect(compacted.join(' '), contains('第 9 条请求'));
      expect(compacted.join(' ').length, lessThanOrEqualTo(1200));
    });

    test('preserves the newest message when older recent turns exceed budget', () {
      const window = AgentContextWindow(
        maxCharacters: 100,
        recentMessageCount: 3,
        recentMessageCharacters: 90,
      );
      final compacted = window.compactHistory([
        '旧消息 ' + ('甲' * 80),
        '中间消息 ' + ('乙' * 80),
        '最新用户请求：继续开发 Agent',
      ]);
      expect(compacted.join(' '), contains('最新用户请求：继续开发 Agent'));
      expect(compacted.join(' ').length, lessThanOrEqualTo(100));
    });

    test('does not truncate short conversations and estimates tokens', () {
      const window = AgentContextWindow();
      final messages = ['用户：你好', 'Agent：你好，有什么需要？'];
      expect(window.compactHistory(messages), messages);
      expect(window.estimateTokens('12345678'), 2);
    });
  });

}

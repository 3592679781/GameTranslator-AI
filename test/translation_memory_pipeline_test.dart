import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/core/models/entry.dart';
import 'package:game_translator_ai/core/translation/llm_client.dart';
import 'package:game_translator_ai/core/translation/translation_service.dart';

class _FakeClient extends LlmClient {
  _FakeClient() : super(const LlmConfig(baseUrl: 'https://example.invalid/v1', model: 'test-model', apiKeys: ['test-key']));
  int calls = 0;
  List<Map<String, String>> lastItems = const [];
  @override
  Future<List<String>> translateBatch(List<Map<String, String>> items, {
    required String sourceLanguage, required String targetLanguage, Map<String, String> glossary = const {},
  }) async {
    calls++;
    lastItems = items;
    return items.map((item) => '译:${item['source']}').toList();
  }
}

class _EmptyOutputClient extends _FakeClient {
  @override
  Future<List<String>> translateBatch(List<Map<String, String>> items, {
    required String sourceLanguage,
    required String targetLanguage,
    Map<String, String> glossary = const {},
  }) async {
    calls++;
    return List<String>.filled(items.length, '');
  }
}

class _FailsFirstBatchClient extends _FakeClient {
  int attempts = 0;
  @override
  Future<List<String>> translateBatch(List<Map<String, String>> items, {
    required String sourceLanguage, required String targetLanguage, Map<String, String> glossary = const {},
  }) async {
    attempts++;
    if (attempts == 1) throw StateError('模拟单批次失败');
    return items.map((item) => '译:${item['source']}').toList();
  }
}

class _RateLimitedOnceClient extends _FakeClient {
  int attempts = 0;
  int active = 0;
  int peakActive = 0;

  @override
  Future<List<String>> translateBatch(List<Map<String, String>> items, {
    required String sourceLanguage,
    required String targetLanguage,
    Map<String, String> glossary = const {},
  }) async {
    attempts++;
    active++;
    if (active > peakActive) peakActive = active;
    try {
      if (attempts == 1) {
        throw DioException(
          requestOptions: RequestOptions(path: '/chat/completions'),
          response: Response(
            requestOptions: RequestOptions(path: '/chat/completions'),
            statusCode: 429,
          ),
          type: DioExceptionType.badResponse,
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
      return items.map((item) => '译:${item['source']}').toList();
    } finally {
      active--;
    }
  }
}

class _Memory implements TranslationCache {
  final Map<String, String> values = {};
  int lookups = 0;
  int saves = 0;
  String _key(String source, String from, String to) => '$from|$to|${TranslationTextNormalizer.normalize(source)}';
  @override
  Future<String?> lookup(String source, String sourceLanguage, String targetLanguage) async {
    lookups++;
    return values[_key(source, sourceLanguage, targetLanguage)];
  }
  @override
  Future<Map<String, String>> lookupMany(List<String> sources, String sourceLanguage, String targetLanguage) async {
    lookups++;
    return {for (final source in sources) if (values.containsKey(_key(source, sourceLanguage, targetLanguage))) source: values[_key(source, sourceLanguage, targetLanguage)]!};
  }
  @override
  Future<void> save(String source, String target, String sourceLanguage, String targetLanguage, String model) async {
    saves++;
    values[_key(source, sourceLanguage, targetLanguage)] = target;
  }
}

class _NoSaveMemory extends _Memory implements TranslationCacheWritePolicy {
  @override
  Future<bool> canWrite() async => false;
}

class _FailingMemory extends _Memory {
  @override
  Future<void> save(String source, String target, String sourceLanguage, String targetLanguage, String model) async {
    saves++;
    throw StateError('模拟数据库写入失败');
  }
}

class _LockedMemory extends _Memory implements LockAwareTranslationCache {
  final Map<String, String> lockedValues = {};
  @override
  Future<Map<String, String>> lookupLockedMany(List<String> sources, String sourceLanguage, String targetLanguage) async {
    return {
      for (final source in sources)
        if (lockedValues.containsKey(_key(source, sourceLanguage, targetLanguage)))
          source: lockedValues[_key(source, sourceLanguage, targetLanguage)]!,
    };
  }
}

class _GlossaryMemory extends _Memory implements GlossaryAwareTranslationCache, LockAwareTranslationCache {
  final Map<String, String> lockedValues = {};
  @override
  Future<void> saveLocked(String source, String target, String sourceLanguage, String targetLanguage, String model) async {
    lockedValues[_key(source, sourceLanguage, targetLanguage)] = target;
  }
  @override
  Future<Map<String, String>> lookupLockedMany(List<String> sources, String sourceLanguage, String targetLanguage) async {
    return {
      for (final source in sources)
        if (lockedValues.containsKey(_key(source, sourceLanguage, targetLanguage)))
          source: lockedValues[_key(source, sourceLanguage, targetLanguage)]!,
    };
  }
}

TranslationEntry _entry(String id, String source) => TranslationEntry(id: id, file: 'script.txt', locator: id, source: source);

void main() {
  group('Translation memory pipeline', () {
    test('skips symbol/control-only rows instead of stalling the batch', () async {
      final client = _FakeClient();
      final result = await TranslationService(client).translate(
        entries: [
          _entry('1', 'Hello'),
          _entry('2', '...'),
          _entry('3', '[mc]!'),
        ],
        sourceLanguage: 'English',
        targetLanguage: '简体中文',
        batchSize: 10,
        maxRetries: 0,
        maxConcurrentBatches: 1,
        contextWindow: 0,
      );
      // Only the row with language content reaches the model.
      expect(client.calls, 1);
      expect(client.lastItems.map((item) => item['source']).toList(), ['Hello']);
      expect(result[0].target, '译:Hello');
      // Untranslatable rows are copied through and marked skipped.
      expect(result[1].target, '...');
      expect(result[1].status, EntryStatus.skipped);
      expect(result[2].target, '[mc]!');
      expect(result[2].status, EntryStatus.skipped);
    });

    test('does not call the model when every row is untranslatable', () async {
      final client = _FakeClient();
      final result = await TranslationService(client).translate(
        entries: [_entry('1', '...'), _entry('2', '?!')],
        sourceLanguage: 'English',
        targetLanguage: '简体中文',
        batchSize: 10,
        maxRetries: 0,
        maxConcurrentBatches: 1,
        contextWindow: 0,
      );
      expect(client.calls, 0);
      expect(result.every((entry) => entry.status == EntryStatus.skipped), isTrue);
    });

    test('backs off request concurrency on 429 and releases slots during retry', () async {
      final client = _RateLimitedOnceClient();
      final result = await TranslationService(client).translate(
        entries: [_entry('1', 'Hello'), _entry('2', 'World')],
        sourceLanguage: 'English',
        targetLanguage: '简体中文',
        batchSize: 1,
        maxRetries: 1,
        maxConcurrentBatches: 2,
        contextWindow: 0,
      );
      expect(result.map((entry) => entry.target).toList(), ['译:Hello', '译:World']);
      expect(client.attempts, 3);
      expect(client.peakActive, lessThanOrEqualTo(2));
    });

    test('continues later batches after one batch fails and reports only failed rows', () async {
      final client = _FailsFirstBatchClient();
      final saved = <String>[];
      Object? failure;
      try {
        await TranslationService(client).translate(
          entries: [_entry('1', 'First'), _entry('2', 'Second'), _entry('3', 'Third')],
          sourceLanguage: 'English',
          targetLanguage: '简体中文',
          batchSize: 1,
          maxRetries: 0,
          maxConcurrentBatches: 1,
          contextWindow: 0,
          onBatchCompleted: (entries) async {
            saved.addAll(entries.where((entry) => entry.target?.isNotEmpty == true).map((entry) => entry.id));
          },
        );
      } catch (error) {
        failure = error;
      }
      expect(failure, isA<TranslationBatchException>());
      final batchFailure = failure as TranslationBatchException;
      expect(batchFailure.entryIndexes, [0]);
      expect(client.attempts, 3);
      expect(saved, containsAll(['2', '3']));
    });

    test('batch persistence callback receives only changed rows, not full task snapshots', () async {
      final client = _FakeClient();
      final savedIds = <String>[];
      await TranslationService(client).translate(
        entries: [_entry('1', 'Alpha'), _entry('2', 'Beta'), _entry('3', 'Gamma')],
        sourceLanguage: 'English',
        targetLanguage: '简体中文',
        batchSize: 1,
        maxRetries: 0,
        maxConcurrentBatches: 1,
        contextWindow: 0,
        onBatchCompleted: (changed) async {
          expect(changed, hasLength(1));
          savedIds.add(changed.single.id);
        },
      );
      expect(savedIds, ['1', '2', '3']);
    });

    test('does not mark an empty model translation as completed', () async {
      final client = _EmptyOutputClient();
      await expectLater(
        TranslationService(client).translate(
          entries: [_entry('empty', 'Text that must be translated')],
          sourceLanguage: 'English',
          targetLanguage: '简体中文',
          batchSize: 1,
          maxRetries: 0,
          maxConcurrentBatches: 1,
          contextWindow: 0,
        ),
        throwsA(isA<TranslationBatchException>().having(
          (error) => error.entryIndexes,
          'failed entry indexes',
          [0],
        )),
      );
      expect(client.calls, 1);
    });

    test('normalizes line endings, non-breaking spaces and repeated whitespace', () {
      expect(TranslationTextNormalizer.normalize('  Hello\u00A0  world\r\n  next\t line  '), 'Hello world\nnext line');
    });
    test('exact glossary translation overrides a conflicting cached translation', () async {
      final client = _FakeClient();
      final cache = _GlossaryMemory()..values['English|简体中文|Dragon'] = '缓存里的龙译法';
      TranslationStats? stats;
      final result = await TranslationService(client, cache: cache).translate(
        entries: [_entry('1', 'Dragon')], sourceLanguage: 'English', targetLanguage: '简体中文',
        glossary: const {'Dragon': '术语表固定译法'},
        onStats: (value) => stats = value,
      );
      expect(result.single.target, '术语表固定译法');
      expect(client.calls, 0);
      expect(cache.lookups, 0);
      expect(cache.saves, 0);
      expect(cache.lockedValues['English|简体中文|Dragon'], '术语表固定译法');
      expect(stats?.cacheWrites, 1);
      expect(stats?.glossaryHits, 1);
      expect(stats?.cacheHits, 0);
      expect(stats?.apiRequests, 0);
    });
    test('active glossary terms invalidate conflicting sentence cache entries', () async {
      final client = _FakeClient();
      final cache = _Memory()..values['English|简体中文|Dragon appears'] = '龙出现了';
      TranslationStats? stats;
      final result = await TranslationService(client, cache: cache).translate(
        entries: [_entry('1', 'Dragon appears')],
        sourceLanguage: 'English',
        targetLanguage: '简体中文',
        glossary: const {'Dragon': '巨龙'},
        onStats: (value) => stats = value,
        contextWindow: 0,
      );
      expect(client.calls, 1);
      expect(result.single.target, '译:Dragon appears');
      expect(stats?.glossaryHits, 1);
      expect(stats?.cacheHits, 0);
      expect(stats?.apiRequests, 1);
    });
    test('exact glossary translations are saved as locked cache entries', () async {
      final client = _FakeClient();
      final cache = _GlossaryMemory();
      final first = await TranslationService(client, cache: cache).translate(
        entries: [_entry('1', 'Dragon')],
        sourceLanguage: 'English',
        targetLanguage: '简体中文',
        glossary: const {'Dragon': '巨龙'},
      );
      expect(first.single.target, '巨龙');
      expect(cache.lockedValues['English|简体中文|Dragon'], '巨龙');

      final second = await TranslationService(client, cache: cache).translate(
        entries: [_entry('2', 'Dragon')],
        sourceLanguage: 'English',
        targetLanguage: '简体中文',
      );
      expect(second.single.target, '巨龙');
      expect(client.calls, 0);
    });
    test('locked cache wins over changed exact glossary terms', () async {
      final client = _FakeClient();
      final cache = _LockedMemory()
        ..lockedValues['English|简体中文|Dragon'] = '人工校对的旧译名';
      TranslationStats? stats;
      final result = await TranslationService(client, cache: cache).translate(
        entries: [_entry('1', 'Dragon')],
        sourceLanguage: 'English',
        targetLanguage: '简体中文',
        glossary: const {'Dragon': '术语表的新译名'},
        onStats: (value) => stats = value,
      );
      expect(result.single.target, '人工校对的旧译名');
      expect(client.calls, 0);
      expect(stats?.cacheHits, 1);
      expect(stats?.apiRequests, 0);
    });
    test('keeps already translated entries and sends only pending entries to the model', () async {
      final client = _FakeClient();
      var savedSnapshots = 0;
      final result = await TranslationService(client).translate(
        entries: [
          _entry('1', 'Already translated').copyWith(
            target: '已经翻译',
            status: EntryStatus.translated,
          ),
          _entry('2', 'Still pending'),
        ],
        sourceLanguage: 'English',
        targetLanguage: '简体中文',
        contextWindow: 0,
        onBatchCompleted: (_) async { savedSnapshots++; },
      );
      expect(client.calls, 1);
      expect(client.lastItems.map((item) => item['source']).toList(), ['Still pending']);
      expect(result.map((entry) => entry.target).toList(), ['已经翻译', '译:Still pending']);
      expect(savedSnapshots, 1);
    });

    test('cache hit skips AI translation', () async {
      final client = _FakeClient();
      final cache = _Memory()..values['English|简体中文|Hello'] = '你好（缓存）';
      TranslationStats? stats;
      final result = await TranslationService(client, cache: cache).translate(
        entries: [_entry('1', 'Hello')], sourceLanguage: 'English', targetLanguage: '简体中文',
        onStats: (value) => stats = value,
      );
      expect(result.single.target, '你好（缓存）');
      expect(client.calls, 0);
      expect(cache.saves, 0);
      expect(stats?.cacheHits, 1);
      expect(stats?.apiRequests, 0);
    });
    test('normalized duplicate lines call AI once and share the validated result', () async {
      final client = _FakeClient();
      final cache = _Memory();
      TranslationStats? stats;
      final result = await TranslationService(client, cache: cache).translate(
        entries: [_entry('1', 'Hello  world'), _entry('2', 'Hello world')],
        sourceLanguage: 'English', targetLanguage: '简体中文', contextWindow: 0,
        onStats: (value) => stats = value,
      );
      expect(client.calls, 1);
      expect(result.map((entry) => entry.target).toList(), ['译:Hello  world', '译:Hello  world']);
      expect(cache.saves, 1);
      expect(stats?.apiRequests, 1);
    });
    test('reports cache writes skipped by the no-save policy without failing translation', () async {
      final client = _FakeClient();
      final cache = _NoSaveMemory();
      TranslationStats? stats;
      final result = await TranslationService(client, cache: cache).translate(
        entries: [_entry('1', 'Hello')],
        sourceLanguage: 'English',
        targetLanguage: '简体中文',
        contextWindow: 0,
        onStats: (value) => stats = value,
      );
      expect(result.single.target, '译:Hello');
      expect(cache.saves, 0);
      expect(stats?.cacheWrites, 0);
      expect(stats?.cacheWriteFailures, 0);
      expect(stats?.cacheWriteSkipped, 1);
    });
    test('reports cache persistence failures but preserves translated text', () async {
      final client = _FakeClient();
      final cache = _FailingMemory();
      TranslationStats? stats;
      final result = await TranslationService(client, cache: cache).translate(
        entries: [_entry('1', 'Hello')],
        sourceLanguage: 'English',
        targetLanguage: '简体中文',
        contextWindow: 0,
        onStats: (value) => stats = value,
      );
      expect(result.single.target, '译:Hello');
      expect(stats?.cacheWrites, 0);
      expect(stats?.cacheWriteFailures, 1);
      expect(stats?.cacheWriteError, contains('模拟数据库写入失败'));
    });
    test('waits for final batch persistence before returning completed result', () async {
      final client = _FakeClient();
      final cache = _Memory();
      var persisted = false;
      final result = await TranslationService(client, cache: cache).translate(
        entries: [_entry('1', 'Hello')],
        sourceLanguage: 'English',
        targetLanguage: '简体中文',
        contextWindow: 0,
        onBatchCompleted: (entries) async {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          persisted = true;
        },
      );
      expect(result.single.target, '译:Hello');
      expect(persisted, isTrue);
    });
    test('each AI input carries only glossary terms found in that sentence', () async {
      final client = _FakeClient();
      await TranslationService(client).translate(
        entries: [_entry('1', 'Alice met Bob'), _entry('2', 'Carol waved')],
        sourceLanguage: 'English', targetLanguage: '简体中文',
        glossary: const {'Alice': '爱丽丝', 'Bob': '鲍勃', 'Carol': '卡萝', 'Unseen': '不应出现'},
        contextWindow: 0,
      );
      expect(jsonDecode(client.lastItems.first['terms']!), {'Alice': '爱丽丝', 'Bob': '鲍勃'});
      expect(jsonDecode(client.lastItems.last['terms']!), {'Carol': '卡萝'});
    });
  });
}

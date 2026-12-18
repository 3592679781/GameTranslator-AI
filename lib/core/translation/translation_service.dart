import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

import '../models/entry.dart';
import 'llm_client.dart';
import 'placeholder_guard.dart';
import 'translation_eligibility.dart';

abstract interface class TranslationCache {
  Future<String?> lookup(String source, String sourceLanguage, String targetLanguage);
  Future<Map<String, String>> lookupMany(List<String> sources, String sourceLanguage, String targetLanguage);
  Future<void> save(String source, String target, String sourceLanguage, String targetLanguage, String model);
}

abstract interface class LockAwareTranslationCache {
  Future<Map<String, String>> lookupLockedMany(List<String> sources, String sourceLanguage, String targetLanguage);
}

abstract interface class GlossaryAwareTranslationCache {
  Future<void> saveLocked(String source, String target, String sourceLanguage, String targetLanguage, String model);
}

/// Optional capability implemented by caches that can explain whether writes
/// are currently enabled (for example, the user's "do not save" policy).
abstract interface class TranslationCacheWritePolicy {
  Future<bool> canWrite();
}

/// Optional bulk-write capability to reduce per-row SQLite overhead.
abstract interface class BatchTranslationCache {
  Future<void> saveMany(List<TranslationCacheWrite> entries, {required String sourceLanguage, required String targetLanguage, required String model});
}

class TranslationCacheWrite {
  const TranslationCacheWrite({required this.source, required this.target, required this.locked});
  final String source;
  final String target;
  final bool locked;
}

class TranslationTextNormalizer {
  static String normalize(String input) => input
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .replaceAll('\u00A0', ' ')
      .replaceAll(RegExp(r'[\u200B-\u200D\uFEFF]'), '')
      .split('\n')
      .map((line) => line.replaceAll(RegExp(r'[\t ]+'), ' ').trim())
      .join('\n')
      .trim();
}

class TranslationStats {
  const TranslationStats({
    required this.glossaryHits,
    required this.cacheHits,
    this.deduplicatedHits = 0,
    required this.apiRequests,
    this.cacheWrites = 0,
    this.cacheWriteFailures = 0,
    this.cacheWriteSkipped = 0,
    this.cacheWriteError,
    this.skippedUntranslatable = 0,
  });
  final int glossaryHits;
  final int cacheHits;
  final int deduplicatedHits;
  final int apiRequests;
  final int cacheWrites;
  final int cacheWriteFailures;
  final int cacheWriteSkipped;
  final String? cacheWriteError;

  /// Rows whose source is only symbols/control codes and were copied through
  /// without calling the model.
  final int skippedUntranslatable;
}

typedef TranslationStatsCallback = void Function(TranslationStats stats);
typedef TranslationProgress = void Function(int completed, int total);
/// Receives only rows changed by the latest cache/glossary/API batch.
typedef TranslationBatchCompleted = Future<void> Function(
  List<TranslationEntry> changedEntries,
);

class TranslationService {
  TranslationService(this.client, {PlaceholderGuard? guard, TranslationCache? cache})
      : _guard = guard ?? PlaceholderGuard(),
        _cache = cache;

  final LlmClient client;
  final PlaceholderGuard _guard;
  final TranslationCache? _cache;

  Future<List<TranslationEntry>> translate({
    required List<TranslationEntry> entries,
    required String sourceLanguage,
    required String targetLanguage,
    Map<String, String> glossary = const {},
    int batchSize = 20,
    int contextWindow = 2,
    int maxRetries = 3,
    int maxConcurrentBatches = 1,
    bool filterGlossaryPerBatch = true,
    TranslationProgress? onProgress,
    TranslationStatsCallback? onStats,
    TranslationBatchCompleted? onBatchCompleted,
    TranslationTaskControl? control,
  }) async {
    if (batchSize < 1 || batchSize > 100) {
      throw ArgumentError.value(batchSize, 'batchSize', '必须在 1–100 之间');
    }
    if (contextWindow < 0) {
      throw ArgumentError.value(contextWindow, 'contextWindow', '不能小于 0');
    }
    if (maxRetries < 0 || maxRetries > 8) {
      throw ArgumentError.value(maxRetries, 'maxRetries', '必须在 0–8 之间');
    }
    if (maxConcurrentBatches < 1 || maxConcurrentBatches > 10) {
      throw ArgumentError.value(
        maxConcurrentBatches,
        'maxConcurrentBatches',
        '必须在 1–10 之间',
      );
    }

    final output = [...entries];
    final normalizedGlossary = <String, String>{
      for (final term in glossary.entries)
        if (TranslationTextNormalizer.normalize(term.key).isNotEmpty)
          TranslationTextNormalizer.normalize(term.key): term.value,
    };
    var glossaryHits = 0;
    var cacheHits = 0;
    var deduplicatedHits = 0;
    var apiRequests = 0;
    var cacheWrites = 0;
    var cacheWriteFailures = 0;
    var cacheWriteSkipped = 0;
    var skippedUntranslatable = 0;
    String? cacheWriteError;
    bool? cacheWriteEnabled;
    Future<bool> writesEnabled() async {
      if (_cache == null) return false;
      cacheWriteEnabled ??= _cache is TranslationCacheWritePolicy
          ? await (_cache as TranslationCacheWritePolicy).canWrite()
          : true;
      return cacheWriteEnabled!;
    }
    void publishStats() => onStats?.call(TranslationStats(
      glossaryHits: glossaryHits,
      cacheHits: cacheHits,
      deduplicatedHits: deduplicatedHits,
      apiRequests: apiRequests,
      cacheWrites: cacheWrites,
      cacheWriteFailures: cacheWriteFailures,
      cacheWriteSkipped: cacheWriteSkipped,
      cacheWriteError: cacheWriteError,
      skippedUntranslatable: skippedUntranslatable,
    ));
    Future<void> persistCache({
      required String source,
      required String target,
      required bool locked,
    }) async {
      if (_cache == null) return;
      if (!await writesEnabled()) {
        cacheWriteSkipped++;
        publishStats();
        return;
      }
      try {
        if (locked && _cache is GlossaryAwareTranslationCache) {
          await (_cache as GlossaryAwareTranslationCache).saveLocked(
            source, target, sourceLanguage, targetLanguage, client.config.model,
          );
        } else {
          await _cache.save(source, target, sourceLanguage, targetLanguage, client.config.model);
        }
        cacheWrites++;
      } catch (error) {
        cacheWriteFailures++;
        cacheWriteError = error.toString();
      }
      publishStats();
    }

    // Build the locked-cache lookup incrementally so very large projects yield
    // to the UI instead of monopolizing the main isolate during task startup.
    final untranslatedSet = <String>{};
    for (var i = 0; i < output.length; i++) {
      if (i > 0 && i % 300 == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      final entry = output[i];
      if (entry.target?.isNotEmpty != true) {
        final source = TranslationTextNormalizer.normalize(entry.source);
        if (source.isNotEmpty) untranslatedSet.add(source);
      }
    }
    final allUntranslated = untranslatedSet.toList();
    final lockedTranslations = _cache is LockAwareTranslationCache
        ? await (_cache as LockAwareTranslationCache).lookupLockedMany(allUntranslated, sourceLanguage, targetLanguage)
        : const <String, String>{};
    final initialChangedEntries = <TranslationEntry>[];
    final uniqueIndexes = <int>[];
    final duplicateGroups = <String, List<int>>{};
    final duplicateKeys = <int, String>{};
    final normalizedByKey = <String, String>{};
    for (var i = 0; i < output.length; i++) {
      if (i > 0 && i % 300 == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      final entry = output[i];
      if (entry.target?.isNotEmpty == true) continue;
      // Rows that carry no language at all (only `...`, `?!`, `[mc]!` or
      // control codes) can never yield a non-empty model translation; sending
      // them makes the batch validator throw and the task stalls on the last
      // few entries. Copy the source through and mark the row skipped.
      if (!TranslationEligibility.isTranslatable(entry.source)) {
        skippedUntranslatable++;
        output[i] = entry.copyWith(target: entry.source, status: EntryStatus.skipped);
        initialChangedEntries.add(output[i]);
        continue;
      }
      final normalized = TranslationTextNormalizer.normalize(entry.source);
      if (normalized.isEmpty) continue;
      final locked = lockedTranslations[normalized];
      if (locked != null && locked.isNotEmpty) {
        cacheHits++;
        output[i] = entry.copyWith(target: locked, status: EntryStatus.translated);
        initialChangedEntries.add(output[i]);
        continue;
      }
      final fixed = normalizedGlossary[normalized];
      if (fixed != null) {
        glossaryHits++;
        await persistCache(source: normalized, target: fixed, locked: true);
        output[i] = entry.copyWith(target: fixed, status: EntryStatus.translated);
        initialChangedEntries.add(output[i]);
        continue;
      }
      final key = '$sourceLanguage|$targetLanguage|$normalized';
      duplicateGroups.putIfAbsent(key, () => <int>[]).add(i);
      normalizedByKey[key] = normalized;
    }

    // Deduplicate first, then resolve all unique cache keys in one bounded set of DB queries.
    final cacheCandidates = normalizedByKey.values.toSet().toList();
    final cachedTranslations = _cache != null && cacheCandidates.isNotEmpty
        ? await _cache.lookupMany(cacheCandidates, sourceLanguage, targetLanguage)
        : const <String, String>{};
    var groupIndex = 0;
    for (final groupEntry in duplicateGroups.entries) {
      if (groupIndex++ > 0 && groupIndex % 300 == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      final key = groupEntry.key;
      final indexes = groupEntry.value;
      final normalized = normalizedByKey[key]!;
      final cached = cachedTranslations[normalized];
      final requiredTerms = normalizedGlossary.entries
          .where((term) => _containsGlossaryTerm(normalized, term.key))
          .map((term) => term.value)
          .where((value) => value.isNotEmpty)
          .toList();
      if (requiredTerms.isNotEmpty) {
        glossaryHits += indexes.length;
      }
      final cacheConflictsWithGlossary = cached != null &&
          requiredTerms.any((required) => !cached.contains(required));
      if (cached != null && cached.isNotEmpty && !cacheConflictsWithGlossary) {
        cacheHits += indexes.length;
        for (final index in indexes) {
          output[index] = output[index].copyWith(target: cached, status: EntryStatus.translated);
          initialChangedEntries.add(output[index]);
        }
      } else {
        deduplicatedHits += indexes.length - 1;
        final representative = indexes.first;
        uniqueIndexes.add(representative);
        duplicateKeys[representative] = key;
      }
    }
    publishStats();
    var completed = output.where((entry) => entry.target?.isNotEmpty == true).length;
    onProgress?.call(completed, output.length);
    if (initialChangedEntries.isNotEmpty) {
      await onBatchCompleted?.call(List<TranslationEntry>.unmodifiable(initialChangedEntries));
    }

    final batchStarts = <int>[
      for (var start = 0; start < uniqueIndexes.length; start += batchSize) start,
    ];
    var nextBatch = 0;
    final failedIndexes = <int>{};
    Object? firstBatchError;
    final requestGate = _AdaptiveConcurrencyGate(maxConcurrentBatches.clamp(1, 10).toInt());
    Future<void> saveQueue = Future<void>.value();

    Future<void> worker() async {
      while (true) {
        await control?.checkpoint();
        final batchNumber = nextBatch++;
        if (batchNumber >= batchStarts.length) return;

        final start = batchStarts[batchNumber];
        final end = (start + batchSize).clamp(0, uniqueIndexes.length).toInt();
        final indexes = uniqueIndexes.sublist(start, end);
        if (indexes.isEmpty) continue;

        final protected = <ProtectedText>[];
        final payload = <Map<String, String>>[];
        for (final index in indexes) {
          final entry = output[index];
          final item = _guard.protect(entry.source);
          protected.add(item);

          final before = output
              .sublist(
                (index - contextWindow).clamp(0, output.length).toInt(),
                index,
              )
              .map((entry) => entry.target ?? entry.source)
              .join('\n');
          final after = output
              .sublist(
                index + 1,
                (index + contextWindow + 1).clamp(0, output.length).toInt(),
              )
              .map((entry) => entry.target ?? entry.source)
              .join('\n');

          payload.add({
            'source': item.text,
            'speaker': entry.speaker ?? '',
            'context': '前文：$before\n后文：$after',
            'terms': jsonEncode(Map<String, String>.fromEntries(
              glossary.entries.where((term) => _containsGlossaryTerm(entry.source, term.key)),
            )),
          });
        }

        try {
          final translated = await _translateAdaptive(
            payload,
            protected,
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage,
            glossary: const {},
            maxRetries: maxRetries,
            onRequest: () { apiRequests++; publishStats(); },
            requestGate: requestGate,
          );

          final cacheWritesForBatch = <TranslationCacheWrite>[];
          final changedEntries = <TranslationEntry>[];
          for (var i = 0; i < indexes.length; i++) {
            final representative = indexes[i];
            final normalized = TranslationTextNormalizer.normalize(output[representative].source);
            final usedTerms = glossary.entries
                .where((term) => _containsGlossaryTerm(output[representative].source, term.key))
                .toList();
            final glossaryWasApplied = usedTerms.isNotEmpty && usedTerms.every(
              (term) => translated[i].toLowerCase().contains(term.value.toLowerCase()),
            );
            if (await writesEnabled()) {
              cacheWritesForBatch.add(TranslationCacheWrite(
                source: normalized,
                target: translated[i],
                locked: glossaryWasApplied,
              ));
            } else if (_cache != null) {
              cacheWriteSkipped++;
            }
            final group = duplicateGroups[duplicateKeys[representative]] ?? [representative];
            for (final index in group) {
              output[index] = output[index].copyWith(
                target: translated[i],
                status: EntryStatus.translated,
              );
              changedEntries.add(output[index]);
              completed++;
            }
          }
          if (cacheWritesForBatch.isNotEmpty && _cache != null) {
            try {
              if (_cache is BatchTranslationCache) {
                await (_cache as BatchTranslationCache).saveMany(
                  cacheWritesForBatch,
                  sourceLanguage: sourceLanguage,
                  targetLanguage: targetLanguage,
                  model: client.config.model,
                );
              } else {
                for (final item in cacheWritesForBatch) {
                  if (item.locked && _cache is GlossaryAwareTranslationCache) {
                    await (_cache as GlossaryAwareTranslationCache).saveLocked(
                      item.source, item.target, sourceLanguage, targetLanguage, client.config.model,
                    );
                  } else {
                    await _cache.save(
                      item.source, item.target, sourceLanguage, targetLanguage, client.config.model,
                    );
                  }
                }
              }
              cacheWrites += cacheWritesForBatch.length;
            } catch (error) {
              cacheWriteFailures += cacheWritesForBatch.length;
              cacheWriteError = error.toString();
            }
            publishStats();
          }
          if (cacheWriteSkipped > 0) publishStats();

          onProgress?.call(completed, output.length);
          final changedSnapshot = List<TranslationEntry>.unmodifiable(changedEntries);
          saveQueue = saveQueue.then((_) async {
            await onBatchCompleted?.call(changedSnapshot);
          });
          await saveQueue;
        } catch (error) {
          // A single bad batch must not discard the remaining work. Keep a
          // record of the failed representatives and let workers finish all
          // other batches; the caller can then retry only the unfinished rows.
          failedIndexes.addAll(indexes);
          firstBatchError ??= error;
        }
      }
    }

    final workerCount = maxConcurrentBatches.clamp(1, 10).toInt();
    await Future.wait([
      for (var i = 0; i < workerCount; i++) worker(),
    ]);
    if (failedIndexes.isNotEmpty) {
      throw TranslationBatchException(failedIndexes.toList()..sort(), firstBatchError!);
    }
    final incompleteIndexes = <int>[
      for (var i = 0; i < output.length; i++)
        if (!TranslationEligibility.isDone(output[i].source, output[i].target))
          i,
    ];
    if (incompleteIndexes.isNotEmpty) {
      throw TranslationBatchException(
        incompleteIndexes,
        StateError('翻译流水线结束时仍有 ${incompleteIndexes.length} 条文本没有有效译文；任务不得标记为完成。'),
      );
    }
    return output;
  }

  /// Retries transient failures and splits malformed/oversized batches.
  /// Each returned item is restored against its own protected source.
  Future<List<String>> _translateAdaptive(
    List<Map<String, String>> payload,
    List<ProtectedText> protected, {
    required String sourceLanguage,
    required String targetLanguage,
    required Map<String, String> glossary,
    required int maxRetries,
    void Function()? onRequest,
    required _AdaptiveConcurrencyGate requestGate,
  }) async {
    Object? lastError;
    for (var attempt = 0; attempt <= maxRetries; attempt++) {
      await requestGate.acquire();
      var gateHeld = true;
      try {
        onRequest?.call();
        final translated = await client.translateBatch(
          payload,
          sourceLanguage: sourceLanguage,
          targetLanguage: targetLanguage,
          glossary: glossary,
        );

        if (translated.length != payload.length) {
          throw FormatException(
            '模型返回 ${translated.length} 条，当前批次需要 ${payload.length} 条。',
          );
        }
        for (var i = 0; i < translated.length; i++) {
          if (translated[i].trim().isEmpty) {
            throw FormatException('模型返回第 ${i + 1} 条空译文；该批次不会计入完成，请重试或拆分批次。');
          }
        }
        requestGate.onSuccess();
        return [
          for (var i = 0; i < translated.length; i++)
            _guard.restore(translated[i], protected[i]),
        ];
      } catch (error) {
        lastError = error;
        if (error is DioException && error.response?.statusCode == 429) {
          requestGate.onRateLimited();
        }

        if (error is DioException &&
            const {400, 401, 403, 404}.contains(error.response?.statusCode)) {
          // Invalid requests and permission failures are not transient.
          rethrow;
        }

        if (_shouldSplitBatch(error) && payload.length > 1) {
          requestGate.release();
          gateHeld = false;
          final midpoint = payload.length ~/ 2;
          final left = await _translateAdaptive(
            payload.sublist(0, midpoint),
            protected.sublist(0, midpoint),
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage,
            glossary: glossary,
            maxRetries: maxRetries,
            onRequest: onRequest,
            requestGate: requestGate,
          );
          final right = await _translateAdaptive(
            payload.sublist(midpoint),
            protected.sublist(midpoint),
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage,
            glossary: glossary,
            maxRetries: maxRetries,
            onRequest: onRequest,
            requestGate: requestGate,
          );
          return [...left, ...right];
        }

        if (attempt < maxRetries) {
          requestGate.release();
          gateHeld = false;
          await Future<void>.delayed(_retryDelay(error, attempt));
        }
      } finally {
        if (gateHeld) requestGate.release();
      }
    }

    throw lastError ?? const FormatException('翻译批次失败，未获得有效结果。');
  }

  Duration _retryDelay(Object error, int attempt) {
    // Respect provider Retry-After when present (commonly returned with HTTP 429).
    if (error is DioException) {
      final raw = error.response?.headers.value('retry-after')?.trim();
      if (raw != null && raw.isNotEmpty) {
        final seconds = num.tryParse(raw);
        if (seconds != null) {
          return Duration(
            milliseconds: (seconds * 1000).round().clamp(500, 60000).toInt(),
          );
        }
        DateTime? date;
        try { date = HttpDate.parse(raw); } catch (_) { date = DateTime.tryParse(raw); }
        if (date != null) {
          final remaining = date.difference(DateTime.now()).inMilliseconds;
          if (remaining > 0) {
            return Duration(milliseconds: remaining.clamp(500, 60000).toInt());
          }
        }
      }
    }
    // Exponential backoff with a bounded delay to avoid hammering a throttled API.
    return Duration(milliseconds: (700 * (1 << attempt)).clamp(700, 15000).toInt());
  }

  // Cache the shape test and the compiled whole-word regex per term. The old
  // version recompiled two RegExp objects on every (text, term) check, which
  // dominated补全 runs with large glossaries.
  final Map<String, bool> _asciiTermShape = {};
  final Map<String, RegExp?> _termRegex = {};

  bool _containsGlossaryTerm(String text, String term) {
    if (term.isEmpty) return false;
    final isAscii = _asciiTermShape.putIfAbsent(
      term, () => RegExp(r'^[A-Za-z0-9 _+.-]+$').hasMatch(term),
    );
    if (!isAscii) return text.contains(term);
    final re = _termRegex.putIfAbsent(
      term,
      () => RegExp(
        r'(?<![A-Za-z0-9_])' + RegExp.escape(term) + r'(?![A-Za-z0-9_])',
        caseSensitive: false,
      ),
    );
    return re!.hasMatch(text);
  }

  bool _shouldSplitBatch(Object error) {
    if (error is FormatException) return true;
    if (error is DioException && error.response?.statusCode == 413) {
      return true;
    }
    final message = error.toString().toLowerCase();
    return message.contains('token limit') ||
        message.contains('max tokens') ||
        message.contains('context length') ||
        message.contains('too many tokens') ||
        message.contains('response was truncated') ||
        message.contains('incomplete response');
  }
}

/// Per-task adaptive request gate. It backs off quickly on HTTP 429 and
/// cautiously increases concurrency again after a sustained success streak.
class _AdaptiveConcurrencyGate {
  _AdaptiveConcurrencyGate(this.maximum)
      : _limit = maximum.clamp(1, 10).toInt();

  final int maximum;
  int _limit;
  int _active = 0;
  int _successStreak = 0;
  final List<Completer<void>> _waiters = [];

  int get limit => _limit;

  Future<void> acquire() async {
    if (_active < _limit) {
      _active++;
      return;
    }
    final waiter = Completer<void>();
    _waiters.add(waiter);
    await waiter.future;
  }

  void release() {
    if (_active > 0) _active--;
    _drain();
  }

  void onRateLimited() {
    _successStreak = 0;
    _limit = (_limit ~/ 2).clamp(1, maximum).toInt();
    _drain();
  }

  void onSuccess() {
    _successStreak++;
    if (_successStreak >= _limit * 3 && _limit < maximum) {
      _limit++;
      _successStreak = 0;
      _drain();
    }
  }

  void _drain() {
    while (_active < _limit && _waiters.isNotEmpty) {
      final waiter = _waiters.removeAt(0);
      if (waiter.isCompleted) continue;
      _active++;
      waiter.complete();
    }
  }
}

class TranslationBatchException implements Exception {
  const TranslationBatchException(this.entryIndexes, this.cause);

  final List<int> entryIndexes;
  final Object cause;

  @override
  String toString() =>
      '翻译批次失败（条目索引：${entryIndexes.join(', ')}）：$cause';
}

/// Cooperative pause/resume/cancel control. Pausing takes effect between
/// translation batches so an in-flight API request can finish safely.
class TranslationTaskControl {
  bool _paused = false;
  bool _cancelled = false;
  Completer<void>? _resumeSignal;

  bool get isPaused => _paused;
  bool get isCancelled => _cancelled;

  void pause() {
    if (_paused || _cancelled) return;
    _paused = true;
    _resumeSignal = Completer<void>();
  }

  void resume() {
    if (!_paused) return;
    _paused = false;
    final signal = _resumeSignal;
    _resumeSignal = null;
    if (signal != null && !signal.isCompleted) signal.complete();
  }

  void cancel() {
    _cancelled = true;
    resume();
  }

  Future<void> checkpoint() async {
    while (_paused && !_cancelled) {
      await _resumeSignal?.future;
    }
    if (_cancelled) throw const TranslationCancelledException();
  }
}

class TranslationCancelledException implements Exception {
  const TranslationCancelledException();

  @override
  String toString() => '翻译任务已取消';
}

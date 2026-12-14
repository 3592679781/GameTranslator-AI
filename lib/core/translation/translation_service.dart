import 'dart:async';
import 'package:dio/dio.dart';
import '../models/entry.dart';
import 'llm_client.dart';
import 'placeholder_guard.dart';

typedef TranslationProgress = void Function(int completed, int total);
typedef TranslationBatchCompleted = Future<void> Function(List<TranslationEntry> entries);

class TranslationService {
  TranslationService(this.client, {PlaceholderGuard? guard}) : _guard = guard ?? PlaceholderGuard();
  final LlmClient client;
  final PlaceholderGuard _guard;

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
    TranslationBatchCompleted? onBatchCompleted,
    TranslationTaskControl? control,
  }) async {
    if (batchSize < 1 || batchSize > 100) throw ArgumentError.value(batchSize, 'batchSize', '必须在 1–100 之间');
    if (contextWindow < 0) throw ArgumentError.value(contextWindow, 'contextWindow', '不能小于 0');
    if (maxRetries < 0 || maxRetries > 8) throw ArgumentError.value(maxRetries, 'maxRetries', '必须在 0–8 之间');
    if (maxConcurrentBatches < 1 || maxConcurrentBatches > 10) throw ArgumentError.value(maxConcurrentBatches, 'maxConcurrentBatches', '必须在 1–10 之间');
    final output = [...entries];
    var completed = output.where((e) => e.target?.isNotEmpty == true).length;
    onProgress?.call(completed, output.length);
    final batchStarts = <int>[
      for (var start = 0; start < output.length; start += batchSize) start,
    ];
    var nextBatch = 0;
    var stopped = false;
    Future<void> saveQueue = Future<void>.value();

    Future<void> worker() async {
      while (!stopped) {
        await control?.checkpoint();
        final batchNumber = nextBatch++;
        if (batchNumber >= batchStarts.length) return;
        final start = batchStarts[batchNumber];
        final end = (start + batchSize).clamp(0, output.length).toInt();
        final indexes = [
          for (var i = start; i < end; i++)
            if (output[i].target?.isNotEmpty != true) i,
        ];
        if (indexes.isEmpty) continue;
        final protected = <ProtectedText>[];
        final payload = <Map<String, String>>[];
        for (final index in indexes) {
          final entry = output[index];
          final item = _guard.protect(entry.source);
          protected.add(item);
          final before = output
              .sublist((index - contextWindow).clamp(0, output.length).toInt(), index)
              .map((e) => e.target ?? e.source)
              .join('\\n');
          final after = output
              .sublist(index + 1, (index + contextWindow + 1).clamp(0, output.length).toInt())
              .map((e) => e.target ?? e.source)
              .join('\\n');
          payload.add({
            'source': item.text,
            'speaker': entry.speaker ?? '',
            'context': '前文：$before\\n后文：$after',
          });
        }
        try {
          final translated = await _translateAdaptive(
            payload,
            protected,
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage,
            glossary: filterGlossaryPerBatch
                ? Map.fromEntries(glossary.entries.where((term) =>
                    indexes.any((index) => _containsGlossaryTerm(
                      output[index].source,
                      term.key,
                    ))))
                : glossary,
            maxRetries: maxRetries,
          );
          for (var i = 0; i < indexes.length; i++) {
            output[indexes[i]] = output[indexes[i]].copyWith(
              target: translated[i],
              status: EntryStatus.translated,
            );
            completed++;
          }
          onProgress?.call(completed, output.length);
          final snapshot = List<TranslationEntry>.unmodifiable(output);
          saveQueue = saveQueue.then((_) async {
            await onBatchCompleted?.call(snapshot);
          });
          await saveQueue;
        } catch (error) {
          stopped = true;
          throw TranslationBatchException(indexes, error);
        }
      }
    }

    final workerCount = maxConcurrentBatches.clamp(1, 10).toInt();
    await Future.wait([
      for (var i = 0; i < workerCount; i++) worker(),
    ]);
    return output;
  }

  /// Retries transient failures and automatically halves malformed/oversized
  /// batches. Each returned item is restored against its own protected source,
  /// so splitting cannot shift placeholders or translation indexes.
  Future<List<String>> _translateAdaptive(
    List<Map<String, String>> payload,
    List<ProtectedText> protected, {
    required String sourceLanguage,
    required String targetLanguage,
    required Map<String, String> glossary,
    required int maxRetries,
  }) async {
    Object? lastError;
    for (var attempt = 0; attempt <= maxRetries; attempt++) {
      try {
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
        return [
          for (var i = 0; i < translated.length; i++)
            _guard.restore(translated[i], protected[i]),
        ];
      } catch (error) {
        lastError = error;
        if (error is DioException &&
            const {400, 401, 403, 404}.contains(error.response?.statusCode)) {
          // These are request/permission failures, not transient model output
          // issues. Do not waste time retrying the same invalid request.
          rethrow;
        }
        if (_shouldSplitBatch(error) && payload.length > 1) {
          final midpoint = payload.length ~/ 2;
          final left = await _translateAdaptive(
            payload.sublist(0, midpoint),
            protected.sublist(0, midpoint),
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage,
            glossary: glossary,
            maxRetries: maxRetries,
          );
          final right = await _translateAdaptive(
            payload.sublist(midpoint),
            protected.sublist(midpoint),
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage,
            glossary: glossary,
            maxRetries: maxRetries,
          );
          return [...left, ...right];
        }
        if (attempt < maxRetries) {
          await Future<void>.delayed(Duration(milliseconds: 700 * (1 << attempt)));
        }
      }
    }
    throw lastError ?? const FormatException('翻译批次失败，未获得有效结果。');
  }

  bool _containsGlossaryTerm(String text, String term) {
    if (term.isEmpty) return false;
    if (RegExp(r'^[A-Za-z0-9 _+.-]+
    if (error is FormatException) return true;
    final message = error.toString().toLowerCase();
    return message.contains('token limit') ||
        message.contains('max tokens') ||
        message.contains('context length') ||
        message.contains('too many tokens') ||
        message.contains('response was truncated') ||
        message.contains('incomplete response');
  }

}

class TranslationBatchException implements Exception {
  const TranslationBatchException(this.entryIndexes, this.cause);
  final List<int> entryIndexes;
  final Object cause;
  @override String toString() => '翻译批次失败（条目索引：${entryIndexes.join(', ')}）：$cause';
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
).hasMatch(term)) {
      return RegExp(
        r'(?<![A-Za-z0-9_])' + RegExp.escape(term) + r'(?![A-Za-z0-9_])',
        caseSensitive: false,
      ).hasMatch(text);
    }
    return text.contains(term);
  }

  bool _shouldSplitBatch(Object error) {
    if (error is FormatException) return true;
    final message = error.toString().toLowerCase();
    return message.contains('token limit') ||
        message.contains('max tokens') ||
        message.contains('context length') ||
        message.contains('too many tokens') ||
        message.contains('response was truncated') ||
        message.contains('incomplete response');
  }

}

class TranslationBatchException implements Exception {
  const TranslationBatchException(this.entryIndexes, this.cause);
  final List<int> entryIndexes;
  final Object cause;
  @override String toString() => '翻译批次失败（条目索引：${entryIndexes.join(', ')}）：$cause';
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

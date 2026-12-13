import 'dart:async';
import 'package:dio/dio.dart';
import '../models/entry.dart';
import 'llm_client.dart';
import 'placeholder_guard.dart';

typedef TranslationProgress = void Function(int completed, int total);
typedef TranslationBatchCompleted = Future<void> Function(List<TranslationEntry> entries);

class TranslationService {
  TranslationService(this.client, {PlaceholderGuard? guard})
      : _guard = guard ?? PlaceholderGuard();

  final LlmClient client;
  final PlaceholderGuard _guard;

  Future<List<TranslationEntry>> translate({
    required List<TranslationEntry> entries,
    required String sourceLanguage,
    required String targetLanguage,
    Map<String, String> glossary = const {},
    int batchSize = 30,
    int contextWindow = 1,
    int maxRetries = 3,
    int maxParallelBatches = 2,
    TranslationProgress? onProgress,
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
    if (maxParallelBatches < 1 || maxParallelBatches > 4) {
      throw ArgumentError.value(
        maxParallelBatches,
        'maxParallelBatches',
        '必须在 1–4 之间',
      );
    }

    final output = [...entries];
    var completed =
        output.where((entry) => entry.target?.isNotEmpty == true).length;
    onProgress?.call(completed, output.length);

    final pendingBatches = <List<int>>[];
    for (var start = 0; start < output.length; start += batchSize) {
      final end = (start + batchSize).clamp(0, output.length).toInt();
      final indexes = [
        for (var i = start; i < end; i++)
          if (output[i].target?.isNotEmpty != true) i,
      ];
      if (indexes.isNotEmpty) pendingBatches.add(indexes);
    }

    for (var start = 0;
        start < pendingBatches.length;
        start += maxParallelBatches) {
      await control?.checkpoint();
      final end = (start + maxParallelBatches)
          .clamp(0, pendingBatches.length)
          .toInt();
      final wave = pendingBatches.sublist(start, end);

      // Run a small number of independent API batches concurrently. Results
      // are applied and persisted on this isolate, avoiding concurrent DB writes.
      final results = await Future.wait(
        wave.map((indexes) => _translateIndexes(
          indexes: indexes,
          output: output,
          sourceLanguage: sourceLanguage,
          targetLanguage: targetLanguage,
          glossary: glossary,
          contextWindow: contextWindow,
          maxRetries: maxRetries,
        )),
      );

      final failures = <_BatchResult>[];
      final newlyTranslated = <TranslationEntry>[];
      for (final result in results) {
        if (result.error != null) {
          failures.add(result);
          continue;
        }
        for (var i = 0; i < result.indexes.length; i++) {
          final index = result.indexes[i];
          output[index] = output[index].copyWith(
            target: result.translations![i],
            status: EntryStatus.translated,
          );
          newlyTranslated.add(output[index]);
          completed++;
        }
      }

      // Persist only this wave's new translations, not the entire project.
      // This avoids rewriting thousands of unchanged rows after every request.
      onProgress?.call(completed, output.length);
      if (newlyTranslated.isNotEmpty) {
        await onBatchCompleted?.call(List.unmodifiable(newlyTranslated));
      }
      if (failures.isNotEmpty) {
        final failure = failures.first;
        throw TranslationBatchException(failure.indexes, failure.error!);
      }
    }
    return output;
  }

  Future<_BatchResult> _translateIndexes({
    required List<int> indexes,
    required List<TranslationEntry> output,
    required String sourceLanguage,
    required String targetLanguage,
    required Map<String, String> glossary,
    required int contextWindow,
    required int maxRetries,
  }) async {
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
      });
    }

    Object? lastError;
    for (var attempt = 0; attempt <= maxRetries; attempt++) {
      try {
        final translated = await client.translateBatch(
          payload,
          sourceLanguage: sourceLanguage,
          targetLanguage: targetLanguage,
          glossary: glossary,
        );
        if (translated.length != protected.length) {
          throw const FormatException('模型返回条数与请求不一致');
        }
        final restored = <String>[];
        for (var i = 0; i < translated.length; i++) {
          restored.add(_guard.restore(translated[i], protected[i]));
        }
        return _BatchResult(indexes, translations: restored);
      } catch (error) {
        lastError = error;
        if (attempt == maxRetries) break;

        // Retry only transient transport failures and temporary server errors.
        // Invalid credentials, malformed model output and placeholder failures
        // are deterministic; retrying them only makes the user wait longer.
        if (error is! DioException) break;
        final status = error.response?.statusCode;
        final retryable = error.type == DioExceptionType.connectionTimeout ||
            error.type == DioExceptionType.sendTimeout ||
            error.type == DioExceptionType.receiveTimeout ||
            error.type == DioExceptionType.connectionError ||
            error.type == DioExceptionType.unknown ||
            status == 408 ||
            status == 429 ||
            (status != null && status >= 500);
        if (!retryable) break;

        final retryAfter = _retryAfter(error.response?.headers);
        final backoff = Duration(
          milliseconds: 500 * (1 << attempt),
        );
        await Future<void>.delayed(
          retryAfter != null && retryAfter > backoff ? retryAfter : backoff,
        );
      }
    }
    return _BatchResult(indexes, error: lastError ?? StateError('未知翻译错误'));
  }

  Duration? _retryAfter(Headers? headers) {
    final value = headers?.value('retry-after')?.trim();
    if (value == null || value.isEmpty) return null;
    final seconds = int.tryParse(value);
    if (seconds != null && seconds >= 0) {
      return Duration(seconds: seconds.clamp(0, 60).toInt());
    }
    final date = DateTime.tryParse(value);
    if (date == null) return null;
    final remaining = date.toUtc().difference(DateTime.now().toUtc());
    if (remaining.isNegative) return Duration.zero;
    return remaining > const Duration(seconds: 60)
        ? const Duration(seconds: 60)
        : remaining;
  }
}

class _BatchResult {
  const _BatchResult(
    this.indexes, {
    this.translations,
    this.error,
  });

  final List<int> indexes;
  final List<String>? translations;
  final Object? error;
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
/// translation waves so an in-flight API request can finish safely.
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

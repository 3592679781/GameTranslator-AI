import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpDate;
import 'package:dio/dio.dart';
import '../agent/agent_tool_protocol.dart';

class LlmConfig {
  const LlmConfig({
    required this.baseUrl,
    required this.model,
    required this.apiKeys,
    this.provider = 'ai',
    this.region = '',
    this.apiKeyStartIndex = 0,
    this.apiKeyConcurrencyLimits = const [],
  });
  final String baseUrl;
  final String model;
  final List<String> apiKeys;
  final String provider;
  final String region;
  final int apiKeyStartIndex;
  final List<int> apiKeyConcurrencyLimits;
}

class RemoteModel {
  const RemoteModel({required this.id, this.name = '', this.ownedBy = ''});
  final String id;
  final String name;
  final String ownedBy;

  String get displayName => name.isEmpty || name == id ? id : '$name  ·  $id';
}


/// Normalizes OpenAI-compatible responses from relays that sometimes return
/// JSON as a string instead of a decoded object. Never cast an arbitrary
/// response body directly to Map: proxies may return plain-text diagnostics.
Map<String, dynamic> decodeOpenAiResponseObject(
  Object? raw, {
  required String operation,
}) {
  Object? value = raw;
  if (value is String) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      throw FormatException('$operation 返回空文本响应');
    }
    try {
      value = jsonDecode(trimmed);
      if (value is String) {
        value = jsonDecode(value);
      }
    } on FormatException {
      final excerpt = trimmed.length > 500 ? '${trimmed.substring(0, 500)}…' : trimmed;
      throw FormatException('$operation 返回的不是 JSON 对象：$excerpt');
    }
  }
  if (value is Map) return Map<String, dynamic>.from(value);
  throw FormatException(
    '$operation 响应类型错误：期望 JSON 对象，实际为 ${value.runtimeType}',
  );
}


/// Collects an OpenAI Chat Completions SSE response into the ordinary
/// response envelope expected by the Agent protocol parser. WorkBuddy Hub
/// forces upstream streaming and, by default, relays SSE even for clients
/// that did not request stream=true.
Map<String, dynamic> decodeOpenAiChatResponse(
  Object? raw, {
  required String operation,
}) {
  if (raw is Map) return Map<String, dynamic>.from(raw);
  if (raw is! String) {
    throw FormatException('$operation 响应类型错误：${raw.runtimeType}');
  }
  final trimmed = raw.trim();
  if (trimmed.isEmpty) throw FormatException('$operation 返回空响应');
  if (!trimmed.startsWith('data:') && !trimmed.contains('\ndata:')) {
    return decodeOpenAiResponseObject(trimmed, operation: operation);
  }

  final content = StringBuffer();
  final calls = <int, Map<String, dynamic>>{};
  String? finishReason;
  Map<String, dynamic>? usage;
  for (final line in raw.split(RegExp(r'\r?\n'))) {
    final item = line.trim();
    if (!item.startsWith('data:')) continue;
    final payload = item.substring(5).trim();
    if (payload.isEmpty || payload == '[DONE]') continue;
    final decoded = jsonDecode(payload);
    if (decoded is! Map) continue;
    final choices = decoded['choices'];
    if (choices is List && choices.isNotEmpty && choices.first is Map) {
      final choice = Map<String, dynamic>.from(choices.first as Map);
      if (choice['finish_reason'] is String) finishReason = choice['finish_reason'] as String;
      final delta = choice['delta'];
      if (delta is Map) {
        final text = delta['content'];
        if (text is String) content.write(text);
        final deltaCalls = delta['tool_calls'];
        if (deltaCalls is List) {
          for (final value in deltaCalls) {
            if (value is! Map) continue;
            final index = value['index'];
            if (index is! int) continue;
            final call = calls.putIfAbsent(index, () => {
              'id': '',
              'type': 'function',
              'function': {'name': '', 'arguments': ''},
            });
            if (value['id'] is String && (value['id'] as String).isNotEmpty) {
              call['id'] = value['id'];
            }
            final fn = value['function'];
            if (fn is Map) {
              final target = call['function'] as Map<String, dynamic>;
              if (fn['name'] is String) target['name'] = '${target['name']}${fn['name']}';
              if (fn['arguments'] is String) {
                target['arguments'] = '${target['arguments']}${fn['arguments']}';
              }
            }
          }
        }
      }
    }
    if (decoded['usage'] is Map) usage = Map<String, dynamic>.from(decoded['usage'] as Map);
  }
  final orderedCalls = calls.entries.toList()
    ..sort((a, b) => a.key.compareTo(b.key));
  final message = <String, dynamic>{
    'role': 'assistant',
    'content': content.toString(),
    if (orderedCalls.isNotEmpty)
      'tool_calls': orderedCalls.map((entry) => entry.value).toList(),
  };
  return {
    'choices': [
      {'index': 0, 'message': message, 'finish_reason': finishReason},
    ],
    if (usage != null) 'usage': usage,
  };
}

class LlmClient {
  LlmClient(LlmConfig config, {Dio? dio, List<LlmClient> fallbackClients = const []})
      : config = config,
        _dio = dio ?? Dio(),
        _fallbackClients = List.unmodifiable(fallbackClients),
        _keyIndex = config.apiKeys.isEmpty
            ? 0
            : config.apiKeyStartIndex.clamp(0, config.apiKeys.length - 1),
        _keySemaphores = [
          for (var i = 0; i < config.apiKeys.length; i++)
            _AsyncSemaphore(
              i < config.apiKeyConcurrencyLimits.length
                  ? config.apiKeyConcurrencyLimits[i].clamp(1, 10).toInt()
                  : 1,
            ),
        ];
  final LlmConfig config;
  final Dio _dio;
  final List<LlmClient> _fallbackClients;
  int _keyIndex;
  int _routeIndex = 0;
  String? lastSuccessfulRoute;
  String? lastRouteFailure;
  List<String> lastAttemptedRoutes = const [];
  final List<_AsyncSemaphore> _keySemaphores;


  bool get _isGemini =>
      Uri.tryParse(config.baseUrl)?.host == 'generativelanguage.googleapis.com';

  String get _openAiBaseUrl {
    final raw = config.baseUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    if (!_isGemini) return raw;
    if (raw.endsWith('/v1beta/openai')) return raw;
    if (raw.endsWith('/v1beta')) return '$raw/openai';
    return '$raw/v1beta/openai';
  }

  Future<List<RemoteModel>> fetchModels() async {
    if (config.apiKeys.isEmpty) throw StateError('请先配置 API Key');
    if (_isGemini) {
      final response = await _dio.get<Map<String, dynamic>>(
        'https://generativelanguage.googleapis.com/v1beta/models',
        queryParameters: {'pageSize': 1000},
        options: Options(headers: {
          'x-goog-api-key': config.apiKeys.first,
          'Accept': 'application/json',
        }),
      );
      final data = response.data?['models'];
      if (data is! List) throw const FormatException('Gemini 模型列表未返回 models 数组');
      final models = <RemoteModel>[];
      for (final item in data) {
        if (item is! Map) continue;
        final name = item['name'];
        if (name is! String || name.trim().isEmpty) continue;
        final methods = item['supportedGenerationMethods'];
        if (methods is List && !methods.contains('generateContent')) continue;
        models.add(RemoteModel(
          id: name.replaceFirst(RegExp(r'^models/'), ''),
          name: item['displayName'] is String ? item['displayName'] as String : '',
          ownedBy: 'Google Gemini',
        ));
      }
      if (models.isEmpty) throw const FormatException('Gemini 没有返回可用的文本生成模型');
      models.sort((a, b) => a.id.compareTo(b.id));
      return models;
    }
    final baseUrl = config.baseUrl.replaceFirst(RegExp(r'/+$'), '');
    final response = await _dio.get<dynamic>(
      '$baseUrl/models',
      options: Options(headers: {
        'Authorization': 'Bearer ${config.apiKeys.first}',
        'Accept': 'application/json',
      }),
    );
    final modelPayload = decodeOpenAiResponseObject(response.data, operation: '模型列表接口');
    final data = modelPayload['data'];
    if (data is! List) throw const FormatException('模型列表接口未返回 data 数组；请确认服务商支持 GET /models');
    final models = <RemoteModel>[];
    for (final item in data) {
      if (item is! Map) continue;
      final id = item['id'];
      if (id is! String || id.trim().isEmpty) continue;
      models.add(RemoteModel(
        id: id.trim(),
        name: item['name'] is String ? (item['name'] as String).trim() : '',
        ownedBy: item['owned_by'] is String ? item['owned_by'] as String : '',
      ));
    }
    if (models.isEmpty) throw const FormatException('远端模型列表为空或缺少模型 id');
    models.sort((a, b) => a.id.compareTo(b.id));
    return models;
  }

  /// General-purpose assistant completion used by the in-app translation agent.
  /// This deliberately uses the configured AI-compatible endpoint and the same
  /// per-key semaphore/rotation as batch translation.
  Future<String> complete({
    required String systemPrompt,
    required String userPrompt,
    double temperature = 0.2,
    int maxTokens = 1800,
    CancelToken? cancelToken,
  }) async {
    if (config.apiKeys.isEmpty) throw StateError('请先配置 AI 模型 API Key');
    if (config.provider == 'google_translate' || config.provider == 'bing_translate') {
      throw StateError('当前免费翻译接口不支持 Agent 对话，请切换到 AI 模型配置');
    }
    final clients = [this, ..._fallbackClients];
    Object? lastError;
    final attempted = <String>[];
    lastSuccessfulRoute = null;
    lastRouteFailure = null;
    final first = _routeIndex++ % clients.length;
    for (var offset = 0; offset < clients.length; offset++) {
      if (cancelToken?.isCancelled == true) throw DioException(requestOptions: RequestOptions(path: ''), type: DioExceptionType.cancel, message: 'Agent 请求已取消');
      final client = clients[(first + offset) % clients.length];
      attempted.add('${client.config.provider} · ${client.config.model}');
      try {
        final result = await client._completeOnceWithRetry(
          systemPrompt: systemPrompt,
          userPrompt: userPrompt,
          temperature: temperature,
          maxTokens: maxTokens,
          cancelToken: cancelToken,
        );
        lastAttemptedRoutes = List.unmodifiable(attempted);
        lastSuccessfulRoute = attempted.last;
        return result;
      } catch (error) {
        if (cancelToken?.isCancelled == true) rethrow;
        lastError = error;
        lastRouteFailure = error.toString();
        lastAttemptedRoutes = List.unmodifiable(attempted);
        // A provider-specific authentication or endpoint failure should not
        // prevent trying an explicitly configured fallback provider.
        if (offset == clients.length - 1) rethrow;
      }
    }
    throw StateError('Agent 模型调用失败：$lastError');
  }

  /// Sends a standard OpenAI-compatible tools/tool_calls chat completion.
  /// Tool support is intentionally not emulated: unsupported providers receive
  /// a typed, user-displayable error instead of silently falling back to chat.
  Future<AgentToolCallResponse> completeWithTools({
    required List<Map<String, dynamic>> messages,
    required List<Map<String, dynamic>> tools,
    double temperature = 0.2,
    int maxTokens = 2400,
    CancelToken? cancelToken,
  }) async {
    if (config.apiKeys.isEmpty) throw StateError('请先配置 Agent API Key');
    if (config.provider == 'google_translate' || config.provider == 'bing_translate') {
      throw StateError('当前翻译接口不支持 Agent Function Calling，请在 Agent 模型设置中选择支持 tools 的模型。');
    }
    final clients = [this, ..._fallbackClients];
    final attempted = <String>[];
    Object? lastError;
    for (final client in clients) {
      attempted.add('${client.config.provider} · ${client.config.model}');
      try {
        final response = await client._completeWithToolsWithRetry(
          messages: messages,
          tools: tools,
          temperature: temperature,
          maxTokens: maxTokens,
          cancelToken: cancelToken,
        );
        lastAttemptedRoutes = List.unmodifiable(attempted);
        lastSuccessfulRoute = attempted.last;
        lastRouteFailure = null;
        return response;
      } catch (error) {
        if (cancelToken?.isCancelled == true) rethrow;
        lastError = error;
        lastRouteFailure = error.toString();
        lastAttemptedRoutes = List.unmodifiable(attempted);
        if (client == clients.last) rethrow;
      }
    }
    throw StateError('Agent Function Calling 请求失败：$lastError');
  }

  Future<AgentToolCallResponse> _completeWithToolsWithRetry({
    required List<Map<String, dynamic>> messages,
    required List<Map<String, dynamic>> tools,
    required double temperature,
    required int maxTokens,
    CancelToken? cancelToken,
  }) async {
    const maxRetries = 3;
    for (var attempt = 0; ; attempt++) {
      try {
        return await _completeWithToolsOnce(
          messages: messages,
          tools: tools,
          temperature: temperature,
          maxTokens: maxTokens,
          cancelToken: cancelToken,
        );
      } on DioException catch (error) {
        final status = error.response?.statusCode;
        final retryable = status == 429 ||
            status == 408 ||
            status == 500 ||
            status == 502 ||
            status == 503 ||
            status == 504 ||
            error.type == DioExceptionType.connectionTimeout ||
            error.type == DioExceptionType.receiveTimeout ||
            error.type == DioExceptionType.sendTimeout ||
            error.type == DioExceptionType.connectionError;
        if (!retryable || attempt >= maxRetries) rethrow;
        final retryAfter = error.response?.headers.value('retry-after');
        final seconds = int.tryParse(retryAfter ?? '');
        final delay = seconds != null
            ? Duration(seconds: seconds.clamp(1, 30))
            : Duration(milliseconds: 500 * (1 << attempt));
        await Future<void>.delayed(delay);
      }
    }
  }

  Future<AgentToolCallResponse> _completeWithToolsOnce({
    required List<Map<String, dynamic>> messages,
    required List<Map<String, dynamic>> tools,
    required double temperature,
    required int maxTokens,
    CancelToken? cancelToken,
  }) async {
    if (config.apiKeys.isEmpty) throw StateError('请先配置 Agent API Key');
    final keyIndex = _keyIndex++ % config.apiKeys.length;
    final semaphore = _keySemaphores[keyIndex];
    await semaphore.acquire();
    try {
      final response = await _dio.post<dynamic>(
        '$_openAiBaseUrl/chat/completions',
        cancelToken: cancelToken,
        options: Options(headers: {
          'Authorization': 'Bearer ${config.apiKeys[keyIndex]}',
          'Content-Type': 'application/json',
          'Accept': 'text/event-stream',
        }, responseType: ResponseType.plain),
        data: {
          'model': config.model,
          'messages': messages,
          'tools': tools,
          'tool_choice': 'auto',
          'stream': true,
          'temperature': temperature,
          'max_tokens': maxTokens,
        },
      );
      final data = decodeOpenAiChatResponse(response.data, operation: 'Agent 工具调用接口');
      return AgentToolCallResponse.fromChatCompletion(data);
    } on DioException catch (error) {
      final status = error.response?.statusCode;
      final body = error.response?.data;
      final detail = body is Map
          ? (body['error'] is Map ? (body['error'] as Map)['message'] : body['message'])
          : body is String ? (body.trim().length > 500 ? '${body.trim().substring(0, 500)}…' : body.trim()) : null;
      if (status == 400 || status == 404 || status == 422) {
        throw StateError('当前模型/服务商可能不支持标准 tools/tool_calls（HTTP $status）：${detail ?? error.message ?? '未提供原因'}。请更换支持 Function Calling 的模型。');
      }
      rethrow;
    } finally {
      semaphore.release();
    }
  }

  Future<String> _completeOnceWithRetry({
    required String systemPrompt,
    required String userPrompt,
    required double temperature,
    required int maxTokens,
    CancelToken? cancelToken,
  }) async {
    const maxRetries = 3;
    for (var attempt = 0; ; attempt++) {
      if (cancelToken?.isCancelled == true) {
        throw DioException(
          requestOptions: RequestOptions(path: ''),
          type: DioExceptionType.cancel,
          message: 'Agent 请求已取消',
        );
      }
      try {
        return await _completeOnce(
          systemPrompt: systemPrompt,
          userPrompt: userPrompt,
          temperature: temperature,
          maxTokens: maxTokens,
          cancelToken: cancelToken,
        );
      } on DioException catch (error) {
        final status = error.response?.statusCode;
        final retryable = status == 429 ||
            status == 408 ||
            status == 500 ||
            status == 502 ||
            status == 503 ||
            status == 504 ||
            error.type == DioExceptionType.connectionTimeout ||
            error.type == DioExceptionType.receiveTimeout ||
            error.type == DioExceptionType.sendTimeout ||
            error.type == DioExceptionType.connectionError;
        if (!retryable || attempt >= maxRetries) {
          if (status == 429) {
            final body = error.response?.data;
            final detail = body is Map
                ? (body['error'] is Map
                    ? (body['error'] as Map)['message']
                    : body['message'])
                : body is String
                    ? body.trim()
                    : null;
            final excerpt = detail?.toString();
            throw StateError(
              '模型服务触发请求限流（HTTP 429），已按服务端等待建议重试仍未恢复。'
              '${excerpt == null || excerpt.isEmpty ? '' : '服务商说明：${excerpt.length > 240 ? excerpt.substring(0, 240) : excerpt}。'}'
              '请稍后再试，或降低 Agent 抽查批次/并发、切换模型或 API Key；'
              '若使用免费额度，请检查 RPM/TPM 与每日额度。',
            );
          }
          rethrow;
        }
        final retryAfter = error.response?.headers.value('retry-after');
        final seconds = int.tryParse(retryAfter ?? '');
        DateTime? retryDate;
        if (retryAfter != null && seconds == null) {
          try {
            retryDate = HttpDate.parse(retryAfter);
          } catch (_) {
            retryDate = DateTime.tryParse(retryAfter);
          }
        }
        final serverDelay = seconds != null
            ? Duration(seconds: seconds.clamp(1, 60))
            : retryDate != null
                ? retryDate.difference(DateTime.now())
                : null;
        final delay = serverDelay != null && !serverDelay.isNegative
            ? serverDelay > const Duration(seconds: 60)
                ? const Duration(seconds: 60)
                : serverDelay
            : Duration(seconds: 1 << attempt);
        final cancelled = DioException(
          requestOptions: RequestOptions(path: ''),
          type: DioExceptionType.cancel,
          message: 'Agent 请求已取消',
        );
        if (cancelToken == null) {
          await Future<void>.delayed(delay);
        } else {
          await Future.any<void>([
            Future<void>.delayed(delay),
            cancelToken.whenCancel.then<void>((_) => throw cancelled),
          ]);
        }
        if (cancelToken?.isCancelled == true) throw cancelled;
      }
    }
  }

  Future<String> _completeOnce({
    required String systemPrompt,
    required String userPrompt,
    required double temperature,
    required int maxTokens,
    CancelToken? cancelToken,
  }) async {
    if (config.apiKeys.isEmpty) throw StateError('请先配置 AI 模型 API Key');
    final keyIndex = _keyIndex++ % config.apiKeys.length;
    final semaphore = _keySemaphores[keyIndex];
    await semaphore.acquire();
    try {
      final response = await _dio.post<dynamic>(
        '$_openAiBaseUrl/chat/completions',
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.plain,
          headers: {
            'Authorization': 'Bearer ${config.apiKeys[keyIndex]}',
            'Content-Type': 'application/json',
            'Accept': 'text/event-stream',
          },
        ),
        data: {
          'model': config.model,
          'messages': [
            {'role': 'system', 'content': systemPrompt},
            {'role': 'user', 'content': userPrompt},
          ],
          'stream': true,
          'temperature': temperature,
          'max_tokens': maxTokens,
        },
      );
      final payload = decodeOpenAiChatResponse(response.data, operation: 'Agent 对话接口');
      final choices = payload['choices'];
      final choice = choices is List && choices.isNotEmpty && choices.first is Map
          ? Map<String, dynamic>.from(choices.first as Map)
          : const <String, dynamic>{};
      final finishReason = choice['finish_reason']?.toString();
      if (finishReason == 'length') {
        throw FormatException(
          'Agent 模型输出被截断（finish_reason=length，max_tokens=$maxTokens）。请缩小校验批次或提高模型输出上限后重试。',
        );
      }
      final message = choice['message'];
      final content = message is Map ? message['content'] : null;
      if (content is! String || content.trim().isEmpty) {
        throw const FormatException('Agent 模型没有返回有效文本');
      }
      return content.trim();
    } finally {
      semaphore.release();
    }
  }

  Future<List<String>> translateBatch(
    List<Map<String, String>> items, {
    required String sourceLanguage,
    required String targetLanguage,
    Map<String, String> glossary = const {},
  }) async {
    if (items.isEmpty) return const [];
    final clients = [this, ..._fallbackClients];
    final first = _routeIndex++ % clients.length;
    for (var offset = 0; offset < clients.length; offset++) {
      final client = clients[(first + offset) % clients.length];
      try {
        return await client._translateBatchOnce(
          items,
          sourceLanguage: sourceLanguage,
          targetLanguage: targetLanguage,
          glossary: glossary,
        );
      } catch (error) {
        // Try the next explicitly configured provider/key profile on failure.
        if (offset == clients.length - 1) rethrow;
      }
    }
    throw StateError('没有可用的翻译接口');
  }

  Future<List<String>> _translateBatchOnce(
    List<Map<String, String>> items, {
    required String sourceLanguage,
    required String targetLanguage,
    Map<String, String> glossary = const {},
  }) async {
    if (items.isEmpty) return const [];
    if (config.apiKeys.isEmpty) throw StateError('请先配置对应翻译服务的 API Key');
    final keyIndex = _keyIndex++ % config.apiKeys.length;
    final key = config.apiKeys[keyIndex];
    final semaphore = _keySemaphores[keyIndex];
    await semaphore.acquire();
    try {
      if (config.provider == 'google_translate') {
        return await _googleTranslate(items, key, sourceLanguage, targetLanguage);
      }
      if (config.provider == 'bing_translate') {
        return await _bingTranslate(items, key, sourceLanguage, targetLanguage);
      }

    final prompt = '''你是专业游戏本地化译者。将以下 ${sourceLanguage} 文本翻译为 ${targetLanguage}。
保留所有 ⟦数字⟧ 占位符，不要翻译或改写。结合 speaker/context 判断语气。
每条输入的 terms 字段只包含该句命中的术语，必须优先遵守该条 terms 中的固定译法；不得把其他条目的术语套用到当前句。全局补充术语：${jsonEncode(glossary)}
成人向游戏文本按原文语义和角色语气翻译，不擅自删改、净化或扩写；同意、拒绝、非自愿等关键语义必须准确保留。
只输出合法 JSON 对象，不要 Markdown 代码围栏或解释。
对象格式：{"translations":["译文1","译文2"]}。
translations 数组必须恰好有 ${items.length} 项，顺序与输入完全一致，每项必须是字符串。
不要合并、拆分、遗漏或增加条目。输入：${jsonEncode(items)}''';

    final request = <String, dynamic>{
      'model': config.model,
      'messages': [
        {'role': 'system', 'content': 'You are a precise game localization translator. Return only valid JSON.'},
        {'role': 'user', 'content': prompt},
      ],
      'response_format': {'type': 'json_object'},
    };
    if (!_isGemini) request['temperature'] = 0.2;

    final response = await _dio.post<Map<String, dynamic>>(
      '$_openAiBaseUrl/chat/completions',
      options: Options(headers: {
        'Authorization': 'Bearer $key',
        'Content-Type': 'application/json',
        'Accept': 'application/json',
      }),
      data: request,
    );
    final choices = response.data?['choices'];
    final message = choices is List && choices.isNotEmpty && choices.first is Map
        ? (choices.first as Map)['message']
        : null;
    final resultText = message is Map ? message['content'] : null;
    if (resultText is! String || resultText.trim().isEmpty) {
      final finish = choices is List && choices.isNotEmpty && choices.first is Map
          ? (choices.first as Map)['finish_reason']
          : null;
      throw FormatException('模型未返回文本内容。finish_reason=$finish；响应摘要：${_shortResponse(jsonEncode(response.data))}');
    }
    return _parseTranslationArray(resultText, items.length);
    } finally {
      semaphore.release();
    }
  }

  List<String> _parseTranslationArray(String content, int expectedCount) {
    var normalized = content
        .replaceAll(RegExp(r'<think>.*?</think>', dotAll: true), '')
        .replaceAll(RegExp(r'\x60{3}(?:json)?', caseSensitive: false), '')
        .trim();
    Object? decoded;
    try {
      decoded = jsonDecode(normalized);
    } on FormatException {
      final objectStart = normalized.indexOf('{');
      final arrayStart = normalized.indexOf('[');
      final useObject = objectStart >= 0 && (arrayStart < 0 || objectStart < arrayStart);
      final start = useObject ? objectStart : arrayStart;
      if (start >= 0) {
        final end = useObject
            ? _findJsonContainerEnd(normalized, start, '{', '}')
            : _findJsonContainerEnd(normalized, start, '[', ']');
        if (end >= 0) decoded = jsonDecode(normalized.substring(start, end + 1));
      }
    }
    if (decoded is Map) {
      decoded = decoded['translations'] ?? decoded['results'] ?? decoded['data'] ?? decoded['output'];
    }
    if (decoded is! List) {
      throw FormatException('模型没有返回 translations JSON 数组（期望 $expectedCount 条）。原始内容：${_shortResponse(content)}');
    }
    final translations = <String>[];
    for (final item in decoded) {
      if (item is String) {
        translations.add(item);
      } else if (item is Map) {
        final value = item['translation'] ?? item['translated_text'] ?? item['text'] ?? item['output'];
        if (value is! String) {
          throw FormatException('模型第 ${translations.length + 1} 项不是翻译字符串。原始内容：${_shortResponse(content)}');
        }
        translations.add(value);
      } else {
        throw FormatException('模型第 ${translations.length + 1} 项类型错误。原始内容：${_shortResponse(content)}');
      }
    }
    if (translations.length != expectedCount) {
      throw FormatException('模型返回 ${translations.length} 条，实际需要 $expectedCount 条。原始内容：${_shortResponse(content)}');
    }
    return translations;
  }

  int _findJsonContainerEnd(String value, int start, String opening, String closing) {
    var depth = 0;
    var inString = false;
    var escaped = false;
    for (var i = start; i < value.length; i++) {
      final char = value[i];
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (char.codeUnitAt(0) == 92) {
          escaped = true;
        } else if (char == '"') {
          inString = false;
        }
        continue;
      }
      if (char == '"') {
        inString = true;
      } else if (char == opening) {
        depth++;
      } else if (char == closing) {
        depth--;
        if (depth == 0) return i;
      }
    }
    return -1;
  }

  String _shortResponse(String value) {
    final compact = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    return compact.length <= 300 ? compact : '${compact.substring(0, 300)}…';
  }

  String _languageCode(String language) {
    const codes = {
      'auto': '',
      'English': 'en',
      '简体中文': 'zh-Hans',
      '繁體中文': 'zh-Hant',
      '日本語': 'ja',
      '한국어': 'ko',
      'Français': 'fr',
      'Deutsch': 'de',
      'Español': 'es',
      'Português (Brasil)': 'pt',
      'Русский': 'ru',
      'Italiano': 'it',
      'ไทย': 'th',
      'Tiếng Việt': 'vi',
      'Bahasa Indonesia': 'id',
      'Türkçe': 'tr',
      'العربية': 'ar',
      'हिन्दी': 'hi',
    };
    return codes[language] ?? language;
  }

  Future<List<String>> _googleTranslate(
    List<Map<String, String>> items,
    String key,
    String source,
    String target,
  ) async {
    final from = _languageCode(source).replaceAll('zh-Hans', 'zh-CN').replaceAll('zh-Hant', 'zh-TW');
    final to = _languageCode(target).replaceAll('zh-Hans', 'zh-CN').replaceAll('zh-Hant', 'zh-TW');
    if (to.isEmpty) throw ArgumentError('Google 翻译必须指定目标语言');
    final response = await _dio.post<Map<String, dynamic>>(
      'https://translation.googleapis.com/language/translate/v2',
      queryParameters: {'key': key},
      data: {
        'q': items.map((item) => item['source'] ?? '').toList(),
        'target': to,
        if (from.isNotEmpty) 'source': from,
        'format': 'text',
      },
    );
    final translations = response.data?['data']?['translations'];
    if (translations is! List || translations.length != items.length) {
      throw const FormatException('Google 翻译返回条数不正确');
    }
    return translations.map((item) {
      if (item is! Map || item['translatedText'] is! String) {
        throw const FormatException('Google 翻译返回格式不正确');
      }
      return _decodeHtmlEntities(item['translatedText'] as String);
    }).toList();
  }

  Future<List<String>> _bingTranslate(
    List<Map<String, String>> items,
    String key,
    String source,
    String target,
  ) async {
    final from = _languageCode(source);
    final to = _languageCode(target);
    if (to.isEmpty) throw ArgumentError('必应翻译必须指定目标语言');
    final response = await _dio.post<List<dynamic>>(
      'https://api.cognitive.microsofttranslator.com/translate',
      queryParameters: {
        'api-version': '3.0',
        'to': to,
        if (from.isNotEmpty) 'from': from,
      },
      options: Options(headers: {
        'Ocp-Apim-Subscription-Key': key,
        if (config.region.trim().isNotEmpty)
          'Ocp-Apim-Subscription-Region': config.region.trim(),
        'Content-Type': 'application/json',
      }),
      data: items.map((item) => {'Text': item['source'] ?? ''}).toList(),
    );
    final results = response.data;
    if (results == null || results.length != items.length) {
      throw const FormatException('Microsoft Translator 返回条数不正确');
    }
    return results.map((item) {
      final translations = item is Map ? item['translations'] : null;
      if (translations is! List ||
          translations.isEmpty ||
          translations.first is! Map ||
          translations.first['text'] is! String) {
        throw const FormatException('Microsoft Translator 返回格式不正确');
      }
      return translations.first['text'] as String;
    }).toList();
  }

  String _decodeHtmlEntities(String value) => value
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&#x27;', "'");
}


class _AsyncSemaphore {
  _AsyncSemaphore(this.limit);
  final int limit;
  int _active = 0;
  final List<Completer<void>> _waiters = [];

  Future<void> acquire() async {
    if (_active < limit) {
      _active++;
      return;
    }
    final waiter = Completer<void>();
    _waiters.add(waiter);
    await waiter.future;
  }

  void release() {
    if (_waiters.isNotEmpty) {
      final next = _waiters.removeAt(0);
      if (!next.isCompleted) {
        next.complete();
        return;
      }
    }
    if (_active > 0) _active--;
  }
}

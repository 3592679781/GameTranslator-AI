import 'dart:convert';
import 'package:dio/dio.dart';

class LlmConfig {
  const LlmConfig({
    required this.baseUrl,
    required this.model,
    required this.apiKeys,
    this.provider = 'ai',
    this.region = '',
  });
  final String baseUrl;
  final String model;
  final List<String> apiKeys;
  final String provider;
  final String region;
}

class RemoteModel {
  const RemoteModel({required this.id, this.name = '', this.ownedBy = ''});
  final String id;
  final String name;
  final String ownedBy;

  String get displayName => name.isEmpty || name == id ? id : '$name  ·  $id';
}

class LlmClient {
  LlmClient(this.config, {Dio? dio}) : _dio = dio ?? Dio();
  final LlmConfig config;
  final Dio _dio;
  int _keyIndex = 0;


  /// Fetches model IDs from the OpenAI-compatible GET /models endpoint.
  /// Always use [RemoteModel.id] in chat completion requests; [name] is
  /// display-only and may differ from the API identifier (e.g. DeepSeek).
  Future<List<RemoteModel>> fetchModels() async {
    if (config.apiKeys.isEmpty) {
      throw StateError('请先配置 API Key');
    }
    final response = await _dio.get<Map<String, dynamic>>(
      '${config.baseUrl.replaceFirst(RegExp(r'/+
    List<Map<String, String>> items, {
    required String sourceLanguage,
    required String targetLanguage,
    Map<String, String> glossary = const {},
  }) async {
    if (config.apiKeys.isEmpty) {
      throw StateError('请先配置对应翻译服务的 API Key');
    }
    final key = config.apiKeys[_keyIndex++ % config.apiKeys.length];
    if (config.provider == 'google_translate') {
      return _googleTranslate(items, key, sourceLanguage, targetLanguage);
    }
    if (config.provider == 'bing_translate') {
      return _bingTranslate(items, key, sourceLanguage, targetLanguage);
    }

    final prompt = '''你是专业游戏本地化译者。将以下 $sourceLanguage 文本翻译为 $targetLanguage。
保留所有 ⟦数字⟧ 占位符，不要翻译或改写。结合 speaker/context 判断语气。
术语表（必须优先遵守固定译法）：${jsonEncode(glossary)}
成人向游戏文本请按原文语义和角色语气翻译，不擅自删改、净化或扩写；同意、拒绝、非自愿等关键语义必须准确保留。
只返回 JSON 数组，数组长度必须与输入一致，每项仅包含字符串。输入：${jsonEncode(items)}''';
    final response = await _dio.post<Map<String, dynamic>>(
      '${config.baseUrl.replaceFirst(RegExp(r'/+$'), '')}/chat/completions',
      options: Options(headers: {
        'Authorization': 'Bearer $key',
        'Content-Type': 'application/json',
      }),
      data: {
        'model': config.model,
        'temperature': 0.2,
        'messages': [{'role': 'user', 'content': prompt}],
      },
    );
    final content = response.data?['choices']?[0]?['message']?['content'] as String?;
    if (content == null) throw const FormatException('模型未返回有效内容');
    final cleaned = content
        .replaceAll(RegExp(r'^\x60\x60\x60(?:json)?\s*|\s*\x60\x60\x60$', multiLine: true), '')
        .trim();
    final decoded = jsonDecode(cleaned);
    if (decoded is! List ||
        decoded.length != items.length ||
        decoded.any((item) => item is! String)) {
      throw const FormatException('模型返回条数或格式不正确');
    }
    return decoded.cast<String>();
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
), '')}/models',
      options: Options(headers: {
        'Authorization': 'Bearer ${config.apiKeys.first}',
        'Accept': 'application/json',
      }),
    );
    final data = response.data?['data'];
    if (data is! List) {
      throw const FormatException('模型列表接口未返回 data 数组；请确认服务商支持 GET /models');
    }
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
    if (models.isEmpty) {
      throw const FormatException('远端模型列表为空或缺少模型 id');
    }
    models.sort((a, b) => a.id.compareTo(b.id));
    return models;
  }

  Future<List<String>> translateBatch(
    List<Map<String, String>> items, {
    required String sourceLanguage,
    required String targetLanguage,
    Map<String, String> glossary = const {},
  }) async {
    if (config.apiKeys.isEmpty) {
      throw StateError('请先配置对应翻译服务的 API Key');
    }
    final key = config.apiKeys[_keyIndex++ % config.apiKeys.length];
    if (config.provider == 'google_translate') {
      return _googleTranslate(items, key, sourceLanguage, targetLanguage);
    }
    if (config.provider == 'bing_translate') {
      return _bingTranslate(items, key, sourceLanguage, targetLanguage);
    }

    final prompt = '''你是专业游戏本地化译者。将以下 $sourceLanguage 文本翻译为 $targetLanguage。
保留所有 ⟦数字⟧ 占位符，不要翻译或改写。结合 speaker/context 判断语气。
术语表（必须优先遵守固定译法）：${jsonEncode(glossary)}
成人向游戏文本请按原文语义和角色语气翻译，不擅自删改、净化或扩写；同意、拒绝、非自愿等关键语义必须准确保留。
只返回 JSON 数组，数组长度必须与输入一致，每项仅包含字符串。输入：${jsonEncode(items)}''';
    final response = await _dio.post<Map<String, dynamic>>(
      '${config.baseUrl.replaceFirst(RegExp(r'/+$'), '')}/chat/completions',
      options: Options(headers: {
        'Authorization': 'Bearer $key',
        'Content-Type': 'application/json',
      }),
      data: {
        'model': config.model,
        'temperature': 0.2,
        'messages': [{'role': 'user', 'content': prompt}],
      },
    );
    final content = response.data?['choices']?[0]?['message']?['content'] as String?;
    if (content == null) throw const FormatException('模型未返回有效内容');
    final cleaned = content
        .replaceAll(RegExp(r'^\x60\x60\x60(?:json)?\s*|\s*\x60\x60\x60$', multiLine: true), '')
        .trim();
    final decoded = jsonDecode(cleaned);
    if (decoded is! List ||
        decoded.length != items.length ||
        decoded.any((item) => item is! String)) {
      throw const FormatException('模型返回条数或格式不正确');
    }
    return decoded.cast<String>();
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

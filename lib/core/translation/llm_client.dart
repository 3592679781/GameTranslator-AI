import 'dart:convert';
import 'package:dio/dio.dart';

class LlmConfig {
  const LlmConfig({required this.baseUrl, required this.model, required this.apiKeys});
  final String baseUrl;
  final String model;
  final List<String> apiKeys;
}

class LlmClient {
  LlmClient(this.config, {Dio? dio}) : _dio = dio ?? Dio();
  final LlmConfig config;
  final Dio _dio;
  int _keyIndex = 0;

  Future<List<String>> translateBatch(List<Map<String, String>> items, {
    required String sourceLanguage,
    required String targetLanguage,
    Map<String, String> glossary = const {},
  }) async {
    if (config.apiKeys.isEmpty) throw StateError('请先配置至少一个 API Key');
    final key = config.apiKeys[_keyIndex++ % config.apiKeys.length];
    final prompt = '''你是专业游戏本地化译者。将以下 $sourceLanguage 文本翻译为 $targetLanguage。
保留所有 ⟦数字⟧ 占位符，不要翻译或改写。结合 speaker/context 判断语气。
术语表（必须优先遵守固定译法）：${jsonEncode(glossary)}
成人向游戏文本请按原文语义和角色语气翻译，不擅自删改、净化或扩写；同意、拒绝、非自愿等关键语义必须准确保留。
只返回 JSON 数组，数组长度必须与输入一致，每项仅包含字符串。输入：${jsonEncode(items)}''';
    final response = await _dio.post<Map<String, dynamic>>(
      '${config.baseUrl.replaceFirst(RegExp(r'/+$'), '')}/chat/completions',
      options: Options(headers: {'Authorization': 'Bearer $key', 'Content-Type': 'application/json'}),
      data: {'model': config.model, 'temperature': 0.2, 'messages': [{'role': 'user', 'content': prompt}]},
    );
    final content = response.data?['choices']?[0]?['message']?['content'] as String?;
    if (content == null) throw const FormatException('模型未返回有效内容');
    final cleaned = content.replaceAll(RegExp(r'^\x60\x60\x60(?:json)?\s*|\s*\x60\x60\x60$', multiLine: true), '').trim();
    final decoded = jsonDecode(cleaned);
    if (decoded is! List || decoded.length != items.length || decoded.any((e) => e is! String)) {
      throw const FormatException('模型返回条数或格式不正确');
    }
    return decoded.cast<String>();
  }
}

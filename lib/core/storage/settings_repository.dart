import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../translation/llm_client.dart';

class AppSettings {
  const AppSettings({this.baseUrl = 'https://openrouter.ai/api/v1', this.model = 'openrouter/free', this.apiKeys = const [], this.provider = 'ai', this.region = ''});
  final String baseUrl;
  final String model;
  final List<String> apiKeys;
  final String provider;
  final String region;
  LlmConfig toLlmConfig() => LlmConfig(baseUrl: baseUrl, model: model, apiKeys: apiKeys, provider: provider, region: region);
}

class SettingsRepository {
  SettingsRepository({FlutterSecureStorage? storage}) : _storage = storage ?? const FlutterSecureStorage();
  final FlutterSecureStorage _storage;
  static const _baseUrlKey = 'llm_base_url';
  static const _modelKey = 'llm_model';
  static const _apiKeysKey = 'llm_api_keys';
  static const _providerKey = 'translation_provider';
  static const _regionKey = 'translation_region';

  Future<AppSettings> load() async {
    final baseUrl = await _storage.read(key: _baseUrlKey);
    final model = await _storage.read(key: _modelKey);
    final rawKeys = await _storage.read(key: _apiKeysKey);
    return AppSettings(
      baseUrl: baseUrl ?? 'https://openrouter.ai/api/v1',
      model: model ?? 'openrouter/free',
      apiKeys: (rawKeys ?? '').split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).toList(),
      provider: await _storage.read(key: _providerKey) ?? 'ai',
      region: await _storage.read(key: _regionKey) ?? '',
    );
  }

  Future<void> save(AppSettings settings) async {
    await _storage.write(key: _baseUrlKey, value: settings.baseUrl.trim());
    await _storage.write(key: _modelKey, value: settings.model.trim());
    await _storage.write(key: _apiKeysKey, value: settings.apiKeys.map((e) => e.trim()).where((e) => e.isNotEmpty).join('\n'));
    await _storage.write(key: _providerKey, value: settings.provider);
    await _storage.write(key: _regionKey, value: settings.region.trim());
  }
}

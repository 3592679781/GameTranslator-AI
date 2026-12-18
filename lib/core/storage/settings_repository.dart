import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../translation/llm_client.dart';

class AppSettings {
  const AppSettings({
    this.baseUrl = 'https://openrouter.ai/api/v1',
    this.model = 'openrouter/free',
    this.apiKeys = const [],
    this.apiKeyNotes = const [],
    this.apiKeyEnabled = const [],
    this.apiKeyConcurrencyLimits = const [],
    this.activeApiKeyIndex = 0,
    this.provider = 'ai',
    this.region = '',
    this.batchSize = 30,
    this.maxConcurrentBatches = 4,
    this.maxRetries = 1,
    this.filterGlossaryPerBatch = true,
  });
  final String baseUrl;
  final String model;
  final List<String> apiKeys;
  final List<String> apiKeyNotes;
  final List<bool> apiKeyEnabled;
  final List<int> apiKeyConcurrencyLimits;
  final int activeApiKeyIndex;
  final String provider;
  final String region;
  final int batchSize;
  final int maxConcurrentBatches;
  final int maxRetries;
  final bool filterGlossaryPerBatch;
  LlmConfig toLlmConfig() => LlmConfig(baseUrl: baseUrl, model: model, apiKeys: [for (var i = 0; i < apiKeys.length; i++) if (i >= apiKeyEnabled.length || apiKeyEnabled[i]) apiKeys[i]], apiKeyStartIndex: _enabledStartIndex, apiKeyConcurrencyLimits: [for (var i = 0; i < apiKeys.length; i++) if (i >= apiKeyEnabled.length || apiKeyEnabled[i]) (i < apiKeyConcurrencyLimits.length ? apiKeyConcurrencyLimits[i] : 2)], provider: provider, region: region);
  int get _enabledStartIndex { final enabled = [for (var i = 0; i < apiKeys.length; i++) if (i >= apiKeyEnabled.length || apiKeyEnabled[i]) i]; final at = enabled.indexOf(activeApiKeyIndex); return at < 0 ? 0 : at; }
  Map<String, dynamic> toJson() => {'apiKeyEnabled': apiKeyEnabled, 'apiKeyConcurrencyLimits': apiKeyConcurrencyLimits, 'baseUrl': baseUrl, 'model': model, 'apiKeys': apiKeys, 'apiKeyNotes': apiKeyNotes, 'activeApiKeyIndex': activeApiKeyIndex, 'provider': provider, 'region': region, 'batchSize': batchSize, 'maxConcurrentBatches': maxConcurrentBatches, 'maxRetries': maxRetries, 'filterGlossaryPerBatch': filterGlossaryPerBatch};
  factory AppSettings.fromJson(Map<String, dynamic> json) => AppSettings(
    baseUrl: json['baseUrl'] as String? ?? 'https://openrouter.ai/api/v1',
    model: json['model'] as String? ?? 'openrouter/free',
    apiKeys: (json['apiKeys'] as List<dynamic>? ?? const []).whereType<String>().toList(),
    apiKeyNotes: (json['apiKeyNotes'] as List<dynamic>? ?? const []).whereType<String>().toList(),
    apiKeyEnabled: (json['apiKeyEnabled'] as List<dynamic>? ?? const []).map((v) => v == true).toList(),
    apiKeyConcurrencyLimits: (json['apiKeyConcurrencyLimits'] as List<dynamic>? ?? const []).map((v) => ((v as num?)?.toInt() ?? 1).clamp(1, 10).toInt()).toList(),
    activeApiKeyIndex: ((json['activeApiKeyIndex'] as num?)?.toInt() ?? 0).clamp(0, (((json['apiKeys'] as List<dynamic>?)?.length ?? 1) - 1).clamp(0, 1000)).toInt(),
    provider: json['provider'] as String? ?? 'ai',
    region: json['region'] as String? ?? '',
    batchSize: ((json['batchSize'] as num?)?.toInt() ?? 30).clamp(10, 50).toInt(),
    maxConcurrentBatches: ((json['maxConcurrentBatches'] as num?)?.toInt() ?? 4).clamp(1, 10).toInt(),
    maxRetries: ((json['maxRetries'] as num?)?.toInt() ?? 1).clamp(0, 3).toInt(),
    filterGlossaryPerBatch: json['filterGlossaryPerBatch'] as bool? ?? true,
  );
}

class TranslationProfile {
  const TranslationProfile({required this.id, required this.name, required this.settings});
  final String id;
  final String name;
  final AppSettings settings;
  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'settings': settings.toJson()};
  factory TranslationProfile.fromJson(Map<String, dynamic> json) => TranslationProfile(
    id: json['id'] as String,
    name: json['name'] as String? ?? '未命名配置',
    settings: AppSettings.fromJson(Map<String, dynamic>.from(json['settings'] as Map)),
  );
}


class AgentModelSettings {
  const AgentModelSettings({
    this.provider = 'ai',
    this.model = 'openrouter/free',
    this.apiKey = '',
    this.baseUrl = 'https://openrouter.ai/api/v1',
    this.proofreadConcurrency = 3,
    this.proofreadConcurrencyByModel = const {},
    this.proofreadBatchSize = 10,
    this.proofreadBatchSizeByModel = const {},
  });
  final String provider;
  final String model;
  final String apiKey;
  final String baseUrl;

  /// Legacy fallback retained for settings created by older app versions.
  final int proofreadConcurrency;

  /// Per provider/base URL/model values. API keys are deliberately excluded.
  final Map<String, int> proofreadConcurrencyByModel;

  /// Number of entries sent per Agent proofreading request. Defaults to 10
  /// (assisted mode); deep mode may use a larger value. Bounded 1..20 because
  /// the agent prompt/response schema is designed for up to 20 entries.
  final int proofreadBatchSize;

  /// Per provider/base URL/model batch sizes.
  final Map<String, int> proofreadBatchSizeByModel;

  String get proofreadConcurrencyKey =>
      '${provider.trim().toLowerCase()}|${baseUrl.trim().toLowerCase()}|${model.trim().toLowerCase()}';

  int get currentModelProofreadConcurrency =>
      (proofreadConcurrencyByModel[proofreadConcurrencyKey] ?? proofreadConcurrency)
          .clamp(1, 10).toInt();

  int get currentModelProofreadBatchSize =>
      (proofreadBatchSizeByModel[proofreadConcurrencyKey] ?? proofreadBatchSize)
          .clamp(1, 100).toInt();

  /// True when the user explicitly chose a batch size for this model. When
  /// false the Agent falls back to the mode default (assisted 10, deep 20).
  bool get hasCustomProofreadBatchSize =>
      proofreadBatchSizeByModel.containsKey(proofreadConcurrencyKey);

  /// The per-key semaphore inside LlmClient defaults to 1, which serialised
  /// every Agent request no matter what the proofreading concurrency slider
  /// said. Hand the slider value through as the per-key limit so the
  /// configured number of requests can actually run at once.
  LlmConfig toLlmConfig() => LlmConfig(
    provider: provider,
    model: model,
    apiKeys: apiKey.trim().isEmpty ? const [] : [apiKey.trim()],
    baseUrl: baseUrl,
    apiKeyConcurrencyLimits: [currentModelProofreadConcurrency],
  );

  Map<String, dynamic> toJson() => {
    'provider': provider,
    'model': model,
    'apiKey': apiKey,
    'baseUrl': baseUrl,
    'proofreadConcurrency': proofreadConcurrency,
    'proofreadConcurrencyByModel': proofreadConcurrencyByModel,
    'proofreadBatchSize': proofreadBatchSize,
    'proofreadBatchSizeByModel': proofreadBatchSizeByModel,
  };

  factory AgentModelSettings.fromJson(Map<String, dynamic> json) {
    final rawConcurrency = json['proofreadConcurrencyByModel'];
    final concurrencyByModel = <String, int>{};
    if (rawConcurrency is Map) {
      for (final entry in rawConcurrency.entries) {
        final value = entry.value;
        if (entry.key is String && value is num) {
          concurrencyByModel[entry.key as String] =
              value.toInt().clamp(1, 10).toInt();
        }
      }
    }
    final rawBatchSize = json['proofreadBatchSizeByModel'];
    final batchSizeByModel = <String, int>{};
    if (rawBatchSize is Map) {
      for (final entry in rawBatchSize.entries) {
        final value = entry.value;
        if (entry.key is String && value is num) {
          batchSizeByModel[entry.key as String] =
              value.toInt().clamp(1, 100).toInt();
        }
      }
    }
    return AgentModelSettings(
      provider: json['provider'] as String? ?? 'ai',
      model: json['model'] as String? ?? 'openrouter/free',
      apiKey: json['apiKey'] as String? ?? '',
      baseUrl: json['baseUrl'] as String? ?? 'https://openrouter.ai/api/v1',
      proofreadConcurrency:
          ((json['proofreadConcurrency'] as num?)?.toInt() ?? 3)
              .clamp(1, 10).toInt(),
      proofreadConcurrencyByModel: concurrencyByModel,
      proofreadBatchSize:
          ((json['proofreadBatchSize'] as num?)?.toInt() ?? 10)
              .clamp(1, 100).toInt(),
      proofreadBatchSizeByModel: batchSizeByModel,
    );
  }
}

class AgentConversation {
  const AgentConversation({required this.id, required this.title, required this.messages, required this.updatedAt});
  final String id;
  final String title;
  final List<Map<String, dynamic>> messages;
  final int updatedAt;
  Map<String,dynamic> toJson() => {'id':id,'title':title,'messages':messages,'updatedAt':updatedAt};
  factory AgentConversation.fromJson(Map<String,dynamic> json) => AgentConversation(
    id: json['id'] as String,
    title: json['title'] as String? ?? '新对话',
    messages: (json['messages'] as List<dynamic>? ?? const []).whereType<Map>().map((e)=>Map<String,dynamic>.from(e)).toList(),
    updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
  );
}

class SettingsRepository {
  SettingsRepository({FlutterSecureStorage? storage}) : _storage = storage ?? const FlutterSecureStorage();
  final FlutterSecureStorage _storage;
  static const _profilesKey = 'translation_profiles_v1';
  static const _activeProfileKey = 'translation_active_profile_v1';
  static const _baseUrlKey = 'llm_base_url';
  static const _modelKey = 'llm_model';
  static const _apiKeysKey = 'llm_api_keys';
  static const _providerKey = 'translation_provider';
  static const _regionKey = 'translation_region';
  static const _agentModelKey = 'agent_model_settings_v1';
  static const _agentConversationsKey = 'agent_conversations_v1';
  static const _agentConversationIndexKey = 'agent_conversation_index_v2';
  static const _agentConversationPrefix = 'agent_conversation_v2_';
  static const _agentDailyUsageKey = 'agent_daily_usage_v1';
  Future<void> _agentConversationQueue = Future<void>.value();
  Future<void> _agentTaskCheckpointQueue = Future<void>.value();

  String _agentConversationStorageKey(String id) =>
      '$_agentConversationPrefix${base64Url.encode(utf8.encode(id)).replaceAll('=', '')}';

  Future<T> _serializeAgentConversationOperation<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _agentConversationQueue = _agentConversationQueue.then((_) async {
      try { completer.complete(await action()); }
      catch (error, stack) { completer.completeError(error, stack); }
    });
    return completer.future;
  }

  Future<T> _serializeAgentTaskCheckpointOperation<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _agentTaskCheckpointQueue = _agentTaskCheckpointQueue.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    return completer.future;
  }

  Future<List<Map<String, dynamic>>> _readAgentConversationIndex() async {
    final raw = await _storage.read(key: _agentConversationIndexKey);
    if (raw == null || raw.isEmpty) return [];
    final decoded = jsonDecode(raw);
    if (decoded is! List) return [];
    return decoded.whereType<Map>().map((item) => Map<String, dynamic>.from(item)).toList();
  }

  Future<void> _migrateAgentConversationHistoryIfNeeded() async {
    final index = await _storage.read(key: _agentConversationIndexKey);
    if (index != null && index.isNotEmpty) return;
    String? legacy;
    try {
      legacy = await _storage.read(key: _agentConversationsKey);
    } catch (_) {
      await _storage.write(key: _agentConversationIndexKey, value: '[]');
      return;
    }
    if (legacy == null || legacy.isEmpty) {
      await _storage.write(key: _agentConversationIndexKey, value: '[]');
      return;
    }
    try {
      final decoded = jsonDecode(legacy);
      if (decoded is! List) throw const FormatException('legacy history is not a list');
      final conversations = decoded.whereType<Map>()
          .map((item) => AgentConversation.fromJson(Map<String, dynamic>.from(item)))
          .toList()
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      final retained = conversations.take(100).toList();
      for (final conversation in retained) {
        await _storage.write(key: _agentConversationStorageKey(conversation.id), value: jsonEncode(conversation.toJson()));
      }
      await _storage.write(key: _agentConversationIndexKey, value: jsonEncode(retained.map((item) => {
        'id': item.id, 'title': item.title, 'updatedAt': item.updatedAt,
      }).toList()));
      await _storage.delete(key: _agentConversationsKey);
    } catch (_) {
      await _storage.write(key: _agentConversationIndexKey, value: '[]');
    }
  }

  Future<int> loadAgentDailyCalls() async {
    final raw = await _storage.read(key: _agentDailyUsageKey);
    if (raw == null || raw.isEmpty) return 0;
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return 0;
    final today = DateTime.now();
    final date = '${today.year.toString().padLeft(4,'0')}-${today.month.toString().padLeft(2,'0')}-${today.day.toString().padLeft(2,'0')}';
    if (decoded['date'] != date) return 0;
    return (decoded['calls'] as num?)?.toInt() ?? 0;
  }

  Future<int> recordAgentDailyCall() async {
    final calls = await loadAgentDailyCalls() + 1;
    final now = DateTime.now();
    final date = '${now.year.toString().padLeft(4,'0')}-${now.month.toString().padLeft(2,'0')}-${now.day.toString().padLeft(2,'0')}';
    await _storage.write(key: _agentDailyUsageKey, value: jsonEncode({'date':date,'calls':calls}));
    return calls;
  }

  Future<List<AgentConversation>> loadAgentConversations() =>
      _serializeAgentConversationOperation(() async {
        await _migrateAgentConversationHistoryIfNeeded();
        final index = await _readAgentConversationIndex();
        final conversations = <AgentConversation>[];
        for (final item in index) {
          final id = item['id']?.toString() ?? '';
          if (id.isEmpty) continue;
          try {
            final raw = await _storage.read(key: _agentConversationStorageKey(id));
            if (raw == null || raw.isEmpty) continue;
            final decoded = jsonDecode(raw);
            if (decoded is Map) conversations.add(AgentConversation.fromJson(Map<String, dynamic>.from(decoded)));
          } catch (_) {}
        }
        conversations.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
        return conversations;
      });

  Future<void> saveAgentConversation(AgentConversation conversation) =>
      _serializeAgentConversationOperation(() async {
        await _migrateAgentConversationHistoryIfNeeded();
        final index = await _readAgentConversationIndex();
        await _storage.write(key: _agentConversationStorageKey(conversation.id), value: jsonEncode(conversation.toJson()));
        index.removeWhere((item) => item['id']?.toString() == conversation.id);
        index.add({'id': conversation.id, 'title': conversation.title, 'updatedAt': conversation.updatedAt});
        index.sort((a, b) => ((b['updatedAt'] as num?)?.toInt() ?? 0).compareTo((a['updatedAt'] as num?)?.toInt() ?? 0));
        if (index.length > 100) {
          final removed = index.skip(100).toList();
          index.removeRange(100, index.length);
          for (final item in removed) {
            final id = item['id']?.toString() ?? '';
            if (id.isNotEmpty) await _storage.delete(key: _agentConversationStorageKey(id));
          }
        }
        await _storage.write(key: _agentConversationIndexKey, value: jsonEncode(index));
      });

  Future<void> deleteAgentConversation(String id) =>
      _serializeAgentConversationOperation(() async {
        await _migrateAgentConversationHistoryIfNeeded();
        final index = await _readAgentConversationIndex();
        index.removeWhere((item) => item['id']?.toString() == id);
        await _storage.delete(key: _agentConversationStorageKey(id));
        await _storage.write(key: _agentConversationIndexKey, value: jsonEncode(index));
      });

  static const _agentUndoKey = 'agent_undo_snapshots_v1';
  static const _agentTaskCheckpointsKey = 'agent_task_checkpoints_v1';

  Future<Map<String, dynamic>?> loadAgentTaskCheckpoint(String conversationId) =>
      _serializeAgentTaskCheckpointOperation(() async {
        final raw = await _storage.read(key: _agentTaskCheckpointsKey);
        if (raw == null || raw.isEmpty) return null;
        final decoded = jsonDecode(raw);
        if (decoded is! Map) return null;
        final checkpoint = decoded[conversationId];
        return checkpoint is Map ? Map<String, dynamic>.from(checkpoint) : null;
      });

  Future<void> saveAgentTaskCheckpoint(String conversationId, Map<String, dynamic> checkpoint) =>
      _serializeAgentTaskCheckpointOperation(() async {
        final raw = await _storage.read(key: _agentTaskCheckpointsKey);
        final decoded = raw == null || raw.isEmpty ? <String, dynamic>{} : jsonDecode(raw);
        final checkpoints = decoded is Map ? Map<String, dynamic>.from(decoded) : <String, dynamic>{};
        checkpoints[conversationId] = checkpoint;
        while (checkpoints.length > 20) {
          checkpoints.remove(checkpoints.keys.first);
        }
        await _storage.write(key: _agentTaskCheckpointsKey, value: jsonEncode(checkpoints));
      });

  Future<void> clearAgentTaskCheckpoint(String conversationId) =>
      _serializeAgentTaskCheckpointOperation(() async {
        final raw = await _storage.read(key: _agentTaskCheckpointsKey);
        if (raw == null || raw.isEmpty) return;
        final decoded = jsonDecode(raw);
        if (decoded is! Map) return;
        final checkpoints = Map<String, dynamic>.from(decoded)..remove(conversationId);
        await _storage.write(key: _agentTaskCheckpointsKey, value: jsonEncode(checkpoints));
      });

  Future<Map<String, dynamic>> loadAgentUndoSnapshots() async {
    final raw = await _storage.read(key: _agentUndoKey);
    if (raw == null || raw.isEmpty) return <String, dynamic>{};
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return <String, dynamic>{};
    return Map<String, dynamic>.from(decoded);
  }

  Future<void> saveAgentUndoSnapshot(String entryId, Map<String, dynamic> snapshot) async {
    final snapshots = await loadAgentUndoSnapshots();
    snapshots[entryId] = snapshot;
    // Keep a bounded recovery journal; newest snapshots are retained.
    while (snapshots.length > 100) {
      snapshots.remove(snapshots.keys.first);
    }
    await _storage.write(key: _agentUndoKey, value: jsonEncode(snapshots));
  }

  Future<Map<String, dynamic>?> loadAgentUndoSnapshot(String entryId) async {
    final snapshots = await loadAgentUndoSnapshots();
    final raw = snapshots[entryId];
    return raw is Map ? Map<String, dynamic>.from(raw) : null;
  }

  Future<void> deleteAgentUndoSnapshot(String entryId) async {
    final snapshots = await loadAgentUndoSnapshots();
    snapshots.remove(entryId);
    await _storage.write(key: _agentUndoKey, value: jsonEncode(snapshots));
  }

  Future<AgentModelSettings> loadAgentModel() async {
    final raw = await _storage.read(key: _agentModelKey);
    if (raw == null || raw.isEmpty) {
      final translation = await load();
      return AgentModelSettings(
        provider: translation.provider == 'ai' || translation.provider == 'custom' ? translation.provider : 'ai',
        model: translation.model,
        apiKey: translation.apiKeys.isEmpty ? '' : translation.apiKeys.first,
        baseUrl: translation.baseUrl,
      );
    }
    final decoded = jsonDecode(raw);
    if (decoded is! Map) throw const FormatException('Agent 模型配置格式无效');
    return AgentModelSettings.fromJson(Map<String,dynamic>.from(decoded));
  }

  Future<void> saveAgentModel(AgentModelSettings settings) async {
    await _storage.write(key: _agentModelKey, value: jsonEncode(settings.toJson()));
  }

  Future<List<TranslationProfile>> loadProfiles() async {
    final raw = await _storage.read(key: _profilesKey);
    if (raw != null && raw.isNotEmpty) {
      final decoded = jsonDecode(raw);
      if (decoded is! List) throw const FormatException('保存的接口配置格式无效');
      return decoded.whereType<Map>().map((item) => TranslationProfile.fromJson(Map<String, dynamic>.from(item))).toList();
    }
    final legacy = AppSettings(
      baseUrl: await _storage.read(key: _baseUrlKey) ?? 'https://openrouter.ai/api/v1',
      model: await _storage.read(key: _modelKey) ?? 'openrouter/free',
      apiKeys: (await _storage.read(key: _apiKeysKey) ?? '').split('\n').map((e) => e.trim()).where((e) => e.isNotEmpty).toList(),
      provider: await _storage.read(key: _providerKey) ?? 'ai',
      region: await _storage.read(key: _regionKey) ?? '',
    );
    const id = 'profile_default';
    final profiles = [TranslationProfile(id: id, name: '默认配置', settings: legacy)];
    await _writeProfiles(profiles);
    await _storage.write(key: _activeProfileKey, value: id);
    return profiles;
  }

  Future<String> activeProfileId() async {
    final profiles = await loadProfiles();
    final id = await _storage.read(key: _activeProfileKey);
    return profiles.any((p) => p.id == id) ? id! : profiles.first.id;
  }

  Future<AppSettings> load() async {
    final profiles = await loadProfiles();
    if (profiles.isEmpty) return const AppSettings();
    final id = await activeProfileId();
    return profiles.firstWhere((p) => p.id == id, orElse: () => profiles.first).settings;
  }

  Future<void> activateProfile(String id) async {
    final profiles = await loadProfiles();
    if (!profiles.any((p) => p.id == id)) throw StateError('找不到指定的接口配置');
    await _storage.write(key: _activeProfileKey, value: id);
  }

  Future<String> saveProfile({required String name, required AppSettings settings, String? id}) async {
    if (name.trim().isEmpty) throw ArgumentError('配置名称不能为空');
    final profiles = await loadProfiles();
    final profileId = id ?? 'profile_${DateTime.now().microsecondsSinceEpoch}';
    final index = profiles.indexWhere((p) => p.id == profileId);
    final profile = TranslationProfile(id: profileId, name: name.trim(), settings: settings);
    if (index >= 0) { profiles[index] = profile; } else { profiles.add(profile); }
    await _writeProfiles(profiles);
    await _storage.write(key: _activeProfileKey, value: profileId);
    return profileId;
  }

  Future<void> deleteProfile(String id) async {
    final profiles = await loadProfiles();
    if (profiles.length <= 1) throw StateError('至少保留一套接口配置');
    profiles.removeWhere((p) => p.id == id);
    await _writeProfiles(profiles);
    if (await _storage.read(key: _activeProfileKey) == id) {
      await _storage.write(key: _activeProfileKey, value: profiles.first.id);
    }
  }

  Future<void> save(AppSettings settings) async {
    final profiles = await loadProfiles();
    final id = await activeProfileId();
    final profile = profiles.firstWhere((p) => p.id == id, orElse: () => profiles.first);
    await saveProfile(name: profile.name, settings: settings, id: profile.id);
  }

  Future<void> _writeProfiles(List<TranslationProfile> profiles) async {
    await _storage.write(key: _profilesKey, value: jsonEncode(profiles.map((p) => p.toJson()).toList()));
  }
}

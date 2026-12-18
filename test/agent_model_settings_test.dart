import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/core/storage/settings_repository.dart';

void main() {
  group('AgentModelSettings proofreading concurrency', () {
    test('round-trips per-model concurrency values through JSON', () {
      final original = AgentModelSettings(
        provider: 'ai',
        baseUrl: 'https://example.com/v1',
        model: 'model-a',
        proofreadConcurrency: 3,
        proofreadConcurrencyByModel: const {
          'ai|https://example.com/v1|model-a': 5,
          'custom|https://other.example/v1|model-b': 2,
        },
      );

      final restored = AgentModelSettings.fromJson(original.toJson());

      expect(restored.proofreadConcurrencyByModel,
          original.proofreadConcurrencyByModel);
      expect(restored.currentModelProofreadConcurrency, 5);
    });

    test('uses legacy concurrency when old settings have no model map', () {
      final restored = AgentModelSettings.fromJson({
        'provider': 'ai',
        'model': 'legacy-model',
        'baseUrl': 'https://example.com/v1',
        'proofreadConcurrency': 4,
      });

      expect(restored.proofreadConcurrencyByModel, isEmpty);
      expect(restored.currentModelProofreadConcurrency, 4);
    });

    test('separates provider, base URL, and model identities', () {
      const settings = AgentModelSettings(
        provider: 'AI',
        baseUrl: ' HTTPS://Example.COM/v1 ',
        model: ' Model-A ',
      );

      expect(settings.proofreadConcurrencyKey,
          'ai|https://example.com/v1|model-a');
      expect(
        const AgentModelSettings(
          provider: 'custom',
          baseUrl: 'https://example.com/v1',
          model: 'model-a',
        ).proofreadConcurrencyKey,
        isNot(settings.proofreadConcurrencyKey),
      );
      expect(
        const AgentModelSettings(
          provider: 'ai',
          baseUrl: 'https://other.example/v1',
          model: 'model-a',
        ).proofreadConcurrencyKey,
        isNot(settings.proofreadConcurrencyKey),
      );
      expect(
        const AgentModelSettings(
          provider: 'ai',
          baseUrl: 'https://example.com/v1',
          model: 'model-b',
        ).proofreadConcurrencyKey,
        isNot(settings.proofreadConcurrencyKey),
      );
    });

    test('round-trips per-model proofread batch size', () {
      const original = AgentModelSettings(
        provider: 'ai',
        baseUrl: 'https://example.com/v1',
        model: 'model-a',
        proofreadBatchSize: 15,
        proofreadBatchSizeByModel: {
          'ai|https://example.com/v1|model-a': 12,
          'custom|https://other.example/v1|model-b': 7,
        },
      );

      final restored = AgentModelSettings.fromJson(original.toJson());

      expect(restored.proofreadBatchSize, 15);
      expect(restored.proofreadBatchSizeByModel,
          original.proofreadBatchSizeByModel);
      expect(restored.currentModelProofreadBatchSize, 12);
    });

    test('clamps batch size to 1..100 and defaults to 10', () {
      final restored = AgentModelSettings.fromJson({
        'provider': 'ai',
        'model': 'model-a',
        'baseUrl': 'https://example.com/v1',
        'proofreadBatchSize': 150,
        'proofreadBatchSizeByModel': {
          'ai|https://example.com/v1|model-a': 0,
        },
      });
      expect(restored.proofreadBatchSize, 100);
      expect(restored.currentModelProofreadBatchSize, 1);
      expect(const AgentModelSettings().currentModelProofreadBatchSize, 10);
    });

    test('accepts a batch size of exactly 100', () {
      final restored = AgentModelSettings.fromJson({
        'provider': 'ai',
        'model': 'model-a',
        'baseUrl': 'https://example.com/v1',
        'proofreadBatchSize': 100,
        'proofreadBatchSizeByModel': {
          'ai|https://example.com/v1|model-a': 100,
        },
      });
      expect(restored.proofreadBatchSize, 100);
      expect(restored.currentModelProofreadBatchSize, 100);
    });

    test('clamps concurrency values and ignores malformed map entries', () {
      final restored = AgentModelSettings.fromJson({
        'provider': 'ai',
        'model': 'model-a',
        'baseUrl': 'https://example.com/v1',
        'proofreadConcurrency': 99,
        'proofreadConcurrencyByModel': {
          'ai|https://example.com/v1|model-a': 99,
          'custom|https://example.com/v1|model-b': 0,
          'bad': 'not-a-number',
        },
      });

      expect(restored.currentModelProofreadConcurrency, 10);
      expect(
        restored.proofreadConcurrencyByModel[
            'custom|https://example.com/v1|model-b'],
        1,
      );
      expect(restored.proofreadConcurrencyByModel.containsKey('bad'), isFalse);
      expect(restored.proofreadConcurrency, 10);
    });
  });
}

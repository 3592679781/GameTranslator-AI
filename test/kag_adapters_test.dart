import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/engines/kag/kag_adapter.dart';

void main() {
  group('TyranoScript and Kirikiri KAG adapters', () {
    late Directory root;
    setUp(() async => root = await Directory.systemTemp.createTemp('gta_kag_'));
    tearDown(() async { if (await root.exists()) await root.delete(recursive: true); });

    test('Tyrano extracts dialogue while protecting tags and writes in place', () async {
      final scenario = Directory('${root.path}/data/scenario');
      await scenario.create(recursive: true);
      final file = File('${scenario.path}/scene1.ks');
      await file.writeAsString(
        '[背景 storage=bg1]\n'
        '[name text="Alice"]Hello [r]there.[p]\n'
        '@jump target=*next\n'
        '*next\n'
        '; comment\n',
      );
      final adapter = TyranoScriptAdapter();
      expect(await adapter.detect(root.path), isTrue);
      final entries = await adapter.extract(root.path);
      expect(entries, hasLength(1));
      expect(entries.single.source, contains('⟦TAG_0⟧'));
      expect(entries.single.source, contains('⟦TAG_1⟧'));
      final translated = entries.single.source
          .replaceFirst('Hello', '你好')
          .replaceFirst('there.', '世界。');
      await adapter.apply(root.path, [entries.single.copyWith(target: translated)], createBackup: true);
      final result = await file.readAsString();
      expect(result, contains('[name text="Alice"]你好 [r]世界。[p]'));
      expect(await File('${file.path}.game-translator.bak').exists(), isTrue);
    });

    test('KAG rejects duplicate locators without touching the script', () async {
      final scenario = Directory('${root.path}/data/scenario');
      await scenario.create(recursive: true);
      final file = File('${scenario.path}/duplicate.ks');
      await file.writeAsString('Hello [p]\\n');
      final adapter = TyranoScriptAdapter();
      final entry = (await adapter.extract(root.path)).single;
      await expectLater(
        adapter.apply(root.path, [
          entry.copyWith(target: '你好 ⟦TAG_0⟧'),
          entry.copyWith(target: '再见 ⟦TAG_0⟧'),
        ], createBackup: true),
        throwsA(isA<FormatException>()),
      );
      expect(await file.readAsString(), 'Hello [p]\\n');
      expect(await File('${file.path}.game-translator.bak').exists(), isFalse);
      expect(await File('${file.path}.game-translator.tmp').exists(), isFalse);
    });

    test('Kirikiri recognizes startup.tjs and refuses a translation that drops tags', () async {
      await File('${root.path}/startup.tjs').writeAsString('System.title = "Demo";');
      final file = File('${root.path}/scene.ks');
      await file.writeAsString('[wait time=10]Welcome.[p]\n');
      final adapter = KirikiriAdapter();
      expect(await adapter.detect(root.path), isTrue);
      final entries = await adapter.extract(root.path);
      expect(entries.single.source, contains('⟦TAG_0⟧'));
      await expectLater(
        adapter.apply(root.path, [entries.single.copyWith(target: '欢迎。')], createBackup: true),
        throwsFormatException,
      );
      expect(await file.readAsString(), '[wait time=10]Welcome.[p]\n');
    });
  });
}

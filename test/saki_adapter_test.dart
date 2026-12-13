import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/engines/saki/saki_adapter.dart';

void main() {
  group('SakiEngine SKS adapter', () {
    late Directory root;
    late Directory scripts;
    setUp(() async {
      root = await Directory.systemTemp.createTemp('gta_saki_');
      scripts = Directory('${root.path}/GameScript');
      await Directory('${scripts.path}/configs').create(recursive: true);
      await File('${scripts.path}/configs/configs.sks')
          .writeAsString('script_default_language: zhs\n');
    });
    tearDown(() async { if (await root.exists()) await root.delete(recursive: true); });

    test('extracts character dialogue, menu choices and narration', () async {
      final file = File('${scripts.path}/start.sks');
      await file.writeAsString(
        'label start\n'
        'yk pose2 happy "/zhs 你好。/ /en Hello./"\n'
        'menu\n'
        '"给她巧克力" choice_chocolate\n'
        'endmenu\n'
        '"这是一段旁白。"\n',
      );
      final adapter = SakiEngineAdapter();
      expect(await adapter.detect(root.path), isTrue);
      final entries = await adapter.extract(root.path);
      expect(entries.map((e) => e.source), containsAll(['你好。', '给她巧克力', '这是一段旁白。']));
    });

    test('updates only the selected language fragment and preserves other languages', () async {
      final file = File('${scripts.path}/start.sks');
      await file.writeAsString('yk happy "/zhs 你好。/ /en Hello./"\n');
      final adapter = SakiEngineAdapter();
      final entries = await adapter.extract(root.path);
      expect(entries.single.source, '你好。');
      await adapter.apply(root.path, [
        entries.single.copyWith(target: 'こんにちは'),
      ], createBackup: true, targetLanguage: '日语');
      final result = await file.readAsString();
      expect(result, contains('/zhs 你好。/'));
      expect(result, contains('/en Hello./'));
      expect(result, contains('/jp こんにちは/'));
      expect(await File('${file.path}.game-translator.bak').exists(), isTrue);
    });

    test('adds a missing target language without replacing the default text', () async {
      final file = File('${scripts.path}/start.sks');
      await file.writeAsString('"欢迎来到游戏。"\n');
      final adapter = SakiEngineAdapter();
      final entries = await adapter.extract(root.path);
      await adapter.apply(root.path, [
        entries.single.copyWith(target: 'Welcome to the game.'),
      ], createBackup: true, targetLanguage: '英语');
      expect(await file.readAsString(), contains('"欢迎来到游戏。 /en Welcome to the game./"'));
    });

    test('updates multiple quoted strings on one line from right to left', () async {
      final file = File('${scripts.path}/same-line.sks');
      await file.writeAsString('yk happy "First" "Second"\\r\\n');
      final adapter = SakiEngineAdapter();
      final entries = await adapter.extract(root.path);
      expect(entries.map((entry) => entry.source), ['First', 'Second']);
      await adapter.apply(root.path, [
        entries[0].copyWith(target: '第一条翻译长度远远超过原文'),
        entries[1].copyWith(target: '第二条'),
      ], createBackup: true, targetLanguage: '日语');
      final result = await file.readAsString();
      expect(result, contains('"First /jp 第一条翻译长度远远超过原文/" "Second /jp 第二条/"'));
      expect(result, endsWith('\\r\\n'));
      expect(await File('${file.path}.game-translator.bak').readAsString(), 'yk happy "First" "Second"\\r\\n');
    });

    test('rejects duplicate SKS locators before creating a backup', () async {
      final file = File('${scripts.path}/duplicate.sks');
      await file.writeAsString('yk happy "Hello"\\n');
      final adapter = SakiEngineAdapter();
      final entry = (await adapter.extract(root.path)).single;
      await expectLater(
        adapter.apply(root.path, [
          entry.copyWith(target: '你好'),
          entry.copyWith(target: '再见'),
        ], createBackup: true, targetLanguage: '日语'),
        throwsA(isA<FormatException>()),
      );
      expect(await file.readAsString(), 'yk happy "Hello"\\n');
      expect(await File('${file.path}.game-translator.bak').exists(), isFalse);
    });

    test('preflights every SKS file before replacing any file', () async {
      final first = File('${scripts.path}/a.sks');
      final second = File('${scripts.path}/b.sks');
      await first.writeAsString('yk happy "First"\\n');
      await second.writeAsString('yk happy "Second"\\n');
      final adapter = SakiEngineAdapter();
      final entries = await adapter.extract(root.path);
      final firstEntry = entries.singleWhere((entry) => entry.source == 'First');
      final secondEntry = entries.singleWhere((entry) => entry.source == 'Second');
      await second.writeAsString('yk happy "Changed externally"\\n');
      final before = await first.readAsString();
      await expectLater(
        adapter.apply(root.path, [
          firstEntry.copyWith(target: '第一'),
          secondEntry.copyWith(target: '第二'),
        ], createBackup: true, targetLanguage: '日语'),
        throwsA(isA<FormatException>()),
      );
      expect(await first.readAsString(), before);
      expect(await File('${first.path}.game-translator.bak').exists(), isFalse);
      expect(await File('${first.path}.game-translator.tmp').exists(), isFalse);
    });

  });
}

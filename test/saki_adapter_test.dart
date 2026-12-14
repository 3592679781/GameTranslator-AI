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

    test('writes multiple translated strings on the same line without offset drift', () async {
      final file = File('${scripts.path}/start.sks');
      await file.writeAsString('yk happy "First line" "Second line"\\n');
      final adapter = SakiEngineAdapter();
      final entries = await adapter.extract(root.path);
      expect(entries.map((entry) => entry.source), ['First line', 'Second line']);

      await adapter.apply(root.path, [
        entries[0].copyWith(target: '第一段较长的翻译文本'),
        entries[1].copyWith(target: '第二段'),
      ], createBackup: true, targetLanguage: '简体中文');

      final updated = await adapter.extract(root.path);
      expect(updated.map((entry) => entry.source), ['First line', 'Second line']);
      final output = await file.readAsString();
      expect(output, contains('/zhs 第一段较长的翻译文本/'));
      expect(output, contains('/zhs 第二段/'));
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
  });
}

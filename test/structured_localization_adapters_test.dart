import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/engines/structured/po_csv_adapter.dart';

void main() {
  group('Godot and Visionaire structured localization', () {
    late Directory root;
    setUp(() async => root = await Directory.systemTemp.createTemp('gta_structured_'));
    tearDown(() async { if (await root.exists()) await root.delete(recursive: true); });

    test('Godot CSV extracts keyed text and writes target language with backup', () async {
      await File('${root.path}/project.godot').writeAsString('config_version=5\n');
      final dir = Directory('${root.path}/translations');
      await dir.create();
      final file = File('${dir.path}/game.csv');
      await file.writeAsString(
        'keys,en,zh\n'
        'WELCOME,"Hello, player",""\n'
        'MULTILINE,"Line one\nLine two",""\n',
      );
      final adapter = GodotAdapter();
      expect(await adapter.detect(root.path), isTrue);
      final entries = await adapter.extract(root.path);
      expect(entries.map((e) => e.source), containsAll(['Hello, player', 'Line one\nLine two']));
      await adapter.apply(root.path, [
        entries.first.copyWith(target: '你好，玩家'),
      ], createBackup: true);
      expect(await file.readAsString(), contains('WELCOME,"Hello, player",你好，玩家'));
      expect(await File('${file.path}.game-translator.bak').exists(), isTrue);
    });

    test('Godot PO extracts contextual singular strings and writes multiline target', () async {
      await File('${root.path}/project.godot').writeAsString('config_version=5\n');
      final dir = Directory('${root.path}/locale');
      await dir.create();
      final file = File('${dir.path}/zh.po');
      await file.writeAsString(
        'msgid ""\n'
        'msgstr ""\n'
        '"Content-Type: text/plain; charset=UTF-8\\n"\n'
        '\n'
        'msgctxt "menu"\n'
        'msgid "New Game"\n'
        'msgstr ""\n',
      );
      final adapter = GodotAdapter();
      final entries = await adapter.extract(root.path);
      expect(entries.single.source, 'New Game');
      expect(entries.single.context, 'menu');
      await adapter.apply(root.path, [entries.single.copyWith(target: '新游戏')], createBackup: true);
      expect(await file.readAsString(), contains('msgstr "新游戏"'));
      expect(await File('${file.path}.game-translator.bak').exists(), isTrue);
    });

    test('Godot PO safely updates multiple entries including multiline msgstr', () async {
      await File('${root.path}/project.godot').writeAsString('config_version=5\n');
      final dir = Directory('${root.path}/locale');
      await dir.create();
      final file = File('${dir.path}/multi.po');
      await file.writeAsString(
        'msgid ""\n'
        'msgstr ""\n'
        '"Content-Type: text/plain; charset=UTF-8\\\n"\n'
        '\n'
        'msgctxt "first"\n'
        'msgid "First message"\n'
        'msgstr ""\n'
        '"old translation continuation"\n'
        '\n'
        'msgid "Second message"\n'
        'msgstr ""\n',
      );
      final adapter = GodotAdapter();
      final entries = await adapter.extract(root.path);
      expect(entries.map((entry) => entry.source), ['First message', 'Second message']);
      await adapter.apply(root.path, [
        entries[0].copyWith(target: '第一条译文'),
        entries[1].copyWith(target: '第二条译文'),
      ], createBackup: true);
      final result = await file.readAsString();
      expect(result, contains('msgstr "第一条译文"'));
      expect(result, contains('msgstr "第二条译文"'));
      expect(result, isNot(contains('old translation continuation')));
      expect(await File('${file.path}.game-translator.bak').exists(), isTrue);
    });

    test('Godot PO rejects stale msgid before creating a backup', () async {
      await File('${root.path}/project.godot').writeAsString('config_version=5\n');
      final dir = Directory('${root.path}/locale');
      await dir.create();
      final file = File('${dir.path}/stale.po');
      await file.writeAsString(
        'msgid "Original"\n'
        'msgstr ""\n',
      );
      final adapter = GodotAdapter();
      final entries = await adapter.extract(root.path);
      await file.writeAsString('msgid "Edited"\nmsgstr ""\n');
      final changed = await file.readAsString();
      await expectLater(
        adapter.apply(root.path, [entries.single.copyWith(target: '译文')], createBackup: true),
        throwsA(isA<FormatException>()),
      );
      expect(await file.readAsString(), changed);
      expect(await File('${file.path}.game-translator.bak').exists(), isFalse);
    });

    test('Visionaire CSV preserves CRLF and preflights all files before replacement', () async {
      await File('${root.path}/adventure.ved').writeAsString('<visionaire/>');
      final first = File('${root.path}/a.csv');
      final second = File('${root.path}/b.csv');
      await first.writeAsString('id,en,zh\r\n1,First,\r\n');
      await second.writeAsString('id,en,zh\r\n2,Second,\r\n');
      final adapter = VisionaireAdapter();
      final entries = await adapter.extract(root.path);
      final firstEntry = entries.singleWhere((entry) => entry.source == 'First');
      final secondEntry = entries.singleWhere((entry) => entry.source == 'Second');
      await second.writeAsString('id,en,zh\r\n2,Changed externally,\r\n');
      final firstBefore = await first.readAsString();
      await expectLater(
        adapter.apply(root.path, [
          firstEntry.copyWith(target: '第一'),
          secondEntry.copyWith(target: '第二'),
        ], createBackup: true),
        throwsA(isA<FormatException>()),
      );
      expect(await first.readAsString(), firstBefore);
      expect(firstBefore, contains('\r\n'));
      expect(await File('${first.path}.game-translator.bak').exists(), isFalse);
      expect(await File('${first.path}.game-translator.tmp').exists(), isFalse);
    });
    test('Visionaire detects .ved and preserves semicolon CSV exchange format', () async {
      await File('${root.path}/adventure.ved').writeAsString('<visionaire/>');
      final file = File('${root.path}/texts.csv');
      await file.writeAsString('id;en;zh\n101;"Open; the door";\n102;Leave;\n');
      final adapter = VisionaireAdapter();
      expect(await adapter.detect(root.path), isTrue);
      final entries = await adapter.extract(root.path);
      expect(entries.map((e) => e.source), contains('Open; the door'));
      await adapter.apply(root.path, [
        entries.first.copyWith(target: '开门'),
      ], createBackup: true);
      final result = await file.readAsString();
      expect(result, contains('101;"Open; the door";开门'));
      expect(await File('${file.path}.game-translator.bak').exists(), isTrue);
    });
  });
}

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

    test('Godot TSCN and TRES extract selected text properties and safely write back', () async {
      await File('${root.path}/project.godot').writeAsString('config_version=5\n');
      final scenes = Directory('${root.path}/scenes');
      await scenes.create();
      final file = File('${scenes.path}/menu.tscn');
      await file.writeAsString(
        '[node name="StartButton" type="Button"]\r\n'
        'text = "Start Game" # visible button caption\r\n'
        'tooltip_text = "Open the\\nmenu"\\r\\n'
        'script = ExtResource("1_script")\r\n',
      );
      final resource = File('${scenes.path}/menu_theme.tres');
      await resource.writeAsString('title = "Pause Menu"\\n');
      final adapter = GodotAdapter();
      final entries = await adapter.extract(root.path);
      expect(entries.map((entry) => entry.source), ['Start Game', 'Open the\nmenu', 'Pause Menu']);
      await adapter.apply(root.path, [
        entries.first.copyWith(target: '开始游戏'),
        entries[1].copyWith(target: '打开菜单'),
        entries[2].copyWith(target: '暂停菜单'),
      ], createBackup: true);
      final updated = await file.readAsString();
      expect(updated, contains('text = "开始游戏" # visible button caption'));
      expect(updated, contains('tooltip_text = "打开菜单"'));
      expect(updated, contains('script = ExtResource("1_script")'));
      expect(await resource.readAsString(), contains('title = "暂停菜单"'));
      expect(await File('${file.path}.game-translator.bak').exists(), isTrue);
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

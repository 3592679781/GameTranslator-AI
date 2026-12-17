import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/core/models/entry.dart';
import 'package:game_translator_ai/engines/rpgmaker/rpg_maker_marshal_adapter.dart';
import 'package:game_translator_ai/engines/rpgmaker/ruby_marshal.dart';

Uint8List _fixture(String name) => File('test/fixtures/$name').readAsBytesSync();

Future<Directory> _projectWith(String version, Map<String, String> fixtures) async {
  final root = await Directory.systemTemp.createTemp('rgss_${version}_');
  final data = Directory('${root.path}/Data');
  await data.create(recursive: true);
  for (final entry in fixtures.entries) {
    await File('${data.path}/${entry.key}').writeAsBytes(_fixture(entry.value), flush: true);
  }
  return root;
}

void main() {
  group('Ruby Marshal reader', () {
    test('reads VX Ace UTF-8 map commands with stable locators', () {
      final document = RubyMarshalDocument.parse(_fixture('rgss_vxace_map.rxdata'));
      final strings = document.collectStrings();
      expect(strings[r'$.@display_name']!.text, 'Town');
      expect(strings[r'$.@battleback_name']!.text, 'Grass');
      expect(
        strings[r'$.@events{1}.@pages[0].@list[1].@parameters[0]']!.text,
        'Hello hero',
      );
      expect(
        strings[r'$.@events{1}.@pages[0].@list[3].@parameters[0][0]']!.text,
        'Yes',
      );
      expect(
        strings[r'$.@events{1}.@pages[0].@list[3].@parameters[0][1]']!.text,
        'No',
      );
    });

    test('decodes Ruby 1.8 CP932 strings without encoding metadata', () {
      final document = RubyMarshalDocument.parse(_fixture('rgss_xp_actor.rxdata'));
      final strings = document.collectStrings();
      expect(strings[r'$.@name']!.text, 'アリス');
      expect(strings[r'$.@nickname']!.text, 'ありす');
      expect(strings[r'$.@description']!.text, '主人公');
      expect(strings[r'$.@name']!.encoding, 'shift_jis');
    });

    test('preserves shared string references through a rebuild', () {
      final document = RubyMarshalDocument.parse(_fixture('rgss_shared_item.rxdata'));
      final strings = document.collectStrings();
      final name = strings[r'$.@name']!;
      expect(name.text, 'Potion');
      final rebuilt = document.rebuild([
        MarshalStringEdit(node: name, source: 'Potion', target: '恢复药剂'),
      ]);
      final verified = RubyMarshalDocument.parse(rebuilt);
      final after = verified.collectStrings();
      // The shared Ruby string node is edited once; the @description link
      // still points at the same object and therefore reads the new value.
      expect(after[r'$.@name']!.text, '恢复药剂');
      expect(after[r'$.@description']!.text, '恢复药剂');
      expect(rebuilt.length, isNot(document.bytes.length));
    });

    test('rejects truncated streams, unknown tags and unsupported records', () {
      expect(
        () => RubyMarshalDocument.parse(Uint8List.fromList([4, 8, 0x69])),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => RubyMarshalDocument.parse(Uint8List.fromList([4, 8, 0x53, 0x3a, 0x06, 0x41, 0x00])),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => RubyMarshalDocument.parse(Uint8List.fromList([4, 8, 0x5b, 0x06, 0x69, 0x06, 0x00])),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects stale source text on rebuild', () {
      final document = RubyMarshalDocument.parse(_fixture('rgss_vxace_actors.rxdata'));
      final strings = document.collectStrings();
      final name = strings[r'$[0].@name']!;
      expect(
        () => document.rebuild([
          MarshalStringEdit(node: name, source: 'Changed', target: '改变'),
        ]),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('RPG Maker XP / VX / VX Ace adapter', () {
    test('detects only its own version extension', () async {
      final root = await _projectWith('xp', {'Actors.rxdata': 'rgss_xp_actor.rxdata'});
      addTearDown(() => root.delete(recursive: true));
      expect(await RpgMakerMarshalAdapter('xp').detect(root.path), isTrue);
      expect(await RpgMakerMarshalAdapter('vx').detect(root.path), isFalse);
      expect(await RpgMakerMarshalAdapter('vx_ace').detect(root.path), isFalse);
    });

    test('extracts XP CP932 database fields and event dialogue', () async {
      final root = await _projectWith('xp', {
        'Actors.rxdata': 'rgss_xp_actor.rxdata',
        'Map001.rxdata': 'rgss_xp_map.rxdata',
      });
      addTearDown(() => root.delete(recursive: true));
      final entries = await RpgMakerMarshalAdapter('xp').extract(root.path);
      final sources = entries.map((entry) => entry.source).toSet();
      expect(sources, containsAll(['アリス', 'ありす', '主人公', 'こんにちは', '続きの行', '村']));
      expect(sources, isNot(contains('Face')));
    });

    test('extracts VX Ace event commands, choices and speaker name', () async {
      final root = await _projectWith('vx_ace', {
        'Map001.rvdata2': 'rgss_vxace_map.rxdata',
        'Actors.rvdata2': 'rgss_vxace_actors.rxdata',
      });
      addTearDown(() => root.delete(recursive: true));
      final entries = await RpgMakerMarshalAdapter('vx_ace').extract(root.path);
      final sources = entries.map((entry) => entry.source).toSet();
      expect(sources, containsAll(['Town', 'Grass', 'EV001', 'Hello hero', 'Second line', 'Yes', 'No', 'Alice', 'Al', 'A hero']));
    });

    test('writes back CP932 translations with backup and re-read verification', () async {
      final root = await _projectWith('xp', {'Actors.rxdata': 'rgss_xp_actor.rxdata'});
      addTearDown(() => root.delete(recursive: true));
      final adapter = RpgMakerMarshalAdapter('xp');
      final entries = await adapter.extract(root.path);
      final nameEntry = entries.firstWhere((entry) => entry.locator == r'$.@name');
      final translated = entries
          .map((entry) => entry.locator == nameEntry.locator
              ? entry.copyWith(target: 'アリス改')
              : entry.copyWith(target: entry.source))
          .toList();
      await adapter.apply(root.path, translated, createBackup: true);
      expect(
        await File('${root.path}/Data/Actors.rxdata.game-translator.bak').exists(),
        isTrue,
      );
      final after = await adapter.extract(root.path);
      expect(after.firstWhere((entry) => entry.locator == r'$.@name').source, 'アリス改');
    });

    test('writes back VX Ace UTF-8 dialogue and keeps non-target fields', () async {
      final root = await _projectWith('vx_ace', {'Map001.rvdata2': 'rgss_vxace_map.rxdata'});
      addTearDown(() => root.delete(recursive: true));
      final adapter = RpgMakerMarshalAdapter('vx_ace');
      final entries = await adapter.extract(root.path);
      final dialogue = entries.firstWhere((entry) => entry.locator.endsWith('@list[1].@parameters[0]'));
      await adapter.apply(
        root.path,
        [dialogue.copyWith(target: '你好，勇者')],
        createBackup: true,
      );
      final after = await adapter.extract(root.path);
      expect(
        after.firstWhere((entry) => entry.locator == dialogue.locator).source,
        '你好，勇者',
      );
      expect(after.map((entry) => entry.source), contains('Town'));
      expect(after.map((entry) => entry.source), contains('Second line'));
    });

    test('refuses stale source text and leaves the original file untouched', () async {
      final root = await _projectWith('vx_ace', {'Actors.rvdata2': 'rgss_vxace_actors.rxdata'});
      addTearDown(() => root.delete(recursive: true));
      final adapter = RpgMakerMarshalAdapter('vx_ace');
      final entries = await adapter.extract(root.path);
      final file = File('${root.path}/Data/Actors.rvdata2');
      final original = await file.readAsBytes();
      final first = entries.first;
      final stale = TranslationEntry(
        id: first.id,
        file: first.file,
        locator: first.locator,
        source: 'stale source text',
        target: '改',
      );
      await expectLater(
        adapter.apply(root.path, [stale], createBackup: true),
        throwsA(isA<FormatException>()),
      );
      expect(await file.readAsBytes(), original);
    });

    test('rejects files with the wrong extension and path traversal', () async {
      final root = await _projectWith('vx', {'Actors.rvdata': 'rgss_xp_actor.rxdata'});
      addTearDown(() => root.delete(recursive: true));
      final adapter = RpgMakerMarshalAdapter('vx');
      // The fixture is a Ruby Marshal stream, but the XP fixture uses .rxdata;
      // VX detection must not claim it when no .rvdata exists.
      expect(await adapter.detect(root.path), isTrue);
      final wrongExtension = TranslationEntry(
        id: 'x', file: 'Data/Actors.rxdata', locator: r'$.@name', source: 'x', target: 'y',
      );
      await expectLater(
        adapter.apply(root.path, [wrongExtension], createBackup: true),
        throwsA(isA<FormatException>()),
      );
      final traversal = TranslationEntry(
        id: 'y', file: '../evil.rvdata', locator: r'$.@name', source: 'x', target: 'y',
      );
      await expectLater(
        adapter.apply(root.path, [traversal], createBackup: true),
        throwsA(isA<FormatException>()),
      );
    });
  });
}

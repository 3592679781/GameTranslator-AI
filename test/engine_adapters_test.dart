import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/engines/rpgmaker/rpgmaker_adapter.dart';
import 'package:game_translator_ai/engines/renpy/renpy_adapter.dart';
import 'package:game_translator_ai/engines/xunity/xunity_adapter.dart';

void main() {
  group('Engine adapters', () {
    late Directory root;
    setUp(() async { root = await Directory.systemTemp.createTemp('gta_test_'); });
    tearDown(() async { if (await root.exists()) await root.delete(recursive: true); });

    test('RPG Maker extracts dialogue and choices, then writes with backup', () async {
      final data = Directory('${root.path}/data');
      await data.create();
      final file = File('${data.path}/Map001.json');
      await file.writeAsString(jsonEncode({'events': [null, {'pages': [{'list': [
        {'code': 401, 'parameters': ['Hello hero']},
        {'code': 401, 'parameters': ['Second line']},
        {'code': 102, 'parameters': [['Yes', 'No']]},
      ]}]}]}));
      final adapter = RpgMakerAdapter();
      expect(await adapter.detect(root.path), isTrue);
      final entries = await adapter.extract(root.path);
      expect(entries.map((e) => e.source), containsAll(['Hello hero\nSecond line', 'Yes', 'No']));
      final secondRoot = await Directory.systemTemp.createTemp('gta_stable_');
      addTearDown(() async { if (await secondRoot.exists()) await secondRoot.delete(recursive: true); });
      final secondData = Directory('${secondRoot.path}/data');
      await secondData.create();
      await File('${secondData.path}/Map001.json').writeAsString(jsonEncode({'events': [null, {'pages': [{'list': [
        {'code': 401, 'parameters': ['Hello changed']},
        {'code': 401, 'parameters': ['Second line']},
        {'code': 102, 'parameters': [['Yes', 'No']]},
      ]}]}]}));
      final changedEntries = await adapter.extract(secondRoot.path);
      expect(changedEntries.first.id, entries.first.id, reason: 'Entry ID must remain stable when source text changes at the same locator.');
      final translated = entries.map((e) => e.copyWith(target: e.source.contains('\n') ? '第一行译文\n第二行译文' : '译文')).toList();
      await adapter.apply(root.path, translated, createBackup: true);
      expect(await File('${file.path}.game-translator.bak').exists(), isTrue);
      expect(await file.readAsString(), contains('第一行译文'));
      expect(await file.readAsString(), contains('第二行译文'));
      final roundTrip = await adapter.extract(root.path);
      expect(roundTrip.map((entry) => entry.source), contains('第一行译文\n第二行译文'));
      expect(roundTrip.map((entry) => entry.source), containsAll(['译文', '译文']));
    });

    test('RPG Maker refuses stale source without changing file or creating backup', () async {
      final data = Directory('${root.path}/data');
      await data.create();
      final file = File('${data.path}/Map001.json');
      await file.writeAsString(jsonEncode({
        'events': [null, {'pages': [{'list': [
          {'code': 401, 'parameters': ['Original line']},
        ]}]}],
      }));
      final adapter = RpgMakerAdapter();
      final entries = await adapter.extract(root.path);
      expect(entries, hasLength(1));
      const changed = '{"events":[null,{"pages":[{"list":[{"code":401,"parameters":["Edited outside app"]}]}]}]}';
      await file.writeAsString(changed);
      await expectLater(
        adapter.apply(root.path, [entries.single.copyWith(target: '译文')], createBackup: true),
        throwsA(isA<FormatException>()),
      );
      expect(await file.readAsString(), changed);
      expect(await File('${file.path}.game-translator.bak').exists(), isFalse);
    });

    test('RenPy imports official old/new pairs and writes new line', () async {
      final dir = Directory('${root.path}/game/tl/chinese');
      await dir.create(recursive: true);
      final file = File('${dir.path}/script.rpy');
      await file.writeAsString('translate chinese strings:\n    old "Hello"\n    new "Hello"\n');
      final adapter = RenpyAdapter();
      expect(await adapter.detect(root.path), isTrue);
      final entries = await adapter.extract(root.path);
      expect(entries.single.source, 'Hello');
      await adapter.apply(root.path, [entries.single.copyWith(target: '你好')], createBackup: true);
      expect(await file.readAsString(), contains('new "你好"'));
      expect(await File('${file.path}.game-translator.bak').exists(), isTrue);
    });

    test('RenPy refuses changed target text without replacing the file', () async {
      final dir = Directory('${root.path}/game/tl/chinese');
      await dir.create(recursive: true);
      final file = File('${dir.path}/script.rpy');
      await file.writeAsString(
        'translate chinese strings:\n'
        '    old "Hello"\n'
        '    new "Hello"\n',
      );
      final adapter = RenpyAdapter();
      final entries = await adapter.extract(root.path);
      await file.writeAsString(
        'translate chinese strings:\n'
        '    old "Hello"\n'
        '    new "Changed by another editor"\n',
      );
      final changed = await file.readAsString();
      await expectLater(
        adapter.apply(root.path, [entries.single.copyWith(target: '你好')], createBackup: true),
        throwsA(isA<FormatException>()),
      );
      expect(await file.readAsString(), changed);
      expect(await File('${file.path}.game-translator.bak').exists(), isFalse);
    });

    test('RenPy applies multiple multiline replacements from bottom to top', () async {
      final dir = Directory('${root.path}/game/tl/chinese');
      await dir.create(recursive: true);
      final file = File('${dir.path}/multi.rpy');
      await file.writeAsString(
        'translate chinese strings:\n'
        '    old """First\n'
        'line"""\n'
        '    new """First\n'
        'line"""\n'
        '    old """Second\n'
        'line"""\n'
        '    new """Second\n'
        'line"""\n',
      );
      final adapter = RenpyAdapter();
      final entries = await adapter.extract(root.path);
      expect(entries, hasLength(2));
      await adapter.apply(root.path, [
        entries[0].copyWith(target: '第一条\n内容\n增加一行'),
        entries[1].copyWith(target: '第二条'),
      ], createBackup: true);
      final result = await file.readAsString();
      expect(result, contains('new """第一条\n内容\n增加一行"""'));
      expect(result, contains('new """第二条"""'));
      expect(await adapter.extract(root.path), hasLength(2));
    });

    test('RenPy ignores old/new-looking text inside Python translation blocks', () async {
      final dir = Directory('${root.path}/game/tl/chinese');
      await dir.create(recursive: true);
      final file = File('${dir.path}/python.rpy');
      await file.writeAsString(
        'translate chinese python:\n'
        '    script = """\n'
        '    old "not dialogue"\n'
        '    new "not dialogue"\n'
        '    """\n'
        'translate chinese strings:\n'
        '    old "Real text"\n'
        '    new "Real text"\n',
      );
      final entries = await RenpyAdapter().extract(root.path);
      expect(entries, hasLength(1));
      expect(entries.single.source, 'Real text');
    });

    test('RenPy preserves CRLF and absence of trailing newline', () async {
      final dir = Directory('${root.path}/game/tl/chinese');
      await dir.create(recursive: true);
      final file = File('${dir.path}/line-endings.rpy');
      const original =
          'translate chinese strings:\r\n'
          '    old "Hello"\r\n'
          '    new "Hello"';
      await file.writeAsString(original);
      final adapter = RenpyAdapter();
      final entries = await adapter.extract(root.path);
      await adapter.apply(
        root.path,
        [entries.single.copyWith(target: '你好')],
        createBackup: true,
      );
      expect(
        await file.readAsString(),
        'translate chinese strings:\r\n'
        '    old "Hello"\r\n'
        '    new "你好"',
      );
      expect(await File('${file.path}.game-translator.bak').readAsString(), original);
    });

    test('RenPy preflights every file before replacing any file', () async {
      final dir = Directory('${root.path}/game/tl/chinese');
      await dir.create(recursive: true);
      final first = File('${dir.path}/a.rpy');
      final second = File('${dir.path}/b.rpy');
      await first.writeAsString(
        'translate chinese strings:\n'
        '    old "First"\n'
        '    new "First"\n',
      );
      await second.writeAsString(
        'translate chinese strings:\n'
        '    old "Second"\n'
        '    new "Second"\n',
      );
      final adapter = RenpyAdapter();
      final entries = await adapter.extract(root.path);
      final firstOriginal = await first.readAsString();
      await second.writeAsString(
        'translate chinese strings:\n'
        '    old "Second"\n'
        '    new "Changed outside app"\n',
      );
      final secondChanged = await second.readAsString();
      await expectLater(
        adapter.apply(
          root.path,
          entries.map((entry) => entry.copyWith(target: '译文')).toList(),
          createBackup: true,
        ),
        throwsA(isA<FormatException>()),
      );
      expect(await first.readAsString(), firstOriginal);
      expect(await second.readAsString(), secondChanged);
      expect(await File('${first.path}.game-translator.bak').exists(), isFalse);
      expect(await File('${first.path}.game-translator.tmp').exists(), isFalse);
    });

    test('UnityCrashHandler64 marker identifies a Unity game without claiming XUnity text exists', () async {
      await File('${root.path}/UnityCrashHandler64.exe').writeAsBytes([0, 1, 2, 3]);
      final adapter = XUnityAdapter();
      expect(await adapter.detect(root.path), isTrue);
      expect(await adapter.extract(root.path), isEmpty);
    });

    test('UnityPlayer and GameAssembly markers identify Unity builds', () async {
      await File('${root.path}/UnityPlayer.dll').writeAsBytes([0, 1]);
      final adapter = XUnityAdapter();
      expect(await adapter.detect(root.path), isTrue);
      await File('${root.path}/UnityPlayer.dll').delete();
      await File('${root.path}/GameAssembly.dll').writeAsBytes([0, 1]);
      expect(await adapter.detect(root.path), isTrue);
      expect(await adapter.extract(root.path), isEmpty);
    });

    test('XUnity detects and imports AutoTranslator Translation folder', () async {
      final dir = Directory('${root.path}/AutoTranslator/Translation/zh/Text');
      await dir.create(recursive: true);
      await File('${dir.path}/_AutoGeneratedTranslations.txt').writeAsString('Start=开始\\n');
      final adapter = XUnityAdapter();
      expect(await adapter.detect(root.path), isTrue);
      final entries = await adapter.extract(root.path);
      expect(entries.single.source, 'Start');
    });

    test('XUnity imports cache and writes translation while preserving key', () async {
      final dir = Directory('${root.path}/BepInEx/Translation/zh/Text');
      await dir.create(recursive: true);
      final file = File('${dir.path}/_AutoGeneratedTranslations.txt');
      await file.writeAsString('Hello=Hello\nSecond line=Second line\n');
      final adapter = XUnityAdapter();
      expect(await adapter.detect(root.path), isTrue);
      final entries = await adapter.extract(root.path);
      expect(entries.map((e) => e.source), ['Hello', 'Second line']);
      await adapter.apply(root.path, [entries.first.copyWith(target: '你好')], createBackup: true);
      expect(await file.readAsString(), contains('Hello=你好'));
      expect(await File('${file.path}.game-translator.bak').exists(), isTrue);
    });

    test('RPG Maker validates every file before writing any file', () async {
      final data = Directory('${root.path}/data');
      await data.create();
      final valid = File('${data.path}/Map001.json');
      final stale = File('${data.path}/Map002.json');
      await valid.writeAsString(jsonEncode({
        'events': [null, {'pages': [{'list': [
          {'code': 401, 'parameters': ['Map one original']},
        ]}]}],
      }));
      await stale.writeAsString(jsonEncode({
        'events': [null, {'pages': [{'list': [
          {'code': 401, 'parameters': ['Map two original']},
        ]}]}],
      }));
      final adapter = RpgMakerAdapter();
      final entries = await adapter.extract(root.path);
      final first = entries.singleWhere((entry) => entry.source == 'Map one original');
      final second = entries.singleWhere((entry) => entry.source == 'Map two original');
      await stale.writeAsString((await stale.readAsString()).replaceFirst('Map two original', 'Edited elsewhere'));
      final validBefore = await valid.readAsString();
      await expectLater(
        adapter.apply(root.path, [
          first.copyWith(target: '地图一'),
          second.copyWith(target: '地图二'),
        ], createBackup: true),
        throwsA(isA<FormatException>()),
      );
      expect(await valid.readAsString(), validBefore);
      expect(await File('${valid.path}.game-translator.bak').exists(), isFalse);
      expect(await File('${valid.path}.game-translator.tmp').exists(), isFalse);
    });

    test('RPG Maker MZ extracts and writes Show Text speaker name', () async {
      final data = Directory('${root.path}/data');
      await data.create();
      final file = File('${data.path}/Map001.json');
      await file.writeAsString(jsonEncode({
        'events': [null, {'pages': [{'list': [
          {'code': 101, 'parameters': ['Actor1', 0, 0, 2, 'Captain']},
          {'code': 401, 'parameters': ['Welcome aboard.']},
        ]}]}],
      }));
      final adapter = RpgMakerAdapter();
      final entries = await adapter.extract(root.path);
      final speaker = entries.singleWhere((entry) => entry.source == 'Captain');
      await adapter.apply(root.path, [speaker.copyWith(target: '船长')], createBackup: true);
      final updated = await adapter.extract(root.path);
      expect(updated.map((entry) => entry.source), contains('船长'));
      expect(await file.readAsString(), contains('船长'));
      expect(await File('${file.path}.game-translator.bak').exists(), isTrue);
    });

    test('RPG Maker extracts MapInfos and scroll text command 405', () async {
      final data = Directory(root.path + '/data');
      await data.create();
      await File(data.path + '/MapInfos.json').writeAsString(jsonEncode([null, {'name': 'Village'}]));
      await File(data.path + '/Map001.json').writeAsString(jsonEncode({
        'events': [null, {'pages': [{'list': [
          {'code': 105, 'parameters': [0, 0]},
          {'code': 405, 'parameters': ['Notice one']},
          {'code': 405, 'parameters': ['Notice two']},
          {'code': 325, 'parameters': [1, 'Actor profile']},
        ]}]}]
      }));
      final entries = await RpgMakerAdapter().extract(root.path);
      expect(entries.map((e) => e.source), containsAll([
        'Village', 'Notice one\nNotice two', 'Actor profile'
      ]));
    });

    test('RenPy accepts comments after old/new strings', () async {
      final dir = Directory(root.path + '/game/tl/chinese');
      await dir.create(recursive: true);
      final file = File(dir.path + '/script.rpy');
      await file.writeAsString('translate chinese strings:\n    old "Hello" # source\n    new "Hello" # target\n');
      final entries = await RenpyAdapter().extract(root.path);
      expect(entries.single.source, 'Hello');
      await RenpyAdapter().apply(root.path, [entries.single.copyWith(target: '你好')], createBackup: true);
      expect(await file.readAsString(), contains('new "你好"'));
    });

    test('XUnity supports escaped equals and exports translated entries', () async {
      final dir = Directory(root.path + '/BepInEx/Translation/zh/Text');
      await dir.create(recursive: true);
      final file = File(dir.path + '/_AutoGeneratedTranslations.txt');
      await file.writeAsString(r'Key\=Part=Value' + '\n');
      final adapter = XUnityAdapter();
      final entries = await adapter.extract(root.path);
      expect(entries.single.source, 'Key=Part');
      final translated = entries.single.copyWith(target: '译文=部分');
      await adapter.exportTranslations(root.path, 'zh', [translated]);
      final exported = await File(dir.path + '/_GameTranslator-Export.txt').readAsString();
      expect(exported, contains(r'Key\=Part=译文\=部分'));
    });

    test('RenPy parses and writes multiline triple-quoted strings', () async {
      final dir = Directory(root.path + '/game/tl/chinese');
      await dir.create(recursive: true);
      final file = File(dir.path + '/multiline.rpy');
      await file.writeAsString(
        'translate chinese strings:\n'
        '    old """A long\n'
        'notice"""\n'
        '    new """A long\n'
        'notice""" # preserve comment\n',
      );
      final adapter = RenpyAdapter();
      final entries = await adapter.extract(root.path);
      expect(entries.single.source, 'A long\nnotice');
      await adapter.apply(root.path, [
        entries.single.copyWith(target: '一段\n公告')
      ], createBackup: true);
      final result = await file.readAsString();
      expect(result, contains('new """一段\n公告""" # preserve comment'));
    });
  });
}

import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/engines/renpy/renpy_adapter.dart';

void main() {
  group('RenpyAdapter', () {
    late Directory temp;
    setUp(() async => temp = await Directory.systemTemp.createTemp('renpy_adapter_'));
    tearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    test('detects APK extraction layouts with tl at the workspace root', () async {
      final script = File('${temp.path}/tl/english/script.rpy');
      await script.parent.create(recursive: true);
      await script.writeAsString('''
translate english strings:
    old "Continue"
    new "继续"
''');
      final adapter = RenpyAdapter();
      expect(await adapter.detect(temp.path), isTrue);
      final entries = await adapter.extract(temp.path);
      expect(entries, hasLength(1));
      expect(entries.single.source, 'Continue');
      expect(entries.single.file, 'tl/english/script.rpy');
    });

    test('applies multiple translations bottom-up when earlier blocks shrink', () async {
      final script = File('${temp.path}/game/tl/english/script.rpy');
      await script.parent.create(recursive: true);
      await script.writeAsString('''
translate english strings:
    old "First"
    new """First
line two
line three"""
    old "Second"
    new "Second"
''');
      final adapter = RenpyAdapter();
      final entries = await adapter.extract(temp.path);
      expect(entries, hasLength(2));
      final translated = [
        entries[0].copyWith(target: '第一条'),
        entries[1].copyWith(target: '第二条'),
      ];
      await adapter.apply(temp.path, translated, createBackup: true);
      final result = await script.readAsString();
      expect(result, contains('new """第一条"""'));
      expect(result, contains('new "第二条"'));
      expect(result, isNot(contains('line two')));
      expect(await File('${script.path}.game-translator.bak').exists(), isTrue);
    });

    test('detects and extracts translation scripts nested under an unpacked RPA', () async {
      final script = File(temp.path + '/game/story_unpacked/tl/english/script.rpy');
      await script.parent.create(recursive: true);
      await script.writeAsString('''
translate english strings:
    old "Start"
    new "开始"
''');
      final adapter = RenpyAdapter();
      expect(await adapter.detect(temp.path), isTrue);
      final entries = await adapter.extract(temp.path);
      expect(entries, hasLength(1));
      expect(entries.single.source, 'Start');
      expect(entries.single.file, 'game/story_unpacked/tl/english/script.rpy');
    });
  });
}
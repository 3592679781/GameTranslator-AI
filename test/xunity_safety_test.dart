import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/core/models/entry.dart';
import 'package:game_translator_ai/engines/xunity/xunity_adapter.dart';

void main() {
  group('XUnity safe write-back', () {
    late Directory root;
    setUp(() async { root = await Directory.systemTemp.createTemp('xunity_safe_'); });
    tearDown(() async { if (await root.exists()) await root.delete(recursive: true); });

    test('rejects stale source before backup or modification', () async {
      final dir = Directory('${root.path}/BepInEx/Translation/zh/Text');
      await dir.create(recursive: true);
      final file = File('${dir.path}/cache.txt');
      await file.writeAsString('Hello=Hello\n');
      final entry = TranslationEntry(id: '1', file: 'BepInEx/Translation/zh/Text/cache.txt', locator: 'line:1', source: 'Hello', target: '你好');
      await file.writeAsString('Changed=Hello\n');
      final before = await file.readAsString();
      await expectLater(XUnityAdapter().apply(root.path, [entry], createBackup: true), throwsA(isA<FormatException>()));
      expect(await file.readAsString(), before);
      expect(await File('${file.path}.game-translator.bak').exists(), isFalse);
    });

    test('preserves CRLF and verifies source key when writing', () async {
      final dir = Directory('${root.path}/BepInEx/Translation/zh/Text');
      await dir.create(recursive: true);
      final file = File('${dir.path}/cache.txt');
      await file.writeAsString('Hello=Hello\r\nSecond=Second\r\n');
      final entries = [
        TranslationEntry(id: '1', file: 'BepInEx/Translation/zh/Text/cache.txt', locator: 'line:1', source: 'Hello', target: '你好'),
      ];
      await XUnityAdapter().apply(root.path, entries, createBackup: true);
      expect(await file.readAsString(), 'Hello=你好\r\nSecond=Second\r\n');
      expect(await File('${file.path}.game-translator.bak').readAsString(), 'Hello=Hello\r\nSecond=Second\r\n');
    });

    test('preflights all files before writing the first file', () async {
      final dir = Directory('${root.path}/BepInEx/Translation/zh/Text');
      await dir.create(recursive: true);
      final first = File('${dir.path}/a.txt');
      final second = File('${dir.path}/b.txt');
      await first.writeAsString('First=First\n');
      await second.writeAsString('Second=Second\n');
      final entries = [
        TranslationEntry(id: '1', file: 'BepInEx/Translation/zh/Text/a.txt', locator: 'line:1', source: 'First', target: '第一'),
        TranslationEntry(id: '2', file: 'BepInEx/Translation/zh/Text/b.txt', locator: 'line:1', source: 'Stale', target: '第二'),
      ];
      final before = await first.readAsString();
      await expectLater(XUnityAdapter().apply(root.path, entries, createBackup: true), throwsA(isA<FormatException>()));
      expect(await first.readAsString(), before);
      expect(await File('${first.path}.game-translator.bak').exists(), isFalse);
      expect(await File('${first.path}.game-translator.tmp').exists(), isFalse);
    });
  });
}
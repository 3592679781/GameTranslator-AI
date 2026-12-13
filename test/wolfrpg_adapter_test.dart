import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/engines/wolfrpg/wolf_rpg_adapter.dart';

void main() {
  group('WOLF RPG loose text adapter', () {
    late Directory root;
    late Directory data;
    late Directory basic;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('gta_wolf_');
      data = Directory('${root.path}/Data');
      basic = Directory('${data.path}/BasicData');
      await basic.create(recursive: true);
      await File('${basic.path}/Game.dat').writeAsBytes([0x00, 0x01, 0x02]);
    });

    tearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });


    test('detects packed WOLF archive marker and refuses unsafe extraction', () async {
      final marker = File('${root.path}/.game-translator/wolf-archives.txt');
      await marker.parent.create(recursive: true);
      await marker.writeAsString('Data.wolf\n');
      final adapter = WolfRpgAdapter();

      expect(await adapter.detect(root.path), isTrue);
      await expectLater(
        adapter.extract(root.path),
        throwsA(isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('.wolf'),
        )),
      );
    });

    test('detects WOLF RPG from BasicData marker and extracts UTF-8 loose text', () async {
      final script = File('${data.path}/Story.txt');
      await script.writeAsString('第一句\r\n# developer note\r\n第二句\r\n');
      final adapter = WolfRpgAdapter();

      expect(await adapter.detect(root.path), isTrue);
      final entries = await adapter.extract(root.path);
      expect(entries.map((entry) => entry.source), ['第一句', '第二句']);
      expect(entries.first.locator, 'line:1');
      expect(entries.first.file, 'Data/Story.txt');
    });

    test('writes translated lines with backup and preserves CRLF', () async {
      final script = File('${data.path}/Story.txt');
      await script.writeAsString('原文一\r\n原文二\r\n');
      final adapter = WolfRpgAdapter();
      final entries = await adapter.extract(root.path);

      await adapter.apply(root.path, [
        entries.first.copyWith(target: 'Translated one'),
        entries.last.copyWith(target: 'Translated two'),
      ], createBackup: true);

      expect(await script.readAsString(), 'Translated one\r\nTranslated two\r\n');
      expect(await File('${script.path}.game-translator.bak').readAsString(), '原文一\r\n原文二\r\n');
    });

    test('rejects stale source text instead of overwriting', () async {
      final script = File('${data.path}/Story.txt');
      await script.writeAsString('原文\n');
      final adapter = WolfRpgAdapter();
      final entry = (await adapter.extract(root.path)).single;
      await script.writeAsString('用户已修改\n');

      await expectLater(
        adapter.apply(root.path, [entry.copyWith(target: 'translation')], createBackup: true),
        throwsA(isA<FormatException>()),
      );
      expect(await script.readAsString(), '用户已修改\n');
    });


    test('preserves UTF-8 BOM when writing translated text', () async {
      final script = File('${data.path}/Bom.txt');
      await script.writeAsBytes([0xEF, 0xBB, 0xBF, ...utf8.encode('原文\n')]);
      final adapter = WolfRpgAdapter();
      final entry = (await adapter.extract(root.path)).single;

      await adapter.apply(root.path, [entry.copyWith(target: 'translated')], createBackup: true);
      final bytes = await script.readAsBytes();
      expect(bytes.take(3).toList(), [0xEF, 0xBB, 0xBF]);
      expect(utf8.decode(bytes.skip(3).toList()), 'translated\n');
    });


    test('reports native WOLF binary files instead of returning an empty success', () async {
      await File('${basic.path}/SysDatabase.dat').writeAsBytes([0x57, 0x4F, 0x4C, 0x46]);
      final adapter = WolfRpgAdapter();

      await expectLater(
        adapter.extract(root.path),
        throwsA(isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('.dat/.mps'),
        )),
      );
    });

    test('does not extract binary or Shift-JIS text as garbled UTF-8', () async {
      final binary = File('${data.path}/Legacy.txt');
      await binary.writeAsBytes([0x82, 0xA0, 0x82, 0xA2]);
      await File('${data.path}/Readable.txt').writeAsString('valid UTF-8 line');
      final adapter = WolfRpgAdapter();

      final entries = await adapter.extract(root.path);
      expect(entries.map((entry) => entry.source), ['valid UTF-8 line']);
    });
  });
}

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:charset/charset.dart';
import 'package:dart_lz4/dart_lz4.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/core/models/entry.dart';
import 'package:game_translator_ai/engines/wolfrpg/wolf_rpg_adapter.dart';
import 'package:game_translator_ai/engines/wolfrpg/wolf_writeback_gate.dart';


void _u1(List<int> out, int value) => out.add(value & 0xff);

void _u4(List<int> out, int value) {
  out
    ..add(value & 0xff)
    ..add((value >> 8) & 0xff)
    ..add((value >> 16) & 0xff)
    ..add((value >> 24) & 0xff);
}

void _tstr(List<int> out, String value) {
  final bytes = utf8.encode(value);
  _u4(out, bytes.length + 1);
  out
    ..addAll(bytes)
    ..add(0);
}

List<int> _commonEventFixture(List<String> messages, {bool includeRouteExtension = false}) {
  final out = <int>[];
  out.addAll(const [0, 0x57, 0, 0, 0x4f, 0x4c, 0x55, 0x46, 0x43, 0, 3]);
  _u4(out, 1);
  _u1(out, 0x8e);
  _u4(out, 7);
  _u1(out, 0);
  _u4(out, 0);
  _u4(out, 0);
  _u1(out, 0);
  _u1(out, 0);
  _tstr(out, 'Opening');
  _u4(out, messages.length);
  for (final message in messages) {
    _u1(out, 1);
    _u4(out, 101);
    _u1(out, 0);
    _u1(out, 1);
    _tstr(out, message);
    _u1(out, 0);
    if (includeRouteExtension) _u1(out, 0);
  }
  out.addAll(const [1, 0, 0, 0, 0]);
  _tstr(out, 'memo');
  _u1(out, 0x8f);
  _u4(out, 0);
  _u4(out, 0);
  _u4(out, 0);
  _u4(out, 0);
  _u4(out, 0);
  _u1(out, 0x90);
  _u4(out, 0);
  for (var i = 0; i < 100; i++) {
    _tstr(out, '');
  }
  _u1(out, 0x91);
  out.addAll(const [1, 0, 0, 0, 0]);
  _u1(out, 0x92);
  _tstr(out, '');
  _u4(out, 0);
  _u1(out, 0x92);
  _u1(out, 0x8f);
  return out;
}

List<int> _compressedCommonEventFixture(List<String> messages) {
  // Real 3.5 layout: 10-byte magic + version byte (11 total), then u32
  // decoded size, u32 encoded size, and the LZ4 block covering the rest.
  final original = _commonEventFixture(messages, includeRouteExtension: true);
  // Mark the version byte as 0x93 (WOLF 3.5 LZ4 container) so the parser
  // recognises the compressed layout.
  original[10] = 0x93;
  final tail = original.sublist(11);
  final compressed = lz4Compress(Uint8List.fromList(tail));
  final out = <int>[...original.sublist(0, 11)];
  _u4(out, tail.length);
  _u4(out, compressed.length);
  out.addAll(compressed);
  return out;
}

List<int> _databaseProjectFixture() {
  final out = <int>[];
  _u4(out, 1);
  _tstr(out, 'Items');
  _u4(out, 1);
  _tstr(out, 'Name');
  _u4(out, 1);
  _tstr(out, 'Potion');
  _tstr(out, '');
  _u4(out, 1);
  _u1(out, 0);
  _u4(out, 0); // string table
  _u4(out, 0); // nested special strings
  _u4(out, 0); // nested special values
  _u4(out, 0); // defaults
  return out;
}

List<int> _databaseDataFixture() {
  final out = <int>[
    0x00, 0x57, 0x00, 0x00, 0x4f, 0x4c,
    0x55, 0x46, 0x4d, 0x00, 0xc2,
  ];
  _u4(out, 1);
  _u4(out, 0xfffffffe);
  _u4(out, 0);
  _u4(out, 1);
  _u4(out, 2000);
  _u4(out, 1);
  _tstr(out, 'Potion');
  _u1(out, 0xc2);
  return out;
}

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


    test('detects packed WOLF archive marker and refuses extraction before unpack', () async {
      // A pure .wolf project has only the archive + marker: no BasicData
      // tree has been produced yet, so extraction must stop and explain that
      // the archive has to be unpacked first.
      await root.delete(recursive: true);
      await root.create(recursive: true);
      final marker = File('${root.path}/.game-translator/wolf-archives.txt');
      await marker.parent.create(recursive: true);
      await marker.writeAsString('Data.wolf\n');
      await File('${root.path}/Data.wolf').writeAsBytes([0x44, 0x58, 0x08, 0x00]);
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

    test('proceeds with extraction once the .wolf archive was unpacked', () async {
      // After the native unpacker expands Data.wolf there is a loose Data/
      // tree next to the marker; extraction must go through it normally.
      final marker = File('${root.path}/.game-translator/wolf-archives.txt');
      await marker.parent.create(recursive: true);
      await marker.writeAsString('Data.wolf\n');
      final script = File('${data.path}/Story.txt');
      await script.writeAsString('第一句\r\n第二句\r\n');
      final adapter = WolfRpgAdapter();

      expect(await adapter.detect(root.path), isTrue);
      final entries = await adapter.extract(root.path);
      expect(entries.map((entry) => entry.source), ['第一句', '第二句']);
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

    test('extracts legacy CommonEvent message strings into translation entries', () async {
      final commonEvent = File('${basic.path}/CommonEvent.dat');
      await commonEvent.writeAsBytes(_commonEventFixture(['Hello', 'World']));
      final adapter = WolfRpgAdapter();

      final entries = await adapter.extract(root.path);
      final eventEntries = entries.where((entry) => entry.file.endsWith('CommonEvent.dat')).toList();
      expect(eventEntries.map((entry) => entry.source), ['Hello', 'World']);
      expect(eventEntries.map((entry) => entry.locator), [
        'event:7/command:0/string:0',
        'event:7/command:1/string:0',
      ]);
    });

    test('extracts and writes back WOLF 3.5+ LZ4 CommonEvent text with backup', () async {
      final commonEvent = File('${basic.path}/CommonEvent.dat');
      final original = _compressedCommonEventFixture(['Compressed hello']);
      await commonEvent.writeAsBytes(original);
      final adapter = WolfRpgAdapter();

      final entries = await adapter.extract(root.path);
      final eventEntry = entries.singleWhere((entry) => entry.file.endsWith('CommonEvent.dat'));
      expect(eventEntry.source, 'Compressed hello');

      await adapter.apply(
        root.path,
        [eventEntry.copyWith(target: '压缩译文')],
        createBackup: true,
      );

      expect(
        await File('${commonEvent.path}.game-translator.bak').readAsBytes(),
        original,
      );
      final after = await adapter.extract(root.path);
      final updated = after.singleWhere((entry) => entry.file.endsWith('CommonEvent.dat'));
      expect(updated.source, '压缩译文');
      final rebuilt = await commonEvent.readAsBytes();
      expect(rebuilt.sublist(0, 11), original.sublist(0, 11));
      expect(rebuilt.length, isNot(original.length));
    });

    test('refuses stale source text in compressed WOLF CommonEvent', () async {
      final commonEvent = File('${basic.path}/CommonEvent.dat');
      final original = _compressedCommonEventFixture(['Compressed hello']);
      await commonEvent.writeAsBytes(original);
      final adapter = WolfRpgAdapter();
      final entries = await adapter.extract(root.path);
      final eventEntry = entries.singleWhere((entry) => entry.file.endsWith('CommonEvent.dat'));
      await expectLater(
        adapter.apply(
          root.path,
          [eventEntry.copyWith(target: 'x')].map((e) => e.source == eventEntry.source
              ? TranslationEntry(
                  id: e.id, file: e.file, locator: e.locator,
                  source: 'stale', target: e.target)
              : e).toList(),
          createBackup: true,
        ),
        throwsA(isA<FormatException>()),
      );
      expect(await commonEvent.readAsBytes(), original);
    });

    test('writes CommonEvent strings with backup, length updates and re-parse verification', () async {
      final commonEvent = File('${basic.path}/CommonEvent.dat');
      final original = _commonEventFixture(['Hello', 'World']);
      await commonEvent.writeAsBytes(original);
      final adapter = WolfRpgAdapter();
      final entries = await adapter.extract(root.path);
      final eventEntries = entries.where((entry) => entry.file.endsWith('CommonEvent.dat')).toList();

      await adapter.apply(root.path, [
        eventEntries[0].copyWith(target: '你好，世界！'),
        eventEntries[1].copyWith(target: '短'),
      ], createBackup: true);

      final reparsed = await adapter.extract(root.path);
      final translated = reparsed.where((entry) => entry.file.endsWith('CommonEvent.dat'));
      expect(translated.map((entry) => entry.source), ['你好，世界！', '短']);
      expect(await File('${commonEvent.path}.game-translator.bak').readAsBytes(), original);
    });

    test('refuses stale CommonEvent source text', () async {
      final commonEvent = File('${basic.path}/CommonEvent.dat');
      await commonEvent.writeAsBytes(_commonEventFixture(['Original']));
      final adapter = WolfRpgAdapter();
      final entry = (await adapter.extract(root.path)).single;
      await commonEvent.writeAsBytes(_commonEventFixture(['Changed']));

      await expectLater(
        adapter.apply(root.path, [entry.copyWith(target: '译文')], createBackup: true),
        throwsA(isA<FormatException>()),
      );
      expect((await adapter.extract(root.path)).single.source, 'Changed');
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


    test('connects paired WOLF database project and data parsers to extraction as read-only', () async {
      await File('${basic.path}/ItemDatabase.project').writeAsBytes(_databaseProjectFixture());
      final database = File('${basic.path}/ItemDatabase.dat');
      await database.writeAsBytes(_databaseDataFixture());
      final adapter = WolfRpgAdapter();

      final entries = await adapter.extract(root.path);
      final item = entries.singleWhere((entry) => entry.file.endsWith('ItemDatabase.dat'));
      expect(item.source, 'Potion');
      expect(item.locator, 'database:type:0/record:0/string:0');
      expect(item.context, contains('read-only'));
      await expectLater(
        adapter.apply(root.path, [item.copyWith(target: '药水')], createBackup: true),
        throwsA(isA<WolfWritebackBlocked>().having(
          (error) => error.message,
          'message',
          contains('database_writeback'),
        )),
      );
      expect(await database.readAsBytes(), _databaseDataFixture());
      expect(await File('${database.path}.game-translator.bak').exists(), isFalse);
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

    test('extracts Shift-JIS loose text and skips undecodable binary', () async {
      // 0x82 0xA0 = あ, 0x82 0xA2 = い in CP932.
      final sjis = File('${data.path}/Legacy.txt');
      await sjis.writeAsBytes([0x82, 0xA0, 0x82, 0xA2]);
      final garbage = File('${data.path}/Binary.txt');
      await garbage.writeAsBytes([0xFF, 0xFE, 0x00, 0x01]);
      await File('${data.path}/Readable.txt').writeAsString('valid UTF-8 line');
      final adapter = WolfRpgAdapter();

      final entries = await adapter.extract(root.path);
      final sources = entries.map((entry) => entry.source).toSet();
      expect(sources, contains('あい'));
      expect(sources, contains('valid UTF-8 line'));
      expect(sources.any((source) => source.contains('\uFFFD')), isFalse);
    });

    test('writes back Shift-JIS loose text preserving encoding', () async {
      final sjis = File('${data.path}/Legacy.txt');
      await sjis.writeAsBytes([0x82, 0xA0, 0x82, 0xA2]);
      final adapter = WolfRpgAdapter();
      final entries = await adapter.extract(root.path);
      final target = entries.singleWhere((entry) => entry.file.endsWith('Legacy.txt'));
      expect(target.source, 'あい');
      await adapter.apply(
        root.path,
        [target.copyWith(target: 'こんにちは')],
        createBackup: true,
      );
      final after = await adapter.extract(root.path);
      expect(
        after.singleWhere((entry) => entry.file.endsWith('Legacy.txt')).source,
        'こんにちは',
      );
      // The file must remain Shift-JIS, not UTF-8.
      final raw = await sjis.readAsBytes();
      expect(raw, shiftJis.encode('こんにちは'));
    });
  });
}

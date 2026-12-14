import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/core/models/entry.dart';
import 'package:game_translator_ai/engines/xunity/xunity_adapter.dart';

void main() {
  group('XUnity adapter', () {
    late Directory root;
    setUp(() async { root = await Directory.systemTemp.createTemp('xunity_adapter_'); });
    tearDown(() async { if (await root.exists()) await root.delete(recursive: true); });

    test('detects Unity marker without claiming cache exists', () async {
      await File('${root.path}/UnityCrashHandler64.exe').writeAsBytes([1, 2, 3]);
      final adapter = XUnityAdapter();
      expect(await adapter.detect(root.path), isTrue);
      expect(await adapter.extract(root.path), isEmpty);
    });

    test('extracts BepInEx and IPA layouts with escaped equals', () async {
      final a = Directory('${root.path}/BepInEx/Translation/zh/Text');
      final b = Directory('${root.path}/Plugins/Translation/zh/Text');
      await a.create(recursive: true);
      await b.create(recursive: true);
      await File('${root.path}/BepInEx/Translation/zh/Text/cache.txt').writeAsString('Hello=你好\r\nA\\=B=译文\r\n');
      await File('${root.path}/Plugins/Translation/zh/Text/ipa.txt').writeAsString('Welcome=欢迎\n');
      final entries = await XUnityAdapter().extract(root.path);
      expect(entries.map((e) => e.source), containsAll(['Hello', 'A=B', 'Welcome']));
    });

    test('decodes escaped sequences without changing literal backslash text', () async {
      final dir = Directory('${root.path}/BepInEx/Translation/zh/Text');
      await dir.create(recursive: true);
      final file = File('${dir.path}/escape.txt');
      await file.writeAsString(r'Literal\\n=Value\\n' + '\\n' +
          r'Escaped\=Key=Value\=Part' + '\\n' +
          r'Unknown\q=Keep\q' + '\\n');
      final entries = await XUnityAdapter().extract(root.path);
      expect(entries.map((e) => e.source), containsAll([
        r'Literal\n',
        r'Escaped\=Key',
        r'Unknown\q',
      ]));
      expect(entries.map((e) => e.context), everyElement('XUnity translation cache'));
    });

    test('reads a custom cache directory from AutoTranslatorConfig.ini', () async {
      final config = File('${root.path}/BepInEx/config/AutoTranslatorConfig.ini');
      await config.parent.create(recursive: true);
      await config.writeAsString(r'''[General]
Language=zh
[Files]
Directory=CustomCache\{Lang}\Text
''');
      final cache = Directory('${root.path}/CustomCache/zh/Text');
      await cache.create(recursive: true);
      await File('${cache.path}/custom.txt').writeAsString('Custom=自定义缓存\\n');

      final adapter = XUnityAdapter();
      expect(await adapter.detect(root.path), isTrue);
      final entries = await adapter.extract(root.path);
      expect(entries.map((entry) => entry.source), contains('Custom'));
    });

    test('extracts and safely writes translations inside XUnity ZIP packages', () async {
      final dir = Directory('${root.path}/BepInEx/Translation/zh/Text');
      await dir.create(recursive: true);
      final archive = Archive()
        ..add(ArchiveFile.string('Text/zip-cache.txt', 'ZipHello=Hello\\r\\nZipSecond=Second\\r\\n'))
        ..add(ArchiveFile.string('readme.txt', 'Keep=Original\\n'));
      final zipFile = File('${dir.path}/package.zip');
      await zipFile.writeAsBytes(ZipEncoder().encodeBytes(archive));

      final adapter = XUnityAdapter();
      final entries = await adapter.extract(root.path);
      final hello = entries.singleWhere((entry) => entry.source == 'ZipHello');
      expect(hello.context, 'XUnity ZIP translation package');
      expect(hello.locator, 'zip:Text/zip-cache.txt|line:1');

      final translated = TranslationEntry(
        id: hello.id,
        file: hello.file,
        locator: hello.locator,
        source: hello.source,
        target: '压缩包你好',
      );
      await adapter.apply(root.path, [translated], createBackup: true);

      final backup = File(zipFile.path + '.game-translator.bak');
      expect(await backup.exists(), isTrue);
      final updated = ZipDecoder().decodeBytes(await zipFile.readAsBytes(), verify: true, throwOnError: true);
      final textFile = updated.files.singleWhere((entry) => entry.name == 'Text/zip-cache.txt');
      expect(utf8.decode(textFile.content as List<int>), 'ZipHello=压缩包你好\\r\\nZipSecond=Second\\r\\n');
      final readme = updated.files.singleWhere((entry) => entry.name == 'readme.txt');
      expect(utf8.decode(readme.content as List<int>), 'Keep=Original\\n');
    });

    test('write-back preserves CRLF and creates backup', () async {
      final dir = Directory('${root.path}/BepInEx/Translation/zh/Text');
      await dir.create(recursive: true);
      final file = File('${root.path}/BepInEx/Translation/zh/Text/cache.txt');
      const original = 'Hello=Hello\r\nSecond=Second\r\n';
      await file.writeAsString(original);
      final entry = TranslationEntry(id: 'one', file: 'BepInEx/Translation/zh/Text/cache.txt', locator: 'line:1', source: 'Hello', target: '你好');
      await XUnityAdapter().apply(root.path, [entry], createBackup: true);
      expect(await file.readAsString(), 'Hello=你好\r\nSecond=Second\r\n');
      expect(await File(file.path + '.game-translator.bak').readAsString(), original);
    });

    test('rejects stale source before backup or replacement', () async {
      final dir = Directory('${root.path}/BepInEx/Translation/zh/Text');
      await dir.create(recursive: true);
      final file = File('${root.path}/BepInEx/Translation/zh/Text/cache.txt');
      await file.writeAsString('Changed=Hello\n');
      final entry = TranslationEntry(id: 'one', file: 'BepInEx/Translation/zh/Text/cache.txt', locator: 'line:1', source: 'Hello', target: '你好');
      await expectLater(XUnityAdapter().apply(root.path, [entry], createBackup: true), throwsA(isA<FormatException>()));
      expect(await file.readAsString(), 'Changed=Hello\n');
      expect(await File(file.path + '.game-translator.bak').exists(), isFalse);
    });

    test('preflights every file before changing the first file', () async {
      final dir = Directory('${root.path}/BepInEx/Translation/zh/Text');
      await dir.create(recursive: true);
      final first = File('${root.path}/BepInEx/Translation/zh/Text/a.txt');
      final second = File('${root.path}/BepInEx/Translation/zh/Text/b.txt');
      await first.writeAsString('First=First\n');
      await second.writeAsString('Second=Changed\n');
      final entries = [
        TranslationEntry(id: '1', file: 'BepInEx/Translation/zh/Text/a.txt', locator: 'line:1', source: 'First', target: '第一'),
        TranslationEntry(id: '2', file: 'BepInEx/Translation/zh/Text/b.txt', locator: 'line:1', source: 'Second', target: '第二'),
      ];
      await expectLater(XUnityAdapter().apply(root.path, entries, createBackup: true), throwsA(isA<FormatException>()));
      expect(await first.readAsString(), 'First=First\n');
      expect(await File(first.path + '.game-translator.bak').exists(), isFalse);
    });
  });
}

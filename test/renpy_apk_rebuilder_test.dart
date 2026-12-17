import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/engines/renpy/elf_16kb_alignment_checker.dart';
import 'package:game_translator_ai/engines/renpy/renpy_apk_rebuilder.dart';

Uint8List fakeElf64(int alignment) {
  final bytes = Uint8List(120);
  bytes.setRange(0, 4, [0x7f, 0x45, 0x4c, 0x46]);
  bytes[4] = 2;
  bytes[5] = 1;
  final data = ByteData.sublistView(bytes);
  data.setUint64(32, 64, Endian.little);
  data.setUint16(54, 56, Endian.little);
  data.setUint16(56, 1, Endian.little);
  data.setUint32(64, 1, Endian.little);
  data.setUint64(72, 0, Endian.little);
  data.setUint64(80, 0, Endian.little);
  data.setUint64(112, alignment, Endian.little);
  return bytes;
}

void main() {
  group('Elf16KbAlignmentChecker', () {
    test('accepts a PT_LOAD segment aligned to 16 KB', () {
      final report = Elf16KbAlignmentChecker().inspect(fakeElf64(16384));
      expect(report.isElf, isTrue);
      expect(report.compatible16Kb, isTrue);
    });

    test('flags a PT_LOAD segment aligned to only 4 KB', () {
      final report = Elf16KbAlignmentChecker().inspect(fakeElf64(4096));
      expect(report.isElf, isTrue);
      expect(report.compatible16Kb, isFalse);
    });

    test('rejects a malformed ELF header safely', () {
      final report = Elf16KbAlignmentChecker().inspect([1, 2, 3]);
      expect(report.isElf, isFalse);
      expect(report.compatible16Kb, isFalse);
    });
  });

  group('RenpyApkRebuilder', () {
    late Directory temp;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('renpy_rebuild_');
    });

    tearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    test('keeps original APK entries, removes signature metadata and adds translations', () async {
      final sourceArchive = Archive()
        ..add(ArchiveFile.string('AndroidManifest.xml', 'manifest'))
        ..add(ArchiveFile.string('classes.dex', 'dex-binary-placeholder'))
        ..add(ArchiveFile.string('assets/x-game/game/script.rpyc', 'compiled-script'))
        // Existing translation files must be replaced, not duplicated.
        ..add(ArchiveFile.string('assets/x-game/game/tl/chinese/script.rpy', 'stale translation'))
        ..add(ArchiveFile.string('assets/x-game/game/tl/chinese/script.rpyc', 'stale compiled translation'))
        ..add(ArchiveFile.string('assets/x-game/game/zzzz_game_translator_language.rpyc', 'stale language bootstrap'))
        ..add(ArchiveFile('lib/arm64-v8a/libsample.so', fakeElf64(4096).length, fakeElf64(4096)))
        ..add(ArchiveFile.string('META-INF/MANIFEST.MF', 'old manifest'))
        ..add(ArchiveFile.string('META-INF/CERT.SF', 'old signature file'))
        ..add(ArchiveFile.string('META-INF/CERT.RSA', 'old certificate'));
      final sourceApk = File('${temp.path}/source.apk');
      final originalBytes = ZipEncoder().encodeBytes(sourceArchive);
      await sourceApk.writeAsBytes(originalBytes);

      final workspace = Directory('${temp.path}/workspace');
      final translationDir = Directory('${workspace.path}/game/tl/chinese');
      await translationDir.create(recursive: true);
      await File('${translationDir.path}/script.rpy').writeAsString(
        'translate chinese strings:\n    old "Hello"\n    new "你好"\n',
      );
      final outputApk = File('${temp.path}/out/translated-unsigned.apk');

      final result = await RenpyApkRebuilder().rebuild(
        sourceApk: sourceApk,
        workspace: workspace,
        assetRoot: 'assets/x-game/',
        outputApk: outputApk,
      );

      expect(result.translationsAdded, 1);
      expect(result.languageBootstrapAdded, isTrue);
      expect(result.signaturesRemoved, 3);
      expect(result.compiledTranslationsRemoved, 1);
      expect(result.installable, isFalse);
      expect(result.nativeLibraryCount, 1);
      expect(result.nativeLibrary16KbCompatible, isFalse);
      expect(await sourceApk.readAsBytes(), originalBytes);

      final rebuilt = ZipDecoder().decodeBytes(await outputApk.readAsBytes());
      expect(rebuilt.find('AndroidManifest.xml')?.content, 'manifest'.codeUnits);
      expect(rebuilt.find('classes.dex')?.content, 'dex-binary-placeholder'.codeUnits);
      expect(rebuilt.find('assets/x-game/game/script.rpyc')?.content, 'compiled-script'.codeUnits);
      expect(rebuilt.find('assets/x-game/game/tl/chinese/script.rpyc'), isNull);
      expect(rebuilt.find('assets/x-game/game/zzzz_game_translator_language.rpyc'), isNull);
      expect(
        utf8.decode(rebuilt.find('assets/x-game/game/zzzz_game_translator_language.rpy')!.content as List<int>),
        contains('init 999 python:'),
      );
      expect(
        utf8.decode(rebuilt.find('assets/x-game/game/zzzz_game_translator_language.rpy')!.content as List<int>),
        contains('config.language = "chinese"'),
      );
      final translationEntries = rebuilt.files
          .where((entry) => entry.name == 'assets/x-game/game/tl/chinese/script.rpy')
          .toList();
      expect(translationEntries, hasLength(1));
      expect(utf8.decode(translationEntries.single.content as List<int>), contains('你好'));
      expect(utf8.decode(translationEntries.single.content as List<int>), isNot(contains('stale translation')));
      expect(rebuilt.find('META-INF/MANIFEST.MF'), isNull);
      expect(rebuilt.find('META-INF/CERT.SF'), isNull);
      expect(rebuilt.find('META-INF/CERT.RSA'), isNull);
    });

    test('refuses to rebuild when there are no translation scripts', () async {
      final sourceApk = File('${temp.path}/source.apk');
      await sourceApk.writeAsBytes(ZipEncoder().encodeBytes(
        Archive()..add(ArchiveFile.string('assets/game/game/script.rpyc', 'compiled')),
      ));
      final workspace = Directory('${temp.path}/workspace');
      await Directory('${workspace.path}/game').create(recursive: true);
      final outputApk = File('${temp.path}/out/unsigned.apk');
      await expectLater(
        RenpyApkRebuilder().rebuild(sourceApk: sourceApk, workspace: workspace, assetRoot: 'assets/game/', outputApk: outputApk),
        throwsA(isA<StateError>()),
      );
      expect(await outputApk.exists(), isFalse);
    });

    test('rejects unsupported asset roots before writing output', () async {
      final sourceApk = File('${temp.path}/source.apk');
      await sourceApk.writeAsBytes(ZipEncoder().encodeBytes(Archive()..add(ArchiveFile.string('classes.dex', 'dex'))));
      final workspace = Directory('${temp.path}/workspace');
      await workspace.create();
      final outputApk = File('${temp.path}/out/unsigned.apk');
      await expectLater(
        RenpyApkRebuilder().rebuild(sourceApk: sourceApk, workspace: workspace, assetRoot: '../assets/', outputApk: outputApk),
        throwsA(isA<FormatException>()),
      );
      expect(await outputApk.exists(), isFalse);
    });
  });
}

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

    test('overwrites compiled scripts with baked translations and removes signatures', () async {
      final originalScript = Uint8List.fromList(utf8.encode('ORIGINAL-ENGLISH-rpyc'));
      final bakedScript = Uint8List.fromList(utf8.encode('BAKED-CHINESE-rpyc'));
      final sourceArchive = Archive()
        ..add(ArchiveFile.string('AndroidManifest.xml', 'manifest'))
        ..add(ArchiveFile.string('classes.dex', 'dex-binary-placeholder'))
        ..add(ArchiveFile('assets/x-game/game/x-script.rpyc', originalScript.length, originalScript))
        ..add(ArchiveFile('assets/x-game/game/x-untouched.rpyc', 12, utf8.encode('SAME-BYTES!!')))
        ..add(ArchiveFile('lib/arm64-v8a/libsample.so', fakeElf64(4096).length, fakeElf64(4096)))
        ..add(ArchiveFile.string('META-INF/MANIFEST.MF', 'old manifest'))
        ..add(ArchiveFile.string('META-INF/CERT.SF', 'old signature file'))
        ..add(ArchiveFile.string('META-INF/CERT.RSA', 'old certificate'));
      final sourceApk = File('${temp.path}/source.apk');
      final originalBytes = ZipEncoder().encodeBytes(sourceArchive);
      await sourceApk.writeAsBytes(originalBytes);

      final workspace = Directory('${temp.path}/workspace');
      await Directory('${workspace.path}/game').create(recursive: true);
      // Baked translation (differs from APK original) -> must be overwritten.
      await File('${workspace.path}/game/x-script.rpyc').writeAsBytes(bakedScript);
      // Untouched script (identical bytes) -> must stay byte-identical.
      await File('${workspace.path}/game/x-untouched.rpyc').writeAsBytes(utf8.encode('SAME-BYTES!!'));
      final outputApk = File('${temp.path}/out/translated-unsigned.apk');

      final result = await RenpyApkRebuilder().rebuild(
        sourceApk: sourceApk,
        workspace: workspace,
        assetRoot: 'assets/x-game/',
        outputApk: outputApk,
      );

      expect(result.translationsAdded, 1);
      expect(result.languageBootstrapAdded, isFalse);
      expect(result.signaturesRemoved, 3);
      expect(result.installable, isFalse);
      expect(result.nativeLibraryCount, 1);
      expect(result.nativeLibrary16KbCompatible, isFalse);
      expect(await sourceApk.readAsBytes(), originalBytes);

      final rebuilt = ZipDecoder().decodeBytes(await outputApk.readAsBytes());
      expect(rebuilt.find('AndroidManifest.xml')?.content, 'manifest'.codeUnits);
      expect(rebuilt.find('classes.dex')?.content, 'dex-binary-placeholder'.codeUnits);
      // x- prefix path preserved; baked translation replaced the compiled script.
      expect(
        utf8.decode(rebuilt.find('assets/x-game/game/x-script.rpyc')!.content as List<int>),
        'BAKED-CHINESE-rpyc',
      );
      // Untouched script byte-identical.
      expect(
        utf8.decode(rebuilt.find('assets/x-game/game/x-untouched.rpyc')!.content as List<int>),
        'SAME-BYTES!!',
      );
      // No source .rpy or language bootstrap is added to the APK.
      expect(rebuilt.files.any((entry) => entry.name.endsWith('.rpy')), isFalse);
      expect(rebuilt.files.any((entry) => entry.name.contains('zzzz_game_translator')), isFalse);
      expect(rebuilt.find('META-INF/MANIFEST.MF'), isNull);
      expect(rebuilt.find('META-INF/CERT.SF'), isNull);
      expect(rebuilt.find('META-INF/CERT.RSA'), isNull);
    });

    test('refuses to rebuild when no compiled script was changed', () async {
      final script = Uint8List.fromList(utf8.encode('SAME'));
      final sourceArchive = Archive()
        ..add(ArchiveFile('assets/game/game/script.rpyc', script.length, script));
      final sourceApk = File('${temp.path}/source.apk');
      await sourceApk.writeAsBytes(ZipEncoder().encodeBytes(sourceArchive));
      final workspace = Directory('${temp.path}/workspace');
      await Directory('${workspace.path}/game').create(recursive: true);
      await File('${workspace.path}/game/script.rpyc').writeAsBytes(script);
      final outputApk = File('${temp.path}/out/unsigned.apk');
      await expectLater(
        RenpyApkRebuilder().rebuild(sourceApk: sourceApk, workspace: workspace, assetRoot: 'assets/game/', outputApk: outputApk),
        throwsA(isA<StateError>()),
      );
      expect(await outputApk.exists(), isFalse);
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

    test('replaces the Ren’Py default fonts with the bundled CJK fonts', () async {
      final sourceArchive = Archive()
        ..add(ArchiveFile.string('AndroidManifest.xml', 'manifest'))
        ..add(ArchiveFile('assets/x-game/x-script.rpyc', 4, utf8.encode('OLD!')))
        ..add(ArchiveFile('assets/x-renpy/x-common/x-DejaVuSans.ttf', 4, utf8.encode('LAT1')))
        ..add(ArchiveFile('assets/x-renpy/x-common/x-DejaVuSans-Bold.ttf', 4, utf8.encode('LATB')))
        ..add(ArchiveFile('assets/x-renpy/x-common/x-TwemojiCOLRv0.ttf', 4, utf8.encode('EMOJ')));
      final sourceApk = File('${temp.path}/source.apk');
      await sourceApk.writeAsBytes(ZipEncoder().encodeBytes(sourceArchive));
      final workspace = Directory('${temp.path}/workspace');
      await workspace.create(recursive: true);
      await File('${workspace.path}/x-script.rpyc').writeAsBytes(utf8.encode('NEW!'));
      final outputApk = File('${temp.path}/out/unsigned.apk');
      final cjkFont = utf8.encode('CJK-REGULAR-FONT-BYTES');
      final cjkBold = utf8.encode('CJK-BOLD-FONT-BYTES');

      final result = await RenpyApkRebuilder().rebuild(
        sourceApk: sourceApk,
        workspace: workspace,
        assetRoot: 'assets/x-game/',
        outputApk: outputApk,
        cjkFontBytes: cjkFont,
        cjkBoldFontBytes: cjkBold,
      );

      expect(result.cjkFontsReplaced, 2);
      final rebuilt = ZipDecoder().decodeBytes(await outputApk.readAsBytes());
      expect(
        utf8.decode(rebuilt.find('assets/x-renpy/x-common/x-DejaVuSans.ttf')!.content as List<int>),
        'CJK-REGULAR-FONT-BYTES',
      );
      expect(
        utf8.decode(rebuilt.find('assets/x-renpy/x-common/x-DejaVuSans-Bold.ttf')!.content as List<int>),
        'CJK-BOLD-FONT-BYTES',
      );
      // Other bundled fonts stay untouched.
      expect(
        utf8.decode(rebuilt.find('assets/x-renpy/x-common/x-TwemojiCOLRv0.ttf')!.content as List<int>),
        'EMOJ',
      );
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

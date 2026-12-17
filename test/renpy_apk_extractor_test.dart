import 'dart:io';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/engines/renpy/renpy_apk_extractor.dart';

void main() {
  group('RenpyApkExtractor', () {
    late Directory temp;
    setUp(() async => temp = await Directory.systemTemp.createTemp('renpy_extract_'));
    tearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    test('extracts only RenPy scripts and RPA archives from APK assets', () async {
      final archive = Archive()
        ..add(ArchiveFile.string('assets/x-game/game/tl/english.rpy', 'translate test strings:'))
        ..add(ArchiveFile.string('assets/x-game/game/script.rpyc', 'compiled'))
        ..add(ArchiveFile.string('assets/x-game/game/module.rpymc', 'compiled module'))
        ..add(ArchiveFile.string('assets/x-game/game/module.rpym', 'source module'))
        ..add(ArchiveFile.string('assets/x-game/game/data.rpa', 'archive'))
        ..add(ArchiveFile.string('assets/x-game/lib/arm64-v8a/librenpython.so', 'native'))
        ..add(ArchiveFile.string('classes.dex', 'dex'));
      final apk = File('${temp.path}/game.apk');
      await apk.writeAsBytes(ZipEncoder().encodeBytes(archive));
      final out = Directory('${temp.path}/out');

      final result = await RenpyApkExtractor().extractScripts(apk, out);
      expect(result.rpyCount, 1);
      expect(result.rpycCount, 1);
      expect(result.rpymcCount, 1);
      expect(result.rpymCount, 1);
      expect(result.rpaCount, 1);
      expect(result.files.length, 5);
      expect(await File('${out.path}/game/tl/english.rpy').readAsString(),
          'translate test strings:');
      expect(await File('${out.path}/game/module.rpymc').readAsString(), 'compiled module');
      expect(await File('${out.path}/game/module.rpym').readAsString(), 'source module');
      expect(await File('${out.path}/classes.dex').exists(), isFalse);
    });

    test('rejects corrupt ZIP and cleans partial output on failure', () async {
      final apk = File('${temp.path}/broken.apk');
      await apk.writeAsBytes([1, 2, 3, 4]);
      final out = Directory('${temp.path}/out');
      await expectLater(
        RenpyApkExtractor().extractScripts(apk, out),
        throwsA(isA<FormatException>()),
      );
      expect(await out.exists(), isTrue);
      expect(await out.list().isEmpty, isTrue);
    });

    test('rejects path traversal entries', () async {
      final archive = Archive()
        ..add(ArchiveFile.string('assets/game/../../outside.rpy', 'unsafe'))
        ..add(ArchiveFile.string('assets/game/game/script.rpy', 'safe'));
      final apk = File('${temp.path}/paths.apk');
      await apk.writeAsBytes(ZipEncoder().encodeBytes(archive));
      final out = Directory('${temp.path}/out');
      final result = await RenpyApkExtractor().extractScripts(apk, out);
      expect(result.rpyCount, 1);
      expect(await File('${temp.path}/outside.rpy').exists(), isFalse);
      expect(await File('${out.path}/game/script.rpy').readAsString(), 'safe');
    });
  });
}
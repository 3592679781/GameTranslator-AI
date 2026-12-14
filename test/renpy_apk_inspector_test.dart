import 'dart:io';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/engines/renpy/renpy_apk_inspector.dart';

void main() {
  group('RenPyApkInspector', () {
    late Directory temp;
    setUp(() async => temp = await Directory.systemTemp.createTemp('renpy_apk_'));
    tearDown(() async { if (await temp.exists()) await temp.delete(recursive: true); });

    test('recognizes current and legacy RenPy APK asset roots without extracting data', () async {
      final archive = Archive()
        ..add(ArchiveFile.string('assets/x-game/game/script.rpyc', 'compiled'))
        ..add(ArchiveFile.string('assets/x-game/game/archive.rpa', 'archive'))
        ..add(ArchiveFile.string('assets/x-game/game/tl/english.rpy', 'translate'));
      final apk = File('${temp.path}/game.apk');
      await apk.writeAsBytes(ZipEncoder().encodeBytes(archive));

      final result = await RenpyApkInspector().inspect(apk);
      expect(result.isRenpy, isTrue);
      expect(result.assetRoot, 'assets/x-game/');
      expect(result.rpyFiles, 1);
      expect(result.rpycFiles, 1);
      expect(result.rpaArchives, 1);
      expect(result.gameFiles, 3);
    });

    test('rejects non ZIP files and reports non-RenPy APK layouts', () async {
      final broken = File('${temp.path}/broken.apk');
      await broken.writeAsBytes([1, 2, 3, 4]);
      await expectLater(RenpyApkInspector().inspect(broken), throwsA(isA<FormatException>()));

      final archive = Archive()..add(ArchiveFile.string('classes.dex', 'dex'));
      final apk = File('${temp.path}/ordinary.apk');
      await apk.writeAsBytes(ZipEncoder().encodeBytes(archive));
      expect((await RenpyApkInspector().inspect(apk)).isRenpy, isFalse);
    });

    test('rejects path traversal entries and caps central directory scanning', () async {
      final archive = Archive()
        ..add(ArchiveFile.string('assets/game/../../outside.rpy', 'unsafe'))
        ..add(ArchiveFile.string('assets/game/script.rpy', 'safe'));
      final apk = File('${temp.path}/paths.apk');
      await apk.writeAsBytes(ZipEncoder().encodeBytes(archive));
      final result = await RenpyApkInspector().inspect(apk);
      expect(result.rpyFiles, 1);
      expect(result.samplePaths, ['assets/game/script.rpy']);
    });
  });
}

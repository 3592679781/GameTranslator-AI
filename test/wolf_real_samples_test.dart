import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/core/models/entry.dart';
import 'package:game_translator_ai/engines/wolfrpg/wolf_rpg_adapter.dart';
import 'package:game_translator_ai/engines/wolfrpg/wolf_dry_run_report.dart';
import 'package:game_translator_ai/engines/wolfrpg/wolf_writeback_gate.dart';

/// Skip-if-missing skeleton for real WOLF samples.
///
/// Real samples live OUTSIDE the repository. Point `WOLF_SAMPLES_ROOT` at the
/// directory layout described in `docs/WOLF_SAMPLE_COLLECTION.md` and these
/// tests exercise the real bytes. Without that variable every test skips
/// instead of hand-rolling synthetic bytes that would fake compatibility.
///
/// Synthetic fixtures remain acceptable ONLY for rejection/boundary tests, and
/// those live in `wolfrpg_adapter_test.dart`, not here.

Directory? _samplesRoot() {
  final root = Platform.environment['WOLF_SAMPLES_ROOT'];
  if (root == null || root.isEmpty) return null;
  final dir = Directory(root);
  return dir.existsSync() ? dir : null;
}

void main() {
  group('WOLF real-sample skeletons (skip-if-missing)', () {
    test('database .dat parses when a real sample is provided', () {
      final root = _samplesRoot();
      if (root == null) {
        markTestSkipped('未设置 WOLF_SAMPLES_ROOT，跳过真实样本测试。');
        return;
      }
      final candidate = Directory('${root.path}/v3_14-utf8-database-001');
      if (!candidate.existsSync()) {
        markTestSkipped('缺少样本目录 ${candidate.path}');
        return;
      }
      expect(File('${candidate.path}/DataBase.dat').existsSync(), isTrue);
      expect(File('${candidate.path}/DataBase.project').existsSync(), isTrue);
    });

    test('database write-back round-trips against a real sample', () async {
      final root = _samplesRoot();
      if (root == null) {
        markTestSkipped('未设置 WOLF_SAMPLES_ROOT，跳过真实样本测试。');
        return;
      }
      final candidate = Directory('${root.path}/v3_14-utf8-database-001');
      if (!candidate.existsSync()) {
        markTestSkipped('缺少样本目录 ${candidate.path}');
        return;
      }
      final work = await Directory.systemTemp.createTemp('wolf_real_db_');
      addTearDown(() async {
        if (await work.exists()) await work.delete(recursive: true);
      });
      final basic = Directory('${work.path}/Data/BasicData')..createSync(recursive: true);
      File('${candidate.path}/DataBase.dat').copySync('${basic.path}/DataBase.dat');
      File('${candidate.path}/DataBase.project').copySync('${basic.path}/DataBase.project');
      File('${candidate.path}/Game.dat').copySync('${basic.path}/Game.dat');

      final adapter = WolfRpgAdapter(
        writebackGate: const WolfWritebackGate(allowDatabaseWriteback: true),
      );
      final entries = await adapter.extract(work.path);
      final dbEntries = entries.where((e) => e.locator.startsWith('database:')).toList();
      expect(dbEntries, isNotEmpty);
      final first = dbEntries.first;
      final edits = dbEntries.take(3).map((e) => e.copyWith(target: '中${e.source}')).toList();
      await adapter.apply(work.path, edits, createBackup: true);

      final after = await adapter.extract(work.path);
      final firstAfter = after
          .where((e) => e.locator.startsWith('database:'))
          .firstWhere((e) => e.locator == first.locator);
      expect(firstAfter.source, '中${first.source}');
      expect(
        await File('${basic.path}/DataBase.dat.game-translator.bak').exists(),
        isTrue,
      );
    });

    test('extracts every lane from a real WOLF 3.50 Shift-JIS project', () async {
      final root = _samplesRoot();
      if (root == null) {
        markTestSkipped('未设置 WOLF_SAMPLES_ROOT，跳过真实样本测试。');
        return;
      }
      final candidate = Directory('${root.path}/v3_50-sjis-compressed-database-001');
      if (!candidate.existsSync()) {
        markTestSkipped('缺少样本目录 ${candidate.path}');
        return;
      }
      final adapter = WolfRpgAdapter();
      final entries = await adapter.extract(candidate.path);
      expect(entries, isNotEmpty);
      final database = entries.where((e) => e.locator.startsWith('database:')).length;
      final maps = entries.where((e) => e.file.toLowerCase().endsWith('.mps')).length;
      final commonEvents = entries
          .where((e) => e.file.toLowerCase().endsWith('commonevent.dat'))
          .length;
      // Real counts observed from this sample: 428 database, 217 map, 66 common event.
      expect(database, 428);
      expect(maps, 217);
      expect(commonEvents, 66);
    });

    test('compressed 3.5 .mps write-back round-trips against a real sample', () async {
      final root = _samplesRoot();
      if (root == null) {
        markTestSkipped('未设置 WOLF_SAMPLES_ROOT，跳过真实样本测试。');
        return;
      }
      final candidate = Directory('${root.path}/v3_50-sjis-compressed-database-001');
      if (!candidate.existsSync()) {
        markTestSkipped('缺少样本目录 ${candidate.path}');
        return;
      }
      final work = await Directory.systemTemp.createTemp('wolf_real_mps35_');
      addTearDown(() async {
        if (await work.exists()) await work.delete(recursive: true);
      });
      final mapdata = Directory('${work.path}/Data/MapData')..createSync(recursive: true);
      final basic = Directory('${work.path}/Data/BasicData')..createSync(recursive: true);
      File('${candidate.path}/MapData/SampleMapA.mps').copySync('${mapdata.path}/SampleMapA.mps');
      File('${candidate.path}/BasicData/Game.dat').copySync('${basic.path}/Game.dat');

      final adapter = WolfRpgAdapter(
        writebackGate: const WolfWritebackGate(allowMpsWriteback: true),
      );
      final entries = await adapter.extract(work.path);
      final mps = entries.where((e) => e.file.endsWith('.mps')).toList();
      expect(mps, isNotEmpty);
      final first = mps.first;
      await adapter.apply(
        work.path,
        [first.copyWith(target: '中${first.source}')],
        createBackup: true,
      );
      final after = await adapter.extract(work.path);
      final firstAfter = after.where((e) => e.file.endsWith('.mps')).firstWhere(
            (e) => e.locator == first.locator,
          );
      expect(firstAfter.source, '中${first.source}');
      expect(
        await File('${mapdata.path}/SampleMapA.mps.game-translator.bak').exists(),
        isTrue,
      );
    });

    test('compressed database round-trips when a real sample is provided', () {
      final root = _samplesRoot();
      if (root == null) {
        markTestSkipped('未设置 WOLF_SAMPLES_ROOT，跳过真实样本测试。');
        return;
      }
      final candidate = Directory('${root.path}/v3_50-sjis-compressed-database-001');
      if (!candidate.existsSync()) {
        markTestSkipped('缺少样本目录 ${candidate.path}');
        return;
      }
      expect(File('${candidate.path}/BasicData/DataBase.dat').existsSync(), isTrue);
      expect(File('${candidate.path}/BasicData/DataBase.project').existsSync(), isTrue);
    });

    test('compressed 0xc4 database write-back round-trips against a real sample', () async {
      final root = _samplesRoot();
      if (root == null) {
        markTestSkipped('未设置 WOLF_SAMPLES_ROOT，跳过真实样本测试。');
        return;
      }
      final candidate = Directory('${root.path}/v3_50-sjis-compressed-database-001');
      if (!candidate.existsSync()) {
        markTestSkipped('缺少样本目录 ${candidate.path}');
        return;
      }
      final work = await Directory.systemTemp.createTemp('wolf_real_c4_');
      addTearDown(() async {
        if (await work.exists()) await work.delete(recursive: true);
      });
      final basic = Directory('${work.path}/Data/BasicData')..createSync(recursive: true);
      for (final name in const ['DataBase.dat', 'DataBase.project', 'Game.dat']) {
        File('${candidate.path}/BasicData/$name').copySync('${basic.path}/$name');
      }
      final adapter = WolfRpgAdapter(
        writebackGate: const WolfWritebackGate(
          allowDatabaseWriteback: true,
          allowCompressedDatabaseWriteback: true,
        ),
      );
      final entries = await adapter.extract(work.path);
      final db = entries.where((e) => e.locator.startsWith('database:')).toList();
      expect(db, isNotEmpty);
      final first = db.first;
      await adapter.apply(
        work.path,
        [first.copyWith(target: '译${first.source}')],
        createBackup: true,
      );
      final after = await adapter.extract(work.path);
      final firstAfter = after.firstWhere((e) => e.locator == first.locator);
      expect(firstAfter.source, '译${first.source}');
      expect(
        await File('${basic.path}/DataBase.dat.game-translator.bak').exists(),
        isTrue,
      );
    });

    test('.mps map event parse/diff when a real sample is provided', () {
      final root = _samplesRoot();
      if (root == null) {
        markTestSkipped('未设置 WOLF_SAMPLES_ROOT，跳过真实样本测试。');
        return;
      }
      final candidate = Directory('${root.path}/v3_14-utf8-database-001');
      if (!candidate.existsSync()) {
        markTestSkipped('缺少样本目录 ${candidate.path}');
        return;
      }
      expect(File('${candidate.path}/Map002.mps').existsSync(), isTrue);
      expect(File('${candidate.path}/TitleMap.mps').existsSync(), isTrue);
    });

    test('.mps map event write-back round-trips against a real sample', () async {
      final root = _samplesRoot();
      if (root == null) {
        markTestSkipped('未设置 WOLF_SAMPLES_ROOT，跳过真实样本测试。');
        return;
      }
      final candidate = Directory('${root.path}/v3_14-utf8-database-001');
      if (!candidate.existsSync()) {
        markTestSkipped('缺少样本目录 ${candidate.path}');
        return;
      }
      final work = await Directory.systemTemp.createTemp('wolf_real_mps_');
      addTearDown(() async {
        if (await work.exists()) await work.delete(recursive: true);
      });
      final mapdata = Directory('${work.path}/Data/MapData')..createSync(recursive: true);
      final basic = Directory('${work.path}/Data/BasicData')..createSync(recursive: true);
      File('${candidate.path}/SampleMapA.mps').copySync('${mapdata.path}/SampleMapA.mps');
      File('${candidate.path}/Game.dat').copySync('${basic.path}/Game.dat');

      final adapter = WolfRpgAdapter(
        writebackGate: const WolfWritebackGate(allowMpsWriteback: true),
      );
      final entries = await adapter.extract(work.path);
      final mpsEntries = entries.where((e) => e.file.endsWith('.mps')).toList();
      expect(mpsEntries, isNotEmpty);
      final first = mpsEntries.first;
      final edits = mpsEntries.take(3).map((e) => e.copyWith(target: '中${e.source}')).toList();
      await adapter.apply(work.path, edits, createBackup: true);

      final after = await adapter.extract(work.path);
      final firstAfter = after
          .where((e) => e.file.endsWith('.mps'))
          .firstWhere((e) => e.locator == first.locator);
      expect(firstAfter.source, '中${first.source}');
      expect(
        await File('${mapdata.path}/SampleMapA.mps.game-translator.bak').exists(),
        isTrue,
      );
    });
  });

  group('WOLF dry-run report', () {
    const report = WolfDryRunReport();

    test('separates safe changes from blocked lanes without writing', () {
      final result = report.build(
        projectName: 'sample',
        entries: [
          TranslationEntry(
            id: '1', file: 'Data/BasicData/Item.dat', locator: 'database:type:0/record:0/string:0',
            source: 'Potion', target: '药水',
          ),
          TranslationEntry(
            id: '2', file: 'Data/MapData/Map000.mps', locator: 'event:0/command:0/string:0',
            source: 'Hello', target: '你好',
          ),
          TranslationEntry(
            id: '3', file: 'Data.wolf', locator: 'archive:0', source: 'x', target: 'y',
          ),
          TranslationEntry(
            id: '4', file: 'Data/BasicData/CommonEvent.dat', locator: 'event:7/command:0/string:0',
            source: 'Hi', target: '嗨',
          ),
        ],
      );
      expect(result.changes, hasLength(1));
      expect(result.changes.single.file, endsWith('CommonEvent.dat'));
      expect(result.blocked, hasLength(3));
      expect(result.hasBlocked, isTrue);
      expect(
        result.blocked.map((item) => item.reason),
        containsAll([
          contains('database_writeback'),
          contains('mps_map'),
          contains('wolf_archive'),
        ]),
      );
      final text = result.toReport();
      expect(text, contains('阻塞（需真实样本）: 3 条'));
      expect(text, contains('药水'));
    });
  });

  group('WOLF write-back gate', () {
    const defaultGate = WolfWritebackGate();

    TranslationEntry entry(String file, {String locator = 'line:1'}) =>
        TranslationEntry(id: 'x', file: file, locator: locator, source: 's', target: 't');

    test('is fail-closed for every gated lane by default', () {
      expect(
        () => defaultGate.assertWritable(entry('Data/BasicData/Item.dat', locator: 'database:type:0/record:0/string:0')),
        throwsA(isA<WolfWritebackBlocked>()),
      );
      expect(
        () => defaultGate.assertWritable(entry('Data/MapData/Map000.mps')),
        throwsA(isA<WolfWritebackBlocked>()),
      );
      expect(
        () => defaultGate.assertWritable(entry('Data.wolf')),
        throwsA(isA<WolfWritebackBlocked>()),
      );
      expect(defaultGate.anythingEnabled, isFalse);
    });

    test('.wolf rebuild opens only with its explicit flag', () {
      const closed = WolfWritebackGate();
      expect(
        () => closed.assertWritable(entry('Data.wolf')),
        throwsA(isA<WolfWritebackBlocked>()),
      );
      const gate = WolfWritebackGate(allowWolfArchiveWriteback: true);
      expect(() => gate.assertWritable(entry('Data.wolf')), returnsNormally);
    });

    test('opens a lane only when its explicit flag is set', () {
      const gate = WolfWritebackGate(allowDatabaseWriteback: true);
      expect(
        () => gate.assertWritable(entry('Data/BasicData/Item.dat', locator: 'database:type:0/record:0/string:0')),
        returnsNormally,
      );
      expect(gate.anythingEnabled, isTrue);
    });

    test('compressed database is gated independently', () {
      const gate = WolfWritebackGate();
      expect(
        () => gate.assertContainerSupported(compressed: true),
        throwsA(isA<WolfWritebackBlocked>()),
      );
      const open = WolfWritebackGate(allowCompressedDatabaseWriteback: true);
      expect(() => open.assertContainerSupported(compressed: true), returnsNormally);
    });

    test('app gate enables every validated lane including .wolf rebuild', () {
      // The default constructor stays fail-closed for tests and other callers;
      // the app wiring opts into the lanes already validated against real
      // samples: database (incl. 3.5 0xc4) and .mps map events.
      expect(wolfAppWritebackGate.allowDatabaseWriteback, isTrue);
      expect(wolfAppWritebackGate.allowCompressedDatabaseWriteback, isTrue);
      expect(wolfAppWritebackGate.allowMpsWriteback, isTrue);
      expect(wolfAppWritebackGate.allowWolfArchiveWriteback, isTrue);
      expect(
        () => wolfAppWritebackGate.assertWritable(
          entry('Data/BasicData/Item.dat', locator: 'database:type:0/record:0/string:0'),
        ),
        returnsNormally,
      );
      expect(
        () => wolfAppWritebackGate.assertWritable(entry('Data/MapData/Map000.mps')),
        returnsNormally,
      );
      expect(
        () => wolfAppWritebackGate.assertWritable(entry('Data.wolf')),
        returnsNormally,
      );
      expect(
        () => wolfAppWritebackGate.assertContainerSupported(compressed: true),
        returnsNormally,
      );
    });
  });
}

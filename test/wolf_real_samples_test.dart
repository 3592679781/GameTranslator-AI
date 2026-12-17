import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/core/models/entry.dart';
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
      final candidate = Directory('${root.path}/v3_5x-utf8-database-001');
      if (!candidate.existsSync()) {
        markTestSkipped('缺少样本目录 ${candidate.path}');
        return;
      }
      // Real-sample assertions go here once the format is confirmed against
      // WolfTL/UberWolf output. Do not invent expected field values.
      expect(candidate.listSync(), isNotEmpty);
    });

    test('compressed database round-trips when a real sample is provided', () {
      final root = _samplesRoot();
      if (root == null) {
        markTestSkipped('未设置 WOLF_SAMPLES_ROOT，跳过真实样本测试。');
        return;
      }
      final candidate = Directory('${root.path}/v3_5x-utf8-compressed-database-001');
      if (!candidate.existsSync()) {
        markTestSkipped('缺少样本目录 ${candidate.path}');
        return;
      }
      expect(candidate.listSync(), isNotEmpty);
    });

    test('.mps map event parse/diff when a real sample is provided', () {
      final root = _samplesRoot();
      if (root == null) {
        markTestSkipped('未设置 WOLF_SAMPLES_ROOT，跳过真实样本测试。');
        return;
      }
      final candidate = Directory('${root.path}/v3_5x-utf8-mps-001');
      if (!candidate.existsSync()) {
        markTestSkipped('缺少样本目录 ${candidate.path}');
        return;
      }
      expect(candidate.listSync(), isNotEmpty);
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

    test('.wolf rebuild stays blocked even with the flag on', () {
      const gate = WolfWritebackGate(allowWolfArchiveWriteback: true);
      expect(
        () => gate.assertWritable(entry('Data.wolf')),
        throwsA(isA<WolfWritebackBlocked>()),
      );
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
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/core/storage/saf_game_project_service.dart';

void main() {
  TestDefaultBinaryMessengerBinding.ensureInitialized();
  const channel = MethodChannel('game_translator_ai/renpy');

  late Directory workspace;

  setUp(() async {
    workspace = await Directory.systemTemp.createTemp('renpy_rpa_batch_');
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    if (await workspace.exists()) {
      await workspace.delete(recursive: true);
    }
  });

  test('keeps sealed RPA4 archives with no script members as safe no-ops', () async {
    final archive = File('${workspace.path}/images_only.rpa');
    final originalBytes = utf8.encode('RPA-4.0 sealed image-only fixture');
    await archive.writeAsBytes(originalBytes);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'inspectRpaArchives');
      return jsonEncode([
        {
          'path': archive.path,
          'format': 'RPA-4.0',
          'scriptCount': 0,
          'sealedCount': 0,
          'scriptNames': [],
        },
      ]);
    });

    final result = await SafGameProjectService().extractRenpyRpaArchives(workspace);

    expect(result.failures, isEmpty);
    expect(result.items, hasLength(1));
    expect(result.items.single.archive.path, archive.path);
    expect(result.items.single.extraction.version, '4.0-sealed-no-scripts');
    expect(result.items.single.extraction.files, isEmpty);
    expect(await result.items.single.directory.exists(), isTrue);
    expect(await archive.readAsBytes(), originalBytes);
  });

  test('does not treat failed RPA4 metadata inspection as an empty archive', () async {
    final archive = File('${workspace.path}/unknown.rpa');
    await archive.writeAsBytes(utf8.encode('RPA-4.0 sealed fixture'));

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => jsonEncode([
              {
                'path': archive.path,
                'format': 'RPA-4.0',
                'scriptCount': 0,
                'sealedCount': 0,
                'scriptNames': [],
                'error': 'metadata parse failed',
              },
            ]));

    final result = await SafGameProjectService().extractRenpyRpaArchives(workspace);

    expect(result.items, isEmpty);
    expect(result.failures, hasLength(1));
    expect(result.failures.single.error, contains('密封 RPA-4.0'));
    expect(await Directory('${workspace.path}/unknown_unpacked').exists(), isFalse);
  });
}

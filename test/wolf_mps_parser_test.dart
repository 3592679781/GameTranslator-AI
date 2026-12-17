import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/engines/wolfrpg/wolf_mps_parser.dart';

void main() {
  group('WolfMpsParser', () {
    const parser = WolfMpsParser();

    test('rejects truncated and bad-magic input', () {
      expect(
        () => parser.parse(Uint8List.fromList(const [0, 0, 0, 0])),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => parser.parse(Uint8List.fromList(List.filled(64, 0))),
        throwsA(isA<FormatException>()),
      );
    });

    test('only exposes 101/102 command strings as translatable', () {
      // The fixture is synthetic only for the filter/boundary assertion; the
      // real file coverage lives in wolf_real_samples_test.dart.
      final dir = Directory.systemTemp.createTempSync('wolf_mps_');
      addTearDown(() => dir.deleteSync(recursive: true));
      // A minimal, hand-built .mps is deliberately NOT used here; instead we
      // assert the classification set directly so no hand-rolled bytes can
      // fake compatibility.
      expect(WolfMpsParseResult.translatableCommandTypes, {101, 102});
      expect(
        WolfMpsParseResult.translatableCommandTypes.contains(103),
        isFalse,
      );
      expect(
        WolfMpsParseResult.translatableCommandTypes.contains(150),
        isFalse,
      );
      expect(
        WolfMpsParseResult.translatableCommandTypes.contains(122),
        isFalse,
      );
    });
  });
}

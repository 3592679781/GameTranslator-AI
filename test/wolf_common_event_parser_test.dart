import 'dart:typed_data';

import 'package:dart_lz4/dart_lz4.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/engines/wolfrpg/wolf_common_event_parser.dart';

void _u1(List<int> out, int value) => out.add(value & 0xff);

void _u4(List<int> out, int value) {
  out
    ..add(value & 0xff)
    ..add((value >> 8) & 0xff)
    ..add((value >> 16) & 0xff)
    ..add((value >> 24) & 0xff);
}

void _tstr(List<int> out, String value) {
  final bytes = value.codeUnits;
  _u4(out, bytes.length + 1);
  out.addAll(bytes);
  out.add(0);
}

Uint8List _fixture({bool includeText = true, bool includeRoute = false, bool includeRouteStep = false, bool includeParameterlessRouteStep = false, bool includeRouteExtension = false}) {
  final out = <int>[];
  out.addAll(const [0, 0x57, 0, 0, 0x4f, 0x4c, 0x55, 0x46, 0x43, 0, 3]);
  _u4(out, 1); // one common event
  _u1(out, 0x8e);
  _u4(out, 7); // event id
  _u1(out, 0); // condition flags
  _u4(out, 0); // condition variable
  _u4(out, 0); // condition value
  _u1(out, 0); // numeric args
  _u1(out, 0); // string args
  _tstr(out, 'Opening');
  _u4(out, includeText ? 1 : 0); // command count
  if (includeText) {
    _u1(out, 1); // parameter words
    _u4(out, 101); // Show Message / Show Text
    _u1(out, 0); // branch depth
    _u1(out, 1); // one string
    _tstr(out, 'Hello WOLF');
    _u1(out, includeRoute ? 1 : 0); // movement route present
    if (includeRoute) {
      out.addAll(const [0, 0, 0, 0, 0, 0]); // route header flags
      _u4(out, (includeRouteStep || includeParameterlessRouteStep) ? 1 : 0); // route step count
      if (includeRouteStep) {
        _u1(out, 0x15); // jump route opcode
        _u1(out, 2); // two u4 args
        _u4(out, 1);
        _u4(out, -1);
        _u1(out, 1); // one u1 arg
        _u1(out, 0);
      } else if (includeParameterlessRouteStep) {
        _u1(out, 0x00); // move-down route opcode
        out.addAll(const [0, 1, 0]); // parameterless payload marker
      }
    }
    if (includeRouteExtension) {
      out.addAll(const [1, 0]); // one extension byte, value zero
    }
  }
  out.addAll(const [1, 0, 0, 0, 0]);
  _tstr(out, 'memo');
  _u1(out, 0x8f);
  _u4(out, 0); // argument name array
  _u4(out, 0); // argument mode pages
  _u4(out, 0); // manual option string pages
  _u4(out, 0); // manual option value pages
  _u4(out, 0); // numeric defaults
  _u1(out, 0x90);
  _u4(out, 0); // color
  for (var i = 0; i < 100; i++) {
    _tstr(out, '');
  }
  _u1(out, 0x91);
  out.addAll(const [1, 0, 0, 0, 0]);
  _u1(out, 0x92);
  _tstr(out, '');
  _u4(out, 0);
  _u1(out, 0x92);
  _u1(out, 0x8f); // file footer
  return Uint8List.fromList(out);
}

Uint8List _compressedFixture() {
  final original = _fixture(
    includeRoute: true,
    includeParameterlessRouteStep: true,
    includeRouteExtension: true,
  );
  // Real 3.5 container: 10-byte magic + version byte 0x93, then the two
  // sizes and the LZ4 block.
  original[10] = 0x93;
  final tail = original.sublist(11);
  final compressed = lz4Compress(tail);
  final out = <int>[
    ...original.sublist(0, 11),
  ];
  _u4(out, tail.length);
  _u4(out, compressed.length);
  out.addAll(compressed);
  return Uint8List.fromList(out);
}

void main() {
  group('WOLF CommonEvent.dat read-only parser', () {
    const parser = WolfCommonEventParser();

    test('extracts text only from known show-message command', () {
      final parsed = parser.parse(_fixture());
      expect(parsed.eventCount, 1);
      expect(parsed.versionHeader, 0x55);
      expect(parsed.version, 3);
      expect(parsed.texts, hasLength(1));
      expect(parsed.texts.single.eventId, 7);
      expect(parsed.texts.single.eventTitle, 'Opening');
      expect(parsed.texts.single.source, 'Hello WOLF');
      expect(parsed.texts.single.locator, 'event:7/command:0/string:0');
      expect(parsed.texts.single.byteOffset, greaterThan(0));
      expect(parsed.texts.single.byteLength, greaterThan(4));
    });

    test('decompresses a bounded WOLF 3.5+ LZ4 CommonEvent container', () {
      final parsed = parser.parse(_compressedFixture());
      expect(parsed.isCompressed, isTrue);
      expect(parsed.eventCount, 1);
      expect(parsed.texts, hasLength(1));
      expect(parsed.texts.single.source, 'Hello WOLF');
    });

    test('parses the v3.5+ route extension even when no movement route exists', () {
      final raw = _fixture(includeRouteExtension: true);
      raw[10] = 0x93;
      final tail = raw.sublist(11);
      final compressed = lz4Compress(tail);
      final wrapped = <int>[...raw.sublist(0, 11)];
      _u4(wrapped, tail.length);
      _u4(wrapped, compressed.length);
      wrapped.addAll(compressed);
      final parsed = parser.parse(Uint8List.fromList(wrapped));
      expect(parsed.texts.single.source, 'Hello WOLF');
    });

    test('accepts an event with no commands and no text', () {
      final parsed = parser.parse(_fixture(includeText: false));
      expect(parsed.eventCount, 1);
      expect(parsed.texts, isEmpty);
    });

    test('rejects truncated and malformed files', () {
      final fixture = _fixture();
      expect(
        () => parser.parse(Uint8List.fromList(fixture.sublist(0, fixture.length - 3))),
        throwsFormatException,
      );
      final badMagic = Uint8List.fromList(fixture)..[0] = 0xff;
      expect(() => parser.parse(badMagic), throwsFormatException);
    });

    test('parses a bounded empty movement route', () {
      final parsed = parser.parse(_fixture(includeRoute: true));
      expect(parsed.texts, hasLength(1));
      expect(parsed.texts.single.source, 'Hello WOLF');
    });

    test('parses parameterized movement-route steps', () {
      final parsed = parser.parse(_fixture(includeRoute: true, includeRouteStep: true));
      expect(parsed.texts.single.source, 'Hello WOLF');
    });

    test('parses parameterless movement-route steps', () {
      final parsed = parser.parse(
        _fixture(includeRoute: true, includeParameterlessRouteStep: true),
      );
      expect(parsed.texts.single.source, 'Hello WOLF');
    });

    test('rejects a truncated movement route', () {
      final fixture = _fixture(includeRoute: true);
      expect(
        () => parser.parse(Uint8List.fromList(fixture.sublist(0, fixture.length - 25))),
        throwsFormatException,
      );
    });
  });
}

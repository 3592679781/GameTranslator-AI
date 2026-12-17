import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/engines/renpy/renpy_rpa_extractor.dart';

void main() {
  group('RenpyRpaExtractor', () {
    late Directory temp;
    setUp(() async => temp = await Directory.systemTemp.createTemp('renpy_rpa_'));
    tearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    test('extracts an RPA 2.0 script using a restricted pickle index', () async {
      const script = 'translate english strings:\n    old "Hello"\n    new "你好"\n';
      final payload = utf8.encode(script);
      const headerLength = 24;
      final indexOffset = headerLength + payload.length;
      final pickle = _rpa2Pickle('game/tl/english.rpy', headerLength, payload.length);
      final index = ZLibEncoder().convert(pickle);
      final header = ascii.encode('RPA-2.0 ${indexOffset.toRadixString(16).padLeft(16, '0')}');
      final archive = File('${temp.path}/scripts.rpa');
      await archive.writeAsBytes([...header, ...payload, ...index]);
      final output = Directory('${temp.path}/out');

      final result = await RenpyRpaExtractor().extractScripts(archive, output);
      expect(result.version, '2.0');
      expect(result.rpyCount, 1);
      expect(result.rpycCount, 0);
      expect(await File('${output.path}/game/tl/english.rpy').readAsString(), script);
    });

    for (final protocol in [4, 5]) {
      test('extracts protocol $protocol framed pickle indexes', () async {
        const script = 'translate english strings:\n    old "Hello"\n    new "你好"\n';
        final payload = utf8.encode(script);
        const headerLength = 24;
        final indexOffset = headerLength + payload.length;
        final pickle = _rpaProtocol4Pickle(
          'game/tl/english.rpy', headerLength, payload.length, protocol,
        );
        final index = ZLibEncoder().convert(pickle);
        final header = ascii.encode(
          'RPA-2.0 ${indexOffset.toRadixString(16).padLeft(16, '0')}',
        );
        final archive = File('${temp.path}/protocol_$protocol.rpa');
        await archive.writeAsBytes([...header, ...payload, ...index]);
        final output = Directory('${temp.path}/protocol_$protocol');

        final result = await RenpyRpaExtractor().extractScripts(archive, output);
        expect(result.version, '2.0');
        expect(result.rpyCount, 1);
        expect(await File('${output.path}/game/tl/english.rpy').readAsString(), script);
      });
    }

    test('extracts an RPA 3.0 script with XOR-obfuscated offsets', () async {
      const script = 'translate english strings:\n    old "Hello"\n    new "你好"\n';
      const headerLength = 33;
      const key = 0x12345678;
      final payload = utf8.encode(script);
      final indexOffset = headerLength + payload.length;
      final pickle = _rpa3Pickle(
        'game/tl/english.rpy', headerLength ^ key, payload.length ^ key,
      );
      final index = ZLibEncoder().convert(pickle);
      final header = ascii.encode(
        'RPA-3.0 ${indexOffset.toRadixString(16).padLeft(16, '0')} ${key.toRadixString(16).padLeft(8, '0')}',
      );
      final archive = File('${temp.path}/scripts_v3.rpa');
      await archive.writeAsBytes([...header, ...payload, ...index]);
      final output = Directory('${temp.path}/out_v3');

      final result = await RenpyRpaExtractor().extractScripts(archive, output);
      expect(result.version, '3.0');
      expect(result.rpyCount, 1);
      expect(await File('${output.path}/game/tl/english.rpy').readAsString(), script);
    });

    test('extracts legacy RPA 4.0 archives using the legacy XOR key', () async {
      const script = 'translate english strings:\\n    old "Hello"\\n    new "你好"\\n';
      const headerLength = 33;
      const key = 0x42;
      final payload = utf8.encode(script);
      final indexOffset = headerLength + payload.length;
      final pickle = _rpa3Pickle(
        'game/tl/legacy.rpy', headerLength ^ key, payload.length ^ key,
      );
      final index = ZLibEncoder().convert(pickle);
      final header = ascii.encode(
        'RPA-4.0 ${indexOffset.toRadixString(16).padLeft(16, '0')} ${key.toRadixString(16).padLeft(8, '0')}',
      );
      final archive = File('${temp.path}/legacy_v4.rpa');
      await archive.writeAsBytes([...header, ...payload, ...index]);
      final output = Directory('${temp.path}/legacy_v4');

      final result = await RenpyRpaExtractor().extractScripts(archive, output);
      expect(result.version, '4.0-legacy');
      expect(result.rpyCount, 1);
      expect(await File('${output.path}/game/tl/legacy.rpy').readAsString(), script);
    });

    test('clearly rejects sealed RPA 4.0 without a game-specific key', () async {
      final sealedHeader = ByteData(16)
        ..setUint64(0, 24, Endian.big)
        ..setUint64(8, 1, Endian.big);
      final header = <int>[
        ...ascii.encode('RPA-4.0 '),
        ...sealedHeader.buffer.asUint8List(),
      ];
      final archive = File('${temp.path}/sealed_v4.rpa');
      await archive.writeAsBytes(header);
      await expectLater(
        RenpyRpaExtractor().extractScripts(archive, Directory('${temp.path}/sealed_v4')),
        throwsA(isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('密封 RPA-4.0'),
        )),
      );
    });

    test('rejects unsupported pickle opcodes without writing files', () async {
      const headerLength = 24;
      final payload = utf8.encode('payload');
      final indexOffset = headerLength + payload.length;
      final pickle = [0x80, 0x02, 0x63, 0x2e]; // PROTO 2, GLOBAL, STOP
      final index = ZLibEncoder().convert(pickle);
      final header = ascii.encode('RPA-2.0 ${indexOffset.toRadixString(16).padLeft(16, '0')}');
      final archive = File('${temp.path}/unsafe.rpa');
      await archive.writeAsBytes([...header, ...payload, ...index]);
      final output = Directory('${temp.path}/out');

      await expectLater(
        RenpyRpaExtractor().extractScripts(archive, output),
        throwsA(isA<FormatException>()),
      );
      expect(await output.list().isEmpty, isTrue);
    });
  });
}

List<int> _rpa2Pickle(String path, int dataOffset, int dataLength) {
  final name = utf8.encode(path);
  final bytes = <int>[
    0x80, 0x02, // PROTO 2
    0x7d, // EMPTY_DICT
    0x71, 0x00, // BINPUT 0
    0x28, // MARK
    0x55, name.length, ...name, // SHORT_BINSTRING key
    0x71, 0x01, // BINPUT 1
    0x5d, // EMPTY_LIST
    0x71, 0x02, // BINPUT 2
    0x4a, ..._i32(dataOffset), // BININT offset
    0x4a, ..._i32(dataLength), // BININT length
    0x86, // TUPLE2
    0x61, // APPEND tuple to list
    0x75, // SETITEMS into dictionary
    0x2e, // STOP
  ];
  return bytes;
}

List<int> _i32(int value) {
  final data = ByteData(4)..setInt32(0, value, Endian.little);
  return data.buffer.asUint8List();
}
List<int> _rpaProtocol4Pickle(String path, int dataOffset, int dataLength, int protocol) {
  final name = utf8.encode(path);
  final body = <int>[
    0x7d, // EMPTY_DICT
    0x94, // MEMOIZE
    0x28, // MARK
    0x8c, name.length, ...name, // SHORT_BINUNICODE
    0x94, // MEMOIZE
    0x5d, // EMPTY_LIST
    0x94, // MEMOIZE
    0x4b, dataOffset, // BININT1 offset
    0x4b, dataLength, // BININT1 length
    0x86, // TUPLE2
    0x61, // APPEND
    0x75, // SETITEMS
    0x2e, // STOP
  ];
  final frameLength = ByteData(8)..setUint64(0, body.length, Endian.little);
  return [0x80, protocol, 0x95, ...frameLength.buffer.asUint8List(), ...body];
}

List<int> _rpa3Pickle(String path, int encodedOffset, int encodedLength) {
  final name = utf8.encode(path);
  return [
    0x80, 0x02, // PROTO 2
    0x7d, // EMPTY_DICT
    0x28, // MARK
    0x55, name.length, ...name, // SHORT_BINSTRING
    0x5d, // EMPTY_LIST
    0x4a, ..._i32(encodedOffset),
    0x4a, ..._i32(encodedLength),
    0x86, // TUPLE2
    0x61, // APPEND
    0x75, // SETITEMS
    0x2e, // STOP
  ];
}

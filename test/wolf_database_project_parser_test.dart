import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/engines/wolfrpg/wolf_database_project_parser.dart';

void _u1(List<int> out, int value) => out.add(value & 0xff);

void _u4(List<int> out, int value) {
  out
    ..add(value & 0xff)
    ..add((value >> 8) & 0xff)
    ..add((value >> 16) & 0xff)
    ..add((value >> 24) & 0xff);
}

void _s4(List<int> out, int value) => _u4(out, value);

void _str(List<int> out, String value) {
  final encoded = utf8.encode(value);
  _u4(out, encoded.length + 1);
  out
    ..addAll(encoded)
    ..add(0);
}

void _strArray(List<int> out, List<String> values) {
  _u4(out, values.length);
  for (final value in values) {
    _str(out, value);
  }
}

void _u4Array(List<int> out, List<int> values) {
  _u4(out, values.length);
  for (final value in values) {
    _u4(out, value);
  }
}

Uint8List _projectFixture() {
  final out = <int>[];
  _u4(out, 1); // type count
  _str(out, 'Items');
  _u4(out, 2);
  _str(out, 'Name');
  _str(out, 'Description');
  _u4(out, 2);
  _str(out, 'Potion');
  _str(out, 'Hi-Potion');
  _str(out, 'Consumable items');
  _u4(out, 100);
  for (var i = 0; i < 100; i++) {
    _u1(out, 0);
  }
  _strArray(out, ['None']);
  _u4(out, 2);
  _strArray(out, []);
  _strArray(out, []);
  _u4(out, 2);
  _u4Array(out, []);
  _u4Array(out, []);
  _u4(out, 2);
  _s4(out, 0);
  _s4(out, -1);
  return Uint8List.fromList(out);
}

void main() {
  group('WolfDatabaseProjectParser', () {
    const parser = WolfDatabaseProjectParser();

    test('parses type, property, data-title and auxiliary metadata', () {
      final result = parser.parse(_projectFixture());
      expect(result.types, hasLength(1));
      final type = result.types.single;
      expect(type.name, 'Items');
      expect(type.properties, ['Name', 'Description']);
      expect(type.dataTitles, ['Potion', 'Hi-Potion']);
      expect(type.memo, 'Consumable items');
      expect(type.specialFunctionTypes, hasLength(100));
      expect(type.stringTable, ['None']);
      expect(type.defaultValues, [0, -1]);
    });

    test('rejects truncated and malformed project data', () {
      expect(
        () => parser.parse(Uint8List.fromList([1, 0, 0])),
        throwsA(isA<FormatException>()),
      );
      final malformed = _projectFixture().toList()..[0] = 0xff;
      expect(
        () => parser.parse(Uint8List.fromList(malformed)),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects unexpected trailing bytes', () {
      final fixture = [..._projectFixture(), 0x7f];
      expect(
        () => parser.parse(Uint8List.fromList(fixture)),
        throwsA(isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('trailing bytes'),
        )),
      );
    });
  });
}

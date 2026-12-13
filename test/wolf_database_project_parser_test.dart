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

Uint8List _projectFixture({int metadataLength = 4}) {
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
  _u4(out, metadataLength);
  for (var i = 0; i < metadataLength; i++) {
    _u1(out, i == 0 ? 0 : (i == 1 ? 1 : 0x7f));
  }
  _strArray(out, ['None']);
  _u4(out, 2); // nested string-array count
  _strArray(out, ['first']);
  _strArray(out, []);
  _u4(out, 2); // nested integer-array count
  _u4Array(out, [7, 8]);
  _u4Array(out, []);
  _u4Array(out, [0, -1]);
  return Uint8List.fromList(out);
}

void main() {
  group('WolfDatabaseProjectParser', () {
    const parser = WolfDatabaseProjectParser();

    test('parses variable-length field metadata and companion arrays', () {
      final result = parser.parse(_projectFixture());
      expect(result.types, hasLength(1));
      final type = result.types.single;
      expect(type.name, 'Items');
      expect(type.properties, ['Name', 'Description']);
      expect(type.recordNames, ['Potion', 'Hi-Potion']);
      expect(type.description, 'Consumable items');
      expect(type.fieldTypes, [0, 1]);
      expect(type.opaqueFieldMetadata, [0x7f, 0x7f]);
      expect(type.stringTable, ['None']);
      expect(type.specialFunctionStrings, [['first'], []]);
      expect(type.specialFunctionValues, [[7, 8], []]);
      expect(type.defaultValues, [0, -1]);
    });

    test('accepts metadata blocks larger than the property count', () {
      expect(
        parser.parse(_projectFixture(metadataLength: 7)).types.single.fieldTypes,
        [0, 1],
      );
    });

    test('rejects truncated, malformed, and undersized metadata', () {
      expect(
        () => parser.parse(Uint8List.fromList([1, 0, 0])),
        throwsA(isA<FormatException>()),
      );
      final malformed = _projectFixture().toList()..[0] = 0xff;
      expect(
        () => parser.parse(Uint8List.fromList(malformed)),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => parser.parse(_projectFixture(metadataLength: 1)),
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

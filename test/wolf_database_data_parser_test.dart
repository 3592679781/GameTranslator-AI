import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:game_translator_ai/engines/wolfrpg/wolf_database_data_parser.dart';
import 'package:game_translator_ai/engines/wolfrpg/wolf_database_project_parser.dart';

void _u1(List<int> out, int value) => out.add(value & 0xff);

void _u4(List<int> out, int value) {
  out
    ..add(value & 0xff)
    ..add((value >> 8) & 0xff)
    ..add((value >> 16) & 0xff)
    ..add((value >> 24) & 0xff);
}

void _str(List<int> out, String value) {
  final encoded = utf8.encode(value);
  _u4(out, encoded.length + 1);
  out
    ..addAll(encoded)
    ..add(0);
}

WolfDatabaseProject _schema() => WolfDatabaseProject(
  types: [
    WolfDatabaseType(
      name: 'Items',
      properties: ['Name', 'Price', 'Description'],
      recordNames: ['Potion', 'Hi-Potion'],
      description: '',
      fieldTypes: [0, 0, 1],
      opaqueFieldMetadata: [],
      stringTable: [],
      specialFunctionStrings: [],
      specialFunctionValues: [],
      defaultValues: [],
    ),
  ],
);

Uint8List _databaseFixture() {
  final out = <int>[
    0x00, 0x57, 0x00, 0x00, 0x4f, 0x4c,
    0x55, 0x46, 0x4d, 0x00, 0xc2,
  ];
  _u4(out, 1); // type count
  _u4(out, 0xfffffffe); // type record marker
  _u4(out, 0); // type kind
  _u4(out, 3); // field count
  _u4(out, 2000); // Name -> string slot 0
  _u4(out, 1000); // Price -> integer slot 0
  _u4(out, 2001); // Description -> string slot 1
  _u4(out, 2); // record count
  _u4(out, 125); // integer value
  _str(out, 'Potion');
  _str(out, 'Restores HP');
  _u4(out, 250); // integer value
  _str(out, 'Hi-Potion');
  _str(out, 'Restores more HP');
  _u1(out, 0xc2); // footer marker
  return Uint8List.fromList(out);
}

void main() {
  group('WolfDatabaseDataParser', () {
    const parser = WolfDatabaseDataParser();

    test('pairs .dat records with .project field names and types', () {
      final result = parser.parse(_databaseFixture(), _schema());
      expect(result.types, hasLength(1));
      expect(result.types.single.records, hasLength(2));
      final values = result.stringValues.toList();
      expect(values.map((value) => value.source), [
        'Potion',
        'Restores HP',
        'Hi-Potion',
        'Restores more HP',
      ]);
      expect(values.map((value) => value.isTranslatable), [true, false, true, false]);
      expect(values.first.context, 'Items / Potion / Name');
      expect(values.first.locator, 'type:0/record:0/string:0');
    });

    test('rejects unsupported encoding, compressed marker and schema mismatch', () {
      final cp932 = _databaseFixture()..[6] = 0;
      expect(
        () => parser.parse(cp932, _schema()),
        throwsA(isA<FormatException>()),
      );
      final compressed = _databaseFixture()..[10] = 0xc4;
      expect(
        () => parser.parse(compressed, _schema()),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => parser.parse(_databaseFixture(), WolfDatabaseProject(types: [])),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects invalid field index and truncated string', () {
      final invalidIndex = _databaseFixture().toList();
      // First physical index starts after the 11-byte header and 16 bytes of
      // type marker/kind/field count.
      invalidIndex[27] = 0x01;
      invalidIndex[28] = 0;
      invalidIndex[29] = 0;
      invalidIndex[30] = 0;
      expect(
        () => parser.parse(Uint8List.fromList(invalidIndex), _schema()),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => parser.parse(
          Uint8List.fromList(_databaseFixture().sublist(0, _databaseFixture().length - 2)),
          _schema(),
        ),
        throwsA(isA<FormatException>()),
      );
    });
  });
}

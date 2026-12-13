import 'dart:convert';
import 'dart:typed_data';

/// Bounded parser for the metadata companion of modern UTF-8 WOLF databases.
///
/// The older SysDatabaseBasic.project CP932 layout is intentionally rejected
/// until a verified decoder and real fixtures are available.
class WolfDatabaseProjectParser {
  const WolfDatabaseProjectParser();

  static const int maxFileBytes = 64 * 1024 * 1024;
  static const int maxTypes = 10000;
  static const int maxProperties = 10000;
  static const int maxRecords = 100000;
  static const int maxStringBytes = 4 * 1024 * 1024;
  static const int maxArrayItems = 1000000;

  WolfDatabaseProject parse(Uint8List bytes) {
    if (bytes.length > maxFileBytes) {
      throw const FormatException('WOLF database .project exceeds the 64 MiB safety limit.');
    }
    final cursor = _ProjectCursor(bytes);
    final typeCount = cursor.readCount(maxTypes, 'type');
    final types = <WolfDatabaseType>[];

    for (var typeIndex = 0; typeIndex < typeCount; typeIndex++) {
      final name = cursor.readString();
      final propertyCount = cursor.readCount(maxProperties, 'property');
      final properties = List<String>.generate(
        propertyCount,
        (_) => cursor.readString(),
        growable: false,
      );
      final recordCount = cursor.readCount(maxRecords, 'record name');
      final recordNames = List<String>.generate(
        recordCount,
        (_) => cursor.readString(),
        growable: false,
      );
      final description = cursor.readString(allowEmbeddedNul: true);

      // The metadata block starts with one byte per property. Remaining bytes
      // are retained as opaque metadata; their meaning varies by WOLF version.
      final metadataLength = cursor.readCount(maxArrayItems, 'field metadata byte');
      if (metadataLength < propertyCount) {
        throw FormatException(
          'WOLF database .project field metadata is shorter than its property list in type $typeIndex.',
        );
      }
      final metadata = cursor.readBytes(metadataLength);
      final fieldTypes = metadata.sublist(0, propertyCount);

      final stringTable = cursor.readStringArray();
      final specialFunctionStrings = cursor.readNestedStringArray();
      final specialFunctionValues = cursor.readNestedU4Array();
      final defaultValues = cursor.readS4Array();

      types.add(WolfDatabaseType(
        name: name,
        properties: List.unmodifiable(properties),
        recordNames: List.unmodifiable(recordNames),
        description: description,
        fieldTypes: List.unmodifiable(fieldTypes),
        opaqueFieldMetadata: List.unmodifiable(metadata.sublist(propertyCount)),
        stringTable: List.unmodifiable(stringTable),
        specialFunctionStrings: List.unmodifiable(
          specialFunctionStrings.map(List<String>.unmodifiable),
        ),
        specialFunctionValues: List.unmodifiable(
          specialFunctionValues.map(List<int>.unmodifiable),
        ),
        defaultValues: List.unmodifiable(defaultValues),
      ));
    }

    if (!cursor.isAtEnd) {
      throw FormatException(
        'Unexpected trailing bytes in WOLF database .project (${cursor.remaining} bytes).',
      );
    }
    return WolfDatabaseProject(types: List.unmodifiable(types));
  }
}

class WolfDatabaseProject {
  const WolfDatabaseProject({required this.types});
  final List<WolfDatabaseType> types;
}

class WolfDatabaseType {
  const WolfDatabaseType({
    required this.name,
    required this.properties,
    required this.recordNames,
    required this.description,
    required this.fieldTypes,
    required this.opaqueFieldMetadata,
    required this.stringTable,
    required this.specialFunctionStrings,
    required this.specialFunctionValues,
    required this.defaultValues,
  });

  final String name;
  final List<String> properties;
  final List<String> recordNames;
  final String description;
  final List<int> fieldTypes;
  final List<int> opaqueFieldMetadata;
  final List<String> stringTable;
  final List<List<String>> specialFunctionStrings;
  final List<List<int>> specialFunctionValues;
  final List<int> defaultValues;
}

class _ProjectCursor {
  _ProjectCursor(this.bytes);
  final Uint8List bytes;
  int offset = 0;

  bool get isAtEnd => offset == bytes.length;
  int get remaining => bytes.length - offset;

  void require(int count) {
    if (count < 0 || count > remaining) {
      throw FormatException(
        'Truncated WOLF database .project at byte $offset (need $count, have $remaining).',
      );
    }
  }

  int readU1() {
    require(1);
    return bytes[offset++];
  }

  int readU4() {
    require(4);
    final value = ByteData.sublistView(bytes, offset, offset + 4)
        .getUint32(0, Endian.little);
    offset += 4;
    return value;
  }

  int readS4() {
    require(4);
    final value = ByteData.sublistView(bytes, offset, offset + 4)
        .getInt32(0, Endian.little);
    offset += 4;
    return value;
  }

  int readCount(int maximum, String label) {
    final count = readU4();
    if (count > maximum) {
      throw FormatException(
        'WOLF database .project $label count is unreasonable: $count',
      );
    }
    return count;
  }

  Uint8List readBytes(int count) {
    require(count);
    final result = bytes.sublist(offset, offset + count);
    offset += count;
    return result;
  }

  String readString({bool allowEmbeddedNul = false}) {
    final length = readCount(WolfDatabaseProjectParser.maxStringBytes, 'string byte');
    if (length == 0) {
      throw const FormatException('Invalid empty-length WOLF database .project string.');
    }
    final raw = readBytes(length);
    if (raw.last != 0) {
      throw FormatException(
        'Unterminated WOLF database .project string near byte ${offset - length}.',
      );
    }
    final payload = raw.sublist(0, raw.length - 1);
    if (!allowEmbeddedNul && payload.contains(0)) {
      throw FormatException(
        'Embedded NUL in WOLF database .project string near byte ${offset - length}.',
      );
    }
    try {
      return utf8.decode(payload, allowMalformed: false);
    } on FormatException {
      throw FormatException(
        'WOLF database .project contains non-UTF-8 text near byte ${offset - length}.',
      );
    }
  }

  List<String> readStringArray() {
    final count = readCount(WolfDatabaseProjectParser.maxArrayItems, 'string-array');
    return List<String>.generate(count, (_) => readString(), growable: false);
  }

  List<List<String>> readNestedStringArray() {
    final count = readCount(WolfDatabaseProjectParser.maxProperties, 'nested string-array');
    return List<List<String>>.generate(
      count,
      (_) => List<String>.unmodifiable(readStringArray()),
      growable: false,
    );
  }

  List<int> readU4Array() {
    final count = readCount(WolfDatabaseProjectParser.maxArrayItems, 'integer-array');
    if (count > remaining ~/ 4) {
      throw FormatException(
        'Truncated WOLF database .project integer array at byte $offset.',
      );
    }
    return List<int>.generate(count, (_) => readU4(), growable: false);
  }

  List<List<int>> readNestedU4Array() {
    final count = readCount(WolfDatabaseProjectParser.maxProperties, 'nested integer-array');
    return List<List<int>>.generate(
      count,
      (_) => List<int>.unmodifiable(readU4Array()),
      growable: false,
    );
  }

  List<int> readS4Array() {
    final count = readCount(WolfDatabaseProjectParser.maxArrayItems, 'default-value');
    if (count > remaining ~/ 4) {
      throw FormatException(
        'Truncated WOLF database .project default-value array at byte $offset.',
      );
    }
    return List<int>.generate(count, (_) => readS4(), growable: false);
  }
}

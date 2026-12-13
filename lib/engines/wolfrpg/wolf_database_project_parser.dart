import 'dart:convert';
import 'dart:typed_data';

/// Bounded read-only parser for modern UTF-8 WOLF database .project files.
///
/// The older SysDataBaseBasic.project layout uses Shift-JIS and is deliberately
/// rejected until a verified CP932 decoder is available.
class WolfDatabaseProjectParser {
  const WolfDatabaseProjectParser();

  static const int maxFileBytes = 64 * 1024 * 1024;
  static const int maxTypes = 10000;
  static const int maxProperties = 10000;
  static const int maxDataTitles = 100000;
  static const int maxStringBytes = 4 * 1024 * 1024;
  static const int maxArrayItems = 1000000;

  WolfDatabaseProject parse(Uint8List bytes) {
    if (bytes.length > maxFileBytes) {
      throw const FormatException('WOLF database .project exceeds the 64 MiB safety limit.');
    }
    final cursor = _ProjectCursor(bytes);
    final typeCount = cursor.readU4();
    if (typeCount > maxTypes) {
      throw FormatException('WOLF database .project has too many types: $typeCount');
    }
    final types = <WolfDatabaseType>[];
    for (var typeIndex = 0; typeIndex < typeCount; typeIndex++) {
      final name = cursor.readString();
      final propertyCount = cursor.readCount(maxProperties, 'property');
      final properties = List<String>.generate(
        propertyCount,
        (_) => cursor.readString(),
        growable: false,
      );
      final dataCount = cursor.readCount(maxDataTitles, 'data title');
      final dataTitles = List<String>.generate(
        dataCount,
        (_) => cursor.readString(),
        growable: false,
      );
      final memo = cursor.readString();

      final functionTypeCount = cursor.readU4();
      if (functionTypeCount != 100) {
        throw FormatException(
          'Unsupported WOLF database project special-function table length: $functionTypeCount (expected 100).',
        );
      }
      final functionTypes = List<int>.generate(100, (_) => cursor.readU1(), growable: false);
      if (functionTypes.any((value) => value > 3)) {
        throw FormatException('Unknown special-function type in database project type $typeIndex.');
      }

      final stringTable = cursor.readStringArray();
      final specialStringsLength = cursor.readCount(maxProperties, 'special-function string');
      if (specialStringsLength != propertyCount) {
        throw FormatException('Special-function string count does not match property count in type $typeIndex.');
      }
      final specialStrings = List<List<String>>.generate(
        specialStringsLength,
        (_) => cursor.readStringArray(),
        growable: false,
      );

      final specialValuesLength = cursor.readCount(maxProperties, 'special-function value');
      if (specialValuesLength != propertyCount) {
        throw FormatException('Special-function value count does not match property count in type $typeIndex.');
      }
      final specialValues = List<List<int>>.generate(
        specialValuesLength,
        (_) => cursor.readU4Array(),
        growable: false,
      );

      final defaultValueLength = cursor.readCount(maxProperties, 'default value');
      if (defaultValueLength != propertyCount) {
        throw FormatException('Default-value count does not match property count in type $typeIndex.');
      }
      final defaults = List<int>.generate(
        defaultValueLength,
        (_) => cursor.readS4(),
        growable: false,
      );

      types.add(WolfDatabaseType(
        name: name,
        properties: List.unmodifiable(properties),
        dataTitles: List.unmodifiable(dataTitles),
        memo: memo,
        specialFunctionTypes: List.unmodifiable(functionTypes),
        stringTable: List.unmodifiable(stringTable),
        specialFunctionStrings: List.unmodifiable(
          specialStrings.map((items) => List<String>.unmodifiable(items)),
        ),
        specialFunctionValues: List.unmodifiable(
          specialValues.map((items) => List<int>.unmodifiable(items)),
        ),
        defaultValues: List.unmodifiable(defaults),
      ));
    }
    if (!cursor.isAtEnd) {
      throw FormatException('Unexpected trailing bytes in WOLF database .project (${cursor.remaining} bytes).');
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
    required this.dataTitles,
    required this.memo,
    required this.specialFunctionTypes,
    required this.stringTable,
    required this.specialFunctionStrings,
    required this.specialFunctionValues,
    required this.defaultValues,
  });

  final String name;
  final List<String> properties;
  final List<String> dataTitles;
  final String memo;
  final List<int> specialFunctionTypes;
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
      throw FormatException('Truncated WOLF database .project at byte $offset (need $count, have $remaining).');
    }
  }

  int readU1() {
    require(1);
    return bytes[offset++];
  }

  int readU4() {
    require(4);
    final value = ByteData.sublistView(bytes, offset, offset + 4).getUint32(0, Endian.little);
    offset += 4;
    return value;
  }

  int readS4() {
    require(4);
    final value = ByteData.sublistView(bytes, offset, offset + 4).getInt32(0, Endian.little);
    offset += 4;
    return value;
  }

  int readCount(int maximum, String label) {
    final count = readU4();
    if (count > maximum) throw FormatException('WOLF database .project $label count is unreasonable: $count');
    return count;
  }

  String readString() {
    final length = readU4();
    if (length == 0 || length > WolfDatabaseProjectParser.maxStringBytes) {
      throw FormatException('Invalid WOLF database .project string length: $length');
    }
    require(length);
    final raw = bytes.sublist(offset, offset + length);
    offset += length;
    var end = raw.length;
    while (end > 0 && raw[end - 1] == 0) {
      end--;
    }
    try {
      return utf8.decode(raw.sublist(0, end), allowMalformed: false);
    } on FormatException {
      throw FormatException('WOLF database .project contains non-UTF-8 text near byte ${offset - length}.');
    }
  }

  List<String> readStringArray() {
    final count = readCount(WolfDatabaseProjectParser.maxArrayItems, 'string-array');
    return List<String>.generate(count, (_) => readString(), growable: false);
  }

  List<int> readU4Array() {
    final count = readCount(WolfDatabaseProjectParser.maxArrayItems, 'integer-array');
    if (count > remaining ~/ 4) {
      throw FormatException('Truncated WOLF database .project integer array at byte $offset.');
    }
    return List<int>.generate(count, (_) => readU4(), growable: false);
  }
}

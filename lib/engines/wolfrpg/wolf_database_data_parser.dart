import 'dart:convert';
import 'dart:typed_data';

import 'package:charset/charset.dart';
import 'package:dart_lz4/dart_lz4.dart';

import 'wolf_database_project_parser.dart';

/// Conservative reader for legacy, uncompressed WOLF database .dat files.
///
/// Both UTF-8 and Shift-JIS/CP932 encoded databases are decoded. WOLF 3.5+
/// `0xc4` compressed databases are unpacked (LZ4 block after an 8-byte
/// decoded/encoded size pair) so their strings can be read and written back.
class WolfDatabaseDataParser {
  const WolfDatabaseDataParser();

  static const int maxFileBytes = 64 * 1024 * 1024;
  static const int maxTypes = 10000;
  static const int maxFields = 10000;
  static const int maxRecords = 100000;
  static const int maxStringBytes = 4 * 1024 * 1024;
  static const int _stringIndexBase = 2000;
  static const int _integerIndexBase = 1000;
  static const int _recordMarker = 0xfffffffe;

  /// Unpacks a WOLF 3.5+ `0xc4` database: 10-byte plain magic, 0xc4 version
  /// byte, then a `u32 decoded_size, u32 encoded_size` pair and a raw LZ4
  /// block. The 10-byte header + 0xc4 byte are preserved verbatim; the tail is
  /// decompressed in place so offsets stay stable.
  Uint8List unpackC4(Uint8List bytes) {
    final header = 11; // 10-byte magic + 1-byte 0xc4 version
    if (bytes.length < header + 8) {
      throw const FormatException('WOLF 3.5+ database LZ4 header truncated.');
    }
    final decodedSize = ByteData.sublistView(bytes, header, header + 4).getUint32(0, Endian.little);
    final encodedSize = ByteData.sublistView(bytes, header + 4, header + 8).getUint32(0, Endian.little);
    if (decodedSize > encodedSize * 255) {
      throw const FormatException('WOLF 3.5+ database LZ4 declared size is unreasonable.');
    }
    if (header + 8 + encodedSize > bytes.length) {
      throw const FormatException('WOLF 3.5+ database LZ4 block truncated.');
    }
    final body = bytes.sublist(header + 8, header + 8 + encodedSize);
    Uint8List tail;
    try {
      tail = lz4Decompress(body, decompressedSize: decodedSize);
    } on Exception catch (e) {
      throw FormatException('WOLF 3.5+ database LZ4 decompression failed: $e');
    }
    if (tail.length != decodedSize) {
      throw const FormatException('WOLF 3.5+ database LZ4 output size mismatch.');
    }
    return Uint8List.fromList([...bytes.sublist(0, header), ...tail]);
  }

  /// Re-wraps a decoded 0xc4 database payload back into the LZ4 container:
  /// 10-byte magic + 0xc4 + u32 decoded_size + u32 encoded_size + LZ4 block.
  Uint8List repackC4(List<int> decoded) {
    if (decoded.length < 11) {
      throw const FormatException('WOLF 3.5+ database payload too short to repack.');
    }
    final header = 11;
    final tail = Uint8List.fromList(decoded.sublist(header));
    final recompressed = lz4Compress(tail);
    return Uint8List.fromList([
      ...decoded.sublist(0, header),
      ..._u32Bytes(tail.length),
      ..._u32Bytes(recompressed.length),
      ...recompressed,
    ]);
  }

  static List<int> _u32Bytes(int value) => [
        value & 0xff,
        (value >> 8) & 0xff,
        (value >> 16) & 0xff,
        (value >> 24) & 0xff,
      ];

  WolfDatabaseData parse(Uint8List bytes, WolfDatabaseProject project) {
    if (bytes.length > maxFileBytes || bytes.length < 12) {
      throw const FormatException('Invalid WOLF database .dat size.');
    }
    const prefix = <int>[0x00, 0x57, 0x00, 0x00, 0x4f, 0x4c];
    for (var i = 0; i < prefix.length; i++) {
      if (bytes[i] != prefix[i]) {
        throw FormatException('Unknown WOLF database .dat signature at byte $i.');
      }
    }
    if (bytes[6] != 0x55 && bytes[6] != 0x54) {
      throw FormatException('WOLF database .dat uses unknown encoding marker 0x${bytes[6].toRadixString(16)}.');
    }
    if (bytes[7] != 0x46 || bytes[8] != 0x4d || bytes[9] != 0) {
      throw const FormatException('Unknown WOLF database .dat header.');
    }
    final version = bytes[10];
    final bool compressed;
    Uint8List working = bytes;
    if (version == 0xc4) {
      working = unpackC4(bytes);
      compressed = true;
    } else if (version == 0xc2 || version == 0xc3) {
      compressed = false;
    } else {
      throw FormatException('Unsupported WOLF database .dat version marker: 0x${version.toRadixString(16)}.');
    }

    final cursor = _DatabaseCursor(working, 11, working[6] == 0x55);
    final typeCount = cursor.readCount(maxTypes, 'type');
    if (typeCount != project.types.length) {
      throw FormatException(
        'WOLF database .dat/.project type count mismatch: $typeCount vs ${project.types.length}.',
      );
    }
    final parsedTypes = <WolfDatabaseDataType>[];

    for (var typeIndex = 0; typeIndex < typeCount; typeIndex++) {
      final schema = project.types[typeIndex];
      if (cursor.readU4() != _recordMarker) {
        throw FormatException('Unknown WOLF database record marker in type $typeIndex.');
      }
      final kind = cursor.readU4();
      final fieldCount = cursor.readCount(maxFields, 'field');
      if (fieldCount > schema.properties.length) {
        throw FormatException('WOLF database field count exceeds .project schema in type $typeIndex.');
      }
      // fenriir / WOLF: unknown1 >= 100000 (StringIndicator threshold) means a
      // string follows (e.g. 120000 for a normal kind name, 130000 for a
      // row-name-bearing type). Reading it only for 120000 misaligns every
      // later type in files that use 130000.
      final kindName = kind >= 100000 ? cursor.readString() : null;
      final indexes = List<int>.generate(fieldCount, (_) => cursor.readU4(), growable: false);
      final recordCount = cursor.readCount(maxRecords, 'record');
      if (recordCount > schema.recordNames.length) {
        throw FormatException('WOLF database record count exceeds .project schema in type $typeIndex.');
      }

      final integerCount = indexes.where((index) => index < _stringIndexBase).length;
      final stringCount = fieldCount - integerCount;
      final stringFields = List<List<int>>.generate(stringCount, (_) => <int>[]);
      for (var fieldIndex = 0; fieldIndex < indexes.length; fieldIndex++) {
        final physicalIndex = indexes[fieldIndex];
        if (physicalIndex >= _stringIndexBase) {
          final slot = physicalIndex - _stringIndexBase;
          if (slot >= stringCount) {
            throw FormatException('Invalid WOLF database string-field index in type $typeIndex.');
          }
          stringFields[slot].add(fieldIndex);
        } else if (physicalIndex >= _integerIndexBase) {
          final slot = physicalIndex - _integerIndexBase;
          if (slot >= integerCount) {
            throw FormatException('Invalid WOLF database integer-field index in type $typeIndex.');
          }
        }
        // index < 1000 is a disabled field: it still occupies an integer slot
        // in the row (fenriir's INT_START rule), so nothing more to do here.
      }

      final records = <WolfDatabaseRecord>[];
      for (var recordIndex = 0; recordIndex < recordCount; recordIndex++) {
        final integerValues = List<int>.generate(
          integerCount,
          (_) => cursor.readU4(),
          growable: false,
        );
        final values = <WolfDatabaseStringValue>[];
        for (var stringIndex = 0; stringIndex < stringCount; stringIndex++) {
          final fieldIndexes = stringFields[stringIndex];
          final fieldNames = fieldIndexes.map((index) => schema.properties[index]).toList(growable: false);
          final isTranslatable = fieldIndexes.isNotEmpty &&
              fieldIndexes.every((index) => schema.fieldTypes[index] == 0);
          final span = cursor.readStringWithSpan();
          values.add(WolfDatabaseStringValue(
            source: span.value,
            byteOffset: span.byteOffset,
            byteLength: span.byteLength,
            typeIndex: typeIndex,
            recordIndex: recordIndex,
            stringIndex: stringIndex,
            fieldIndexes: List.unmodifiable(fieldIndexes),
            fieldNames: List.unmodifiable(fieldNames),
            isTranslatable: isTranslatable,
            context: [
              schema.name,
              schema.recordNames[recordIndex],
              ...fieldNames,
            ].join(' / '),
          ));
        }
        records.add(WolfDatabaseRecord(
          integerValues: List.unmodifiable(integerValues),
          strings: List.unmodifiable(values),
        ));
      }
      parsedTypes.add(WolfDatabaseDataType(
        name: schema.name,
        kind: kind,
        kindName: kindName,
        indexes: List.unmodifiable(indexes),
        records: List.unmodifiable(records),
      ));
    }

    if (cursor.readU1() != version) {
      throw const FormatException('WOLF database .dat footer marker does not match its header.');
    }
    if (!cursor.isAtEnd) {
      throw FormatException('Unexpected trailing bytes in WOLF database .dat (${cursor.remaining} bytes).');
    }
    return WolfDatabaseData(
      types: List.unmodifiable(parsedTypes),
      utf8Encoded: working[6] == 0x55,
      compressed: compressed,
    );
  }
}

class WolfDatabaseData {
  const WolfDatabaseData({
    required this.types,
    required this.utf8Encoded,
    required this.compressed,
  });
  final List<WolfDatabaseDataType> types;
  /// True when the .dat header used the UTF-8 marker (0x55); false for
  /// Shift-JIS/CP932 (0x54). Write-back must re-encode with the same codec.
  final bool utf8Encoded;
  /// True when the .dat used the WOLF 3.5+ `0xc4` LZ4 container.
  final bool compressed;

  Iterable<WolfDatabaseStringValue> get stringValues sync* {
    for (final type in types) {
      for (final record in type.records) {
        yield* record.strings;
      }
    }
  }
}

class WolfDatabaseDataType {
  const WolfDatabaseDataType({
    required this.name,
    required this.kind,
    required this.kindName,
    required this.indexes,
    required this.records,
  });

  final String name;
  final int kind;
  final String? kindName;
  final List<int> indexes;
  final List<WolfDatabaseRecord> records;
}

class WolfDatabaseRecord {
  const WolfDatabaseRecord({
    required this.integerValues,
    required this.strings,
  });

  final List<int> integerValues;
  final List<WolfDatabaseStringValue> strings;
}

class WolfDatabaseStringValue {
  const WolfDatabaseStringValue({
    required this.source,
    required this.typeIndex,
    required this.recordIndex,
    required this.stringIndex,
    required this.fieldIndexes,
    required this.fieldNames,
    required this.isTranslatable,
    required this.context,
    required this.byteOffset,
    required this.byteLength,
  });

  final String source;
  final int typeIndex;
  final int recordIndex;
  final int stringIndex;
  final List<int> fieldIndexes;
  final List<String> fieldNames;
  final bool isTranslatable;
  final String context;
  /// Offset of the four-byte string length prefix in the original file.
  final int byteOffset;
  /// Total byte span: four-byte length prefix plus the length bytes.
  final int byteLength;

  String get locator => 'type:$typeIndex/record:$recordIndex/string:$stringIndex';
}

class _DatabaseCursor {
  _DatabaseCursor(this.bytes, [this.offset = 0, this.utf8Encoded = true]);
  final Uint8List bytes;
  final bool utf8Encoded;
  int offset;

  bool get isAtEnd => offset == bytes.length;
  int get remaining => bytes.length - offset;

  void require(int count) {
    if (count < 0 || count > remaining) {
      throw FormatException('Truncated WOLF database .dat at byte $offset.');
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

  int readCount(int maximum, String label) {
    final count = readU4();
    if (count > maximum) {
      throw FormatException('WOLF database .dat $label count is unreasonable: $count.');
    }
    return count;
  }

  ({String value, int byteOffset, int byteLength}) readStringWithSpan() {
    final byteOffset = offset;
    final length = readCount(WolfDatabaseDataParser.maxStringBytes, 'string byte');
    if (length == 0) {
      throw const FormatException('Invalid empty-length WOLF database .dat string.');
    }
    require(length);
    final end = offset + length;
    if (bytes[end - 1] != 0) {
      throw FormatException('Unterminated WOLF database .dat string near byte $offset.');
    }
    final raw = bytes.sublist(offset, end - 1);
    offset = end;
    if (raw.contains(0)) {
      throw FormatException('Embedded NUL in WOLF database .dat string near byte ${offset - length}.');
    }
    String value;
    if (utf8Encoded) {
      try {
        value = utf8.decode(raw, allowMalformed: false);
      } on FormatException {
        throw FormatException('Invalid UTF-8 in WOLF database .dat string near byte ${offset - length}.');
      }
    } else {
      try {
        value = shiftJis.decode(raw);
      } on FormatException {
        throw FormatException('Invalid Shift-JIS/CP932 in WOLF database .dat string near byte ${offset - length}.');
      }
    }
    return (value: value, byteOffset: byteOffset, byteLength: 4 + length);
  }

  String readString() => readStringWithSpan().value;
}

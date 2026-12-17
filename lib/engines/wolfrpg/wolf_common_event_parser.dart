import 'dart:convert';
import 'dart:typed_data';

import 'package:dart_lz4/dart_lz4.dart';

/// Bounded parser for legacy and WOLF 3.5+ CommonEvent.dat containers.
class WolfCommonEventParser {
  const WolfCommonEventParser();

  static const int maxFileBytes = 64 * 1024 * 1024;
  static const int maxRecords = 100000;
  static const int maxCommandsPerEvent = 100000;
  static const int maxStringBytes = 4 * 1024 * 1024;
  static const int maxArrayItems = 1000000;

  WolfCommonEventParseResult parse(Uint8List bytes) {
    if (bytes.length > maxFileBytes) {
      throw const FormatException('CommonEvent.dat exceeds the 64 MiB input safety limit.');
    }
    final container = _decodeContainer(bytes);
    return _parseUncompressed(
      container.bytes,
      hasRouteExtension: container.isCompressed,
      isCompressed: container.isCompressed,
    );
  }

  /// WOLF 3.5+ keeps the first 12 bytes, then stores two little-endian sizes
  /// and a raw LZ4 block containing the remainder of the original file.
  /// The compressed-size field must exactly match the remaining input.
  ({Uint8List bytes, bool isCompressed}) _decodeContainer(Uint8List bytes) {
    if (bytes.length < 19 || !_hasCommonEventPrefix(bytes)) {
      return (bytes: bytes, isCompressed: false);
    }
    // The version byte sits at index 10 (10-byte magic). WOLF 3.5+ versions
    // 0x93/0xCC store a u32 decoded size, a u32 encoded size, then a raw LZ4
    // block covering everything after the 11-byte header.
    final version = bytes[10];
    if (version != 0x93 && version != 0xcc) {
      return (bytes: bytes, isCompressed: false);
    }
    const header = 11;
    final view = ByteData.sublistView(bytes);
    final expandedTailSize = view.getUint32(header, Endian.little);
    final compressedSize = view.getUint32(header + 4, Endian.little);
    if (compressedSize != bytes.length - header - 8) {
      return (bytes: bytes, isCompressed: false);
    }
    if (expandedTailSize == 0 || expandedTailSize > maxFileBytes - header) {
      throw const FormatException('WOLF 3.5+ CommonEvent.dat expanded size is invalid or exceeds 64 MiB.');
    }
    try {
      final tail = lz4Decompress(
        bytes.sublist(header + 8),
        decompressedSize: expandedTailSize,
      );
      if (tail.length != expandedTailSize) {
        throw const FormatException('WOLF 3.5+ CommonEvent.dat LZ4 output size mismatch.');
      }
      return (
        bytes: Uint8List.fromList([...bytes.sublist(0, header), ...tail]),
        isCompressed: true,
      );
    } on FormatException {
      rethrow;
    } catch (error) {
      throw FormatException('WOLF 3.5+ CommonEvent.dat LZ4 decompression failed: $error');
    }
  }

  bool _hasCommonEventPrefix(Uint8List bytes) {
    const prefix = [0x00, 0x57, 0x00, 0x00, 0x4f, 0x4c];
    for (var i = 0; i < prefix.length; i++) {
      if (bytes[i] != prefix[i]) return false;
    }
    return bytes[7] == 0x46 && bytes[8] == 0x43 && bytes[9] == 0x00;
  }

  WolfCommonEventParseResult _parseUncompressed(
    Uint8List bytes, {
    required bool hasRouteExtension,
    required bool isCompressed,
  }) {
    if (bytes.length > maxFileBytes) {
      throw const FormatException('CommonEvent.dat exceeds the 64 MiB safety limit.');
    }
    final cursor = _WolfCursor(bytes);
    cursor.expectBytes(const [0x00, 0x57, 0x00, 0x00, 0x4f, 0x4c], 'WOLF magic');
    final versionHeader = cursor.readU1();
    if (versionHeader != 0x00 && versionHeader != 0x55) {
      throw FormatException('Unsupported WOLF version header: 0x${versionHeader.toRadixString(16)}');
    }
    cursor.expectBytes(const [0x46, 0x43, 0x00], 'CommonEvent marker');
    final version = cursor.readU1();
    final count = cursor.readU4();
    if (count > maxRecords) {
      throw FormatException('CommonEvent.dat record count is unreasonable: $count');
    }

    final texts = <WolfCommonEventText>[];
    final eventIds = <int>{};
    for (var eventIndex = 0; eventIndex < count; eventIndex++) {
      cursor.expectU1(0x8e, 'common-event record header');
      final eventId = cursor.readU4();
      if (!eventIds.add(eventId)) throw FormatException('Duplicate common-event id: $eventId');
      cursor.readU1(); // packed condition operator + run condition
      cursor.readU4(); // condition variable
      cursor.readU4(); // condition value
      cursor.readU1(); // numeric argument count
      cursor.readU1(); // string argument count
      final title = cursor.readTString();
      final commandCount = cursor.readU4();
      if (commandCount > maxCommandsPerEvent) {
        throw FormatException('Event $eventId has too many commands: $commandCount');
      }

      for (var commandIndex = 0; commandIndex < commandCount; commandIndex++) {
        final paramCount = cursor.readU1();
        if (paramCount == 0) continue;
        final commandType = cursor.readU4();
        final payloadBytes = paramCount * 4 - 4;
        if (payloadBytes < 0) {
          throw FormatException('Invalid parameter count in event $eventId command $commandIndex');
        }
        cursor.skip(payloadBytes);
        cursor.readU1(); // branch depth
        final stringCount = cursor.readU1();
        for (var stringIndex = 0; stringIndex < stringCount; stringIndex++) {
          final span = cursor.readTStringWithSpan();
          if (commandType == 101 && span.value.trim().isNotEmpty) {
            texts.add(WolfCommonEventText(
              eventId: eventId,
              eventTitle: title,
              commandIndex: commandIndex,
              stringIndex: stringIndex,
              source: span.value,
              byteOffset: span.byteOffset,
              byteLength: span.byteLength,
            ));
          }
        }
        final hasRoute = cursor.readU1();
        if (hasRoute != 0) {
          cursor.skipRoute();
        }
        if (hasRouteExtension) {
          cursor.skipRouteExtension();
        }
      }

      cursor.expectBytes(const [1, 0, 0, 0, 0], 'event metadata marker');
      cursor.readTString(); // memo
      cursor.expectU1(0x8f, 'argument-name separator');
      cursor.readTStringArray(); // argument names
      final modePageCount = cursor.readU4();
      if (modePageCount > 10000) throw const FormatException('Too many argument mode pages.');
      for (var i = 0; i < modePageCount; i++) {
        final mode = cursor.readU1();
        if (mode > 2) throw FormatException('Unknown argument mode: $mode');
      }
      final optionStringPageCount = cursor.readU4();
      if (optionStringPageCount > 10000) throw const FormatException('Too many option-string pages.');
      for (var i = 0; i < optionStringPageCount; i++) {
        cursor.readTStringArray();
      }
      final optionValuePageCount = cursor.readU4();
      if (optionValuePageCount > 10000) throw const FormatException('Too many option-value pages.');
      for (var i = 0; i < optionValuePageCount; i++) {
        cursor.readU4Array();
      }
      cursor.readS4Array();
      cursor.expectU1(0x90, 'color separator');
      cursor.readU4();
      for (var i = 0; i < 100; i++) {
        cursor.readTString();
      }
      cursor.expectU1(0x91, 'self-variable separator');
      cursor.expectBytes(const [1, 0, 0, 0, 0], 'return metadata marker');
      cursor.expectU1(0x92, 'return-name separator');
      cursor.readTString();
      cursor.readU4();
      cursor.expectU1(0x92, 'record terminator');
    }

    // The file-level terminator is >= 0x89; real files use 0x8F/0x90/0x91/0x92
    // depending on the WOLF generation (fenriir MIN_TERMINATOR).
    final footer = cursor.readU1();
    if (footer < 0x89) {
      throw FormatException('Unexpected CommonEvent.dat footer: 0x${footer.toRadixString(16)}');
    }
    if (!cursor.isAtEnd) {
      throw FormatException('Unexpected trailing bytes in CommonEvent.dat (${cursor.remaining} bytes).');
    }
    return WolfCommonEventParseResult(
      versionHeader: versionHeader,
      version: version,
      isCompressed: isCompressed,
      eventCount: count,
      texts: List.unmodifiable(texts),
    );
  }
}

class WolfCommonEventParseResult {
  const WolfCommonEventParseResult({
    required this.versionHeader,
    required this.version,
    required this.isCompressed,
    required this.eventCount,
    required this.texts,
  });
  final int versionHeader;
  final int version;
  final bool isCompressed;
  final int eventCount;
  final List<WolfCommonEventText> texts;
}

class WolfCommonEventText {
  const WolfCommonEventText({
    required this.eventId,
    required this.eventTitle,
    required this.commandIndex,
    required this.stringIndex,
    required this.source,
    required this.byteOffset,
    required this.byteLength,
  });
  final int eventId;
  final String eventTitle;
  final int commandIndex;
  final int stringIndex;
  final String source;
  /// Offset of the four-byte string length prefix in the original file.
  final int byteOffset;
  /// Total original byte span: four-byte length prefix plus string bytes.
  final int byteLength;
  String get locator => 'event:$eventId/command:$commandIndex/string:$stringIndex';
}

class _WolfCursor {
  _WolfCursor(this.bytes);
  final Uint8List bytes;
  int offset = 0;
  int get remaining => bytes.length - offset;
  bool get isAtEnd => offset == bytes.length;

  void _require(int length) {
    if (length < 0 || length > remaining) {
      throw FormatException('Truncated CommonEvent.dat at byte $offset (need $length, have $remaining).');
    }
  }

  int readU1() {
    _require(1);
    return bytes[offset++];
  }

  int readU4() {
    _require(4);
    final value = ByteData.sublistView(bytes, offset, offset + 4).getUint32(0, Endian.little);
    offset += 4;
    return value;
  }

  void skip(int length) {
    _require(length);
    offset += length;
  }

  void expectU1(int expected, String label) {
    final actual = readU1();
    if (actual != expected) {
      throw FormatException('Invalid $label at byte ${offset - 1}: expected 0x${expected.toRadixString(16)}, got 0x${actual.toRadixString(16)}.');
    }
  }

  void expectBytes(List<int> expected, String label) {
    _require(expected.length);
    for (var i = 0; i < expected.length; i++) {
      if (bytes[offset + i] != expected[i]) throw FormatException('Invalid $label at byte $offset.');
    }
    offset += expected.length;
  }

  /// Parses the documented legacy route structure used by WOLF v2/v3.3.
  /// Route records with parameters use a pair of bounded length-prefixed arrays;
  /// parameterless route opcodes carry the fixed three-byte marker.
  void skipRoute() {
    // animation frequency, move speed, move frequency, route mode,
    // behavior flags and route options.
    skip(6);
    final routeCount = readU4();
    if (routeCount > 100000) {
      throw FormatException('WOLF movement route has too many steps: $routeCount');
    }
    for (var i = 0; i < routeCount; i++) {
      final opcode = readU1();
      if (_isParameterlessRouteOpcode(opcode)) {
        expectBytes(const [0, 1, 0], 'parameterless movement-route payload');
      } else {
        final u4Count = readU1();
        if (u4Count > 64) throw FormatException('Movement-route u4 argument count is unreasonable: $u4Count');
        skip(u4Count * 4);
        final u1Count = readU1();
        if (u1Count > 64) throw FormatException('Movement-route u1 argument count is unreasonable: $u1Count');
        skip(u1Count);
      }
    }
  }

  /// WOLF 3.5+ adds an extension-length byte after each command's movement
  /// specification area, even when the command has no movement route.
  /// WOLF 3.5 appends a length-prefixed blob (at most 255 bytes) to every
  /// command; it carries nothing the app writes back, so it is skipped.
  void skipRouteExtension() {
    final extensionLength = readU1();
    skip(extensionLength);
  }

  bool _isParameterlessRouteOpcode(int opcode) {
    return (opcode >= 0x00 && opcode <= 0x14) ||
        (opcode >= 0x16 && opcode <= 0x1b) ||
        (opcode >= 0x20 && opcode <= 0x2b) ||
        (opcode >= 0x30 && opcode <= 0x34) ||
        opcode == 0x38 ||
        opcode == 0x39;
  }

  String readTString() => readTStringWithSpan().value;

  ({String value, int byteOffset, int byteLength}) readTStringWithSpan() {
    final byteOffset = offset;
    final length = readU4();
    if (length > WolfCommonEventParser.maxStringBytes) {
      throw FormatException('WOLF string length exceeds safety limit: $length');
    }
    _require(length);
    final raw = bytes.sublist(offset, offset + length);
    offset += length;
    var end = raw.length;
    while (end > 0 && raw[end - 1] == 0) end--;
    try {
      return (
        value: utf8.decode(raw.sublist(0, end), allowMalformed: false),
        byteOffset: byteOffset,
        byteLength: 4 + length,
      );
    } on FormatException {
      throw FormatException('Invalid UTF-8 WOLF string near byte ${offset - length}. Shift-JIS/CP932 is not supported by this parser.');
    }
  }

  List<String> readTStringArray() {
    final count = readU4();
    if (count > WolfCommonEventParser.maxArrayItems) {
      throw FormatException('WOLF string-array count exceeds safety limit: $count');
    }
    return List.generate(count, (_) => readTString(), growable: false);
  }

  void readU4Array() {
    final count = readU4();
    if (count > WolfCommonEventParser.maxArrayItems) {
      throw FormatException('WOLF integer-array count exceeds safety limit: $count');
    }
    skip(count * 4);
  }

  void readS4Array() {
    final count = readU4();
    if (count > WolfCommonEventParser.maxArrayItems) {
      throw FormatException('WOLF signed-array count exceeds safety limit: $count');
    }
    skip(count * 4);
  }
}

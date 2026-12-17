import 'dart:convert';
import 'dart:typed_data';

import 'package:charset/charset.dart';
import 'package:dart_lz4/dart_lz4.dart';

/// Bounded, read-first parser for WOLF RPG `.mps` map files.
///
/// Layout follows the community Kaitai schemas and fenriir (MIT/WTFPL):
/// 20-byte magic (byte 16 selects UTF-8), u32 version, u8, title string,
/// tileset, width, height, event count, and — from WOLF 3.5 — an explicit
/// unknown/layer pair. WOLF 3.5+ maps LZ4-pack everything after a 25-byte
/// header, so those files are unpacked before parsing.
///
/// Page commands are parsed so message (101) and choice (102) strings can be
/// recorded with their byte spans. Comment (103), SetString (122), sound (140),
/// picture (150), call/label (210/212/213) and database (250) payloads are
/// deliberately skipped: they are resource paths or metadata, and rewriting
/// them breaks the game.
class WolfMpsParser {
  const WolfMpsParser();

  static const int maxFileBytes = 128 * 1024 * 1024;
  static const int maxEvents = 100000;
  static const int maxPages = 1000;
  static const int maxCommands = 100000;
  static const int maxRouteSteps = 100000;
  static const int maxStringBytes = 4 * 1024 * 1024;
  static const int maxMapPixels = 2000 * 2000;

  /// Version from which maps carry an explicit layer count and every command
  /// ends with a length-prefixed blob.
  static const int versionV35 = 0x67;

  /// Command types whose string payloads are player-visible dialogue/choices.
  static const Set<int> translatableCommandTypes = {101, 102};

  WolfMpsParseResult parse(Uint8List bytes) {
    if (bytes.length > maxFileBytes) {
      throw const FormatException('WOLF .mps 文件超过 128 MiB 安全上限。');
    }
    final container = _decodeContainer(bytes);
    final cursor = _MpsCursor(container.bytes);
    cursor.expectBytes(
      const [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x57, 0x4f, 0x4c, 0x46, 0x4d, 0],
      'WOLF .mps magic',
    );
    final versionHeader = cursor.readU1();
    if (versionHeader != 0x00 && versionHeader != 0x55) {
      throw FormatException('Unsupported WOLF .mps version header: 0x${versionHeader.toRadixString(16)}');
    }
    cursor.expectBytes(const [0, 0, 0], '.mps magic2');
    final version = cursor.readU4();
    cursor.readU1(); // unknown2
    final title = cursor.readTString();
    final tileset = cursor.readU4();
    final width = cursor.readU4();
    final height = cursor.readU4();
    final eventCount = cursor.readU4();
    if (width > maxMapPixels || height > maxMapPixels || width * height > maxMapPixels) {
      throw const FormatException('WOLF .mps 地图尺寸超出安全上限。');
    }
    if (eventCount > maxEvents) {
      throw FormatException('WOLF .mps event count is unreasonable: $eventCount');
    }
    final v35 = version >= versionV35;
    int layers;
    if (v35) {
      cursor.readU4(); // unknown4
      layers = cursor.readU4();
      if (layers == 0 || layers > 64) {
        throw FormatException('WOLF .mps layer count is unreasonable: $layers');
      }
    } else {
      layers = 3;
    }

    // UTF-8 maps may signal a missing tile block with a leading 0xFFFFFFFF.
    var hasTiles = true;
    if (versionHeader == 0x55) {
      final at = cursor.offset;
      if (cursor.readU4() == 0xffffffff) {
        hasTiles = false;
      } else {
        cursor.offset = at;
      }
    }
    if (hasTiles) {
      final tileBytes = width * height * layers * 4;
      if (tileBytes < 0 || tileBytes > maxFileBytes) {
        throw const FormatException('WOLF .mps tile block exceeds safety limit.');
      }
      cursor.skip(tileBytes);
    }

    final events = <WolfMpsEvent>[];
    for (var eventIndex = 0; eventIndex < eventCount; eventIndex++) {
      cursor.expectU1(0x6f, 'event header');
      events.add(_readEvent(cursor, v35));
    }
    cursor.expectU1(0x66, '.mps footer');
    if (!cursor.isAtEnd) {
      throw FormatException('Unexpected trailing bytes in WOLF .mps (${cursor.remaining} bytes).');
    }
    return WolfMpsParseResult(
      versionHeader: versionHeader,
      version: version,
      title: title,
      tileset: tileset,
      width: width,
      height: height,
      events: List.unmodifiable(events),
    )..isCompressed = container.isCompressed;
  }

  /// WOLF 3.5+ keeps the first 25 bytes (magic/version/title fields) and packs
  /// the rest: u32 decoded size, u32 encoded size, then a raw LZ4 block.
  /// Expands a WOLF 3.5+ `.mps` container. String offsets returned by [parse]
  /// refer to the expanded buffer, so a caller patching a compressed map must
  /// unpack first and repack after.
  Uint8List unpackContainer(Uint8List bytes) => _decodeContainer(bytes).bytes;

  /// Re-wraps a patched expanded buffer: the first 25 bytes are kept verbatim,
  /// the remainder is LZ4-compressed and the two size fields are rewritten.
  Uint8List repackContainer(Uint8List expanded) {
    if (expanded.length < 25) {
      throw const FormatException('WOLF 3.5+ .mps expanded buffer is too short to repack.');
    }
    const header = 25;
    final tail = Uint8List.fromList(expanded.sublist(header));
    final compressed = lz4Compress(tail);
    return Uint8List.fromList([
      ...expanded.sublist(0, header),
      ..._u32Bytes(tail.length),
      ..._u32Bytes(compressed.length),
      ...compressed,
    ]);
  }

  static List<int> _u32Bytes(int value) => [
        value & 0xff,
        (value >> 8) & 0xff,
        (value >> 16) & 0xff,
        (value >> 24) & 0xff,
      ];

  ({Uint8List bytes, bool isCompressed}) _decodeContainer(Uint8List bytes) {
    if (bytes.length < 33) return (bytes: bytes, isCompressed: false);
    if (bytes[10] != 0x57 || bytes[11] != 0x4f || bytes[12] != 0x4c || bytes[13] != 0x46) {
      return (bytes: bytes, isCompressed: false);
    }
    final version = ByteData.sublistView(bytes, 20, 24).getUint32(0, Endian.little);
    if (version < 0x65) return (bytes: bytes, isCompressed: false);
    const header = 25;
    final headerView = ByteData.sublistView(bytes, header, header + 8);
    final expandedSize = headerView.getUint32(0, Endian.little);
    final compressedSize = headerView.getUint32(4, Endian.little);
    if (compressedSize != bytes.length - header - 8) {
      return (bytes: bytes, isCompressed: false);
    }
    if (expandedSize == 0 || expandedSize > maxFileBytes - header) {
      throw const FormatException('WOLF 3.5+ .mps expanded size is invalid or exceeds the safety limit.');
    }
    final tail = lz4Decompress(
      bytes.sublist(header + 8),
      decompressedSize: expandedSize,
    );
    if (tail.length != expandedSize) {
      throw const FormatException('WOLF 3.5+ .mps LZ4 output size mismatch.');
    }
    return (
      bytes: Uint8List.fromList([...bytes.sublist(0, header), ...tail]),
      isCompressed: true,
    );
  }

  WolfMpsEvent _readEvent(_MpsCursor cursor, bool v35) {
    cursor.expectBytes(const [0x39, 0x30, 0, 0], 'event magic');
    final eventId = cursor.readU4();
    final title = cursor.readTString();
    final mapX = cursor.readU4();
    final mapY = cursor.readU4();
    final pageCount = cursor.readU4();
    if (pageCount > maxPages) {
      throw FormatException('WOLF .mps event $eventId has too many pages: $pageCount');
    }
    cursor.expectBytes(const [0, 0, 0, 0], 'event separator');
    final pages = <WolfMpsPage>[];
    for (var pageIndex = 0; pageIndex < pageCount; pageIndex++) {
      cursor.expectU1(0x79, 'page header');
      pages.add(_readPage(cursor, eventId, pageIndex, v35));
    }
    cursor.expectU1(0x70, 'event footer');
    return WolfMpsEvent(
      eventId: eventId,
      title: title,
      mapX: mapX,
      mapY: mapY,
      pages: List.unmodifiable(pages),
    );
  }

  WolfMpsPage _readPage(_MpsCursor cursor, int eventId, int pageIndex, bool v35) {
    cursor.readU4(); // unknown1
    final graphicFilename = cursor.readTString();
    final graphicRow = cursor.readU1();
    final graphicCol = cursor.readU1();
    final graphicOpacity = cursor.readU1();
    final graphicDisplayType = cursor.readU1();
    // Conditions: 1 flag byte + 4 operator bytes + 4 magic numbers + 4 values.
    cursor.skip(1 + 4 + 16 + 16);
    // Movement: 4 bytes, then flags + route flags.
    cursor.skip(4 + 1 + 1);
    final routeCount = cursor.readU4();
    if (routeCount > maxRouteSteps) {
      throw FormatException('WOLF .mps event $eventId page $pageIndex has too many route steps: $routeCount');
    }
    for (var i = 0; i < routeCount; i++) {
      _readRouteStep(cursor);
    }
    final commandCount = cursor.readU4();
    if (commandCount > maxCommands) {
      throw FormatException('WOLF .mps event $eventId page $pageIndex has too many commands: $commandCount');
    }
    final commands = <WolfMpsCommand>[];
    for (var commandIndex = 0; commandIndex < commandCount; commandIndex++) {
      commands.add(_readCommand(cursor, eventId, pageIndex, commandIndex, v35));
    }
    final features = cursor.readU4();
    cursor.readU1(); // shadow graphic id
    cursor.readU1(); // collision width
    cursor.readU1(); // collision height
    if (features > 3) cursor.readU1(); // page transfer
    cursor.expectU1(0x7a, 'page footer');
    return WolfMpsPage(
      graphicFilename: graphicFilename,
      graphicRow: graphicRow,
      graphicCol: graphicCol,
      graphicOpacity: graphicOpacity,
      graphicDisplayType: graphicDisplayType,
      commands: List.unmodifiable(commands),
    );
  }

  /// A route step: u8 id, u8 count, count u32 args, then 0x01 0x00.
  void _readRouteStep(_MpsCursor cursor) {
    cursor.readU1();
    final count = cursor.readU1();
    cursor.skip(count * 4);
    cursor.expectBytes(const [0x01, 0x00], 'route step terminator');
  }

  void _readMoveRoute(_MpsCursor cursor) {
    cursor.skip(5); // unknown block
    cursor.readU1(); // flags
    final count = cursor.readU4();
    if (count > maxRouteSteps) {
      throw FormatException('WOLF .mps move route has too many steps: $count');
    }
    for (var i = 0; i < count; i++) {
      _readRouteStep(cursor);
    }
  }

  WolfMpsCommand _readCommand(
    _MpsCursor cursor,
    int eventId,
    int pageIndex,
    int commandIndex,
    bool v35,
  ) {
    final stored = cursor.readU1();
    if (stored == 0) {
      throw FormatException(
        'Invalid command argument count in WOLF .mps event $eventId page $pageIndex command $commandIndex',
      );
    }
    final argCount = stored - 1;
    final commandType = cursor.readU4();
    cursor.skip(argCount * 4);
    cursor.readU1(); // indent
    final stringCount = cursor.readU1();
    if (stringCount > 1000) {
      throw FormatException('WOLF .mps command string count is unreasonable: $stringCount');
    }
    final strings = <WolfMpsString>[];
    for (var stringIndex = 0; stringIndex < stringCount; stringIndex++) {
      strings.add(cursor.readTStringWithSpan(
        eventId: eventId,
        pageIndex: pageIndex,
        commandIndex: commandIndex,
        stringIndex: stringIndex,
      ));
    }
    final terminator = cursor.readU1();
    if (terminator != 0x00 && terminator != 0x01) {
      throw FormatException(
        'Invalid command terminator in WOLF .mps event $eventId page $pageIndex command $commandIndex',
      );
    }
    // A route follows when the terminator says so, or for the Move command.
    if (terminator == 0x01 || commandType == 201) {
      _readMoveRoute(cursor);
    }
    if (v35) {
      final blobSize = cursor.readU1();
      cursor.skip(blobSize);
    }
    return WolfMpsCommand(
      commandIndex: commandIndex,
      commandType: commandType,
      strings: List.unmodifiable(strings),
      paramCount: argCount + 1,
    );
  }
}

class WolfMpsParseResult {
  WolfMpsParseResult({
    required this.versionHeader,
    required this.version,
    required this.title,
    required this.tileset,
    required this.width,
    required this.height,
    required this.events,
  });

  final int versionHeader;
  final int version;
  final String title;
  final int tileset;
  final int width;
  final int height;
  final List<WolfMpsEvent> events;

  /// True when the file used the WOLF 3.5+ LZ4 container. String byte offsets
  /// are then relative to the *expanded* buffer, not to the bytes on disk, so
  /// write-back has to patch the expanded stream and recompress it.
  bool isCompressed = false;

  Iterable<WolfMpsString> get strings sync* {
    for (final event in events) {
      for (final page in event.pages) {
        for (final command in page.commands) {
          if (!WolfMpsParser.translatableCommandTypes.contains(command.commandType)) continue;
          yield* command.strings;
        }
      }
    }
  }
}

class WolfMpsEvent {
  const WolfMpsEvent({
    required this.eventId,
    required this.title,
    required this.mapX,
    required this.mapY,
    required this.pages,
  });

  final int eventId;
  final String title;
  final int mapX;
  final int mapY;
  final List<WolfMpsPage> pages;
}

class WolfMpsPage {
  const WolfMpsPage({
    required this.graphicFilename,
    required this.graphicRow,
    required this.graphicCol,
    required this.graphicOpacity,
    required this.graphicDisplayType,
    required this.commands,
  });

  final String graphicFilename;
  final int graphicRow;
  final int graphicCol;
  final int graphicOpacity;
  final int graphicDisplayType;
  final List<WolfMpsCommand> commands;
}

class WolfMpsCommand {
  const WolfMpsCommand({
    required this.commandIndex,
    required this.commandType,
    required this.strings,
    required this.paramCount,
  });

  final int commandIndex;
  final int commandType;
  final List<WolfMpsString> strings;
  final int paramCount;
}

class WolfMpsString {
  const WolfMpsString({
    required this.eventId,
    required this.pageIndex,
    required this.commandIndex,
    required this.stringIndex,
    required this.source,
    required this.byteOffset,
    required this.byteLength,
  });

  final int eventId;
  final int pageIndex;
  final int commandIndex;
  final int stringIndex;
  final String source;
  /// Offset of the four-byte string length prefix in the original file.
  final int byteOffset;
  /// Total byte span: four-byte length prefix plus the length bytes.
  final int byteLength;

  String get locator => 'event:$eventId/page:$pageIndex/command:$commandIndex/string:$stringIndex';
}

class _MpsCursor {
  _MpsCursor(this.bytes);
  final Uint8List bytes;
  int offset = 0;

  int get remaining => bytes.length - offset;
  bool get isAtEnd => offset >= bytes.length;

  void require(int count) {
    if (count < 0 || offset + count > bytes.length) {
      throw FormatException('Truncated WOLF .mps at byte $offset (need $count, have $remaining).');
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

  void skip(int count) {
    require(count);
    offset += count;
  }

  void expectU1(int expected, String label) {
    final actual = readU1();
    if (actual != expected) {
      throw FormatException(
        'Invalid $label at byte ${offset - 1}: expected 0x${expected.toRadixString(16)}, got 0x${actual.toRadixString(16)}.',
      );
    }
  }

  void expectBytes(List<int> expected, String label) {
    require(expected.length);
    for (var i = 0; i < expected.length; i++) {
      if (bytes[offset + i] != expected[i]) {
        throw FormatException('Invalid $label at byte ${offset + i}.');
      }
    }
    offset += expected.length;
  }

  String readTString() => readTStringWithSpan().source;

  WolfMpsString readTStringWithSpan({
    int eventId = 0,
    int pageIndex = 0,
    int commandIndex = 0,
    int stringIndex = 0,
  }) {
    final byteOffset = offset;
    final length = readU4();
    if (length == 0) {
      throw FormatException('Zero-length WOLF .mps string near byte $byteOffset.');
    }
    if (length > WolfMpsParser.maxStringBytes) {
      throw FormatException('WOLF .mps string length exceeds safety limit: $length');
    }
    require(length);
    final end = offset + length;
    final raw = bytes.sublist(offset, end);
    offset = end;
    final payload = raw.last == 0 ? raw.sublist(0, raw.length - 1) : raw;
    if (payload.contains(0)) {
      throw FormatException('Embedded NUL in WOLF .mps string near byte $byteOffset.');
    }
    String value;
    try {
      value = utf8.decode(payload, allowMalformed: false);
    } on FormatException {
      value = _decodeShiftJis(payload, byteOffset);
    }
    return WolfMpsString(
      eventId: eventId,
      pageIndex: pageIndex,
      commandIndex: commandIndex,
      stringIndex: stringIndex,
      source: value,
      byteOffset: byteOffset,
      byteLength: 4 + length,
    );
  }

  String _decodeShiftJis(List<int> payload, int at) {
    try {
      return shiftJis.decode(payload);
    } on FormatException {
      throw FormatException('Invalid WOLF .mps string near byte $at.');
    }
  }
}

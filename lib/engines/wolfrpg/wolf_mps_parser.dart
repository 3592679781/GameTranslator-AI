import 'dart:convert';
import 'dart:typed_data';

import 'package:charset/charset.dart';

/// Bounded, read-first parser for WOLF RPG `.mps` map files.
///
/// Only the file header, event list, page headers and event-command streams
/// are interpreted; tile pixel data is skipped by length. Strings are decoded
/// as UTF-8 or Shift-JIS/CP932 depending on the version header. The parser
/// records each command string's byte span so a future write-back can splice
/// only the string payloads and leave every other record unchanged.
///
/// The format follows the community Kaitai schema
/// (djytw/wolf-rpg-formats, MIT); this is an independent Dart implementation.
class WolfMpsParser {
  const WolfMpsParser();

  static const int maxFileBytes = 128 * 1024 * 1024;
  static const int maxEvents = 100000;
  static const int maxPages = 1000;
  static const int maxCommands = 100000;
  static const int maxRouteSteps = 100000;
  static const int maxStringBytes = 4 * 1024 * 1024;
  static const int maxMapPixels = 2000 * 2000;

  WolfMpsParseResult parse(Uint8List bytes) {
    if (bytes.length > maxFileBytes) {
      throw const FormatException('WOLF .mps 文件超过 128 MiB 安全上限。');
    }
    final cursor = _MpsCursor(bytes);
    cursor.expectBytes(
      const [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x57, 0x4f, 0x4c, 0x46, 0x4d, 0],
      'WOLF .mps magic',
    );
    final versionHeader = cursor.readU1();
    if (versionHeader != 0x00 && versionHeader != 0x55) {
      throw FormatException('Unsupported WOLF .mps version header: 0x${versionHeader.toRadixString(16)}');
    }
    cursor.expectBytes(const [0, 0, 0], '.mps magic2');
    cursor.readU4(); // unknown1 (always 0x64)
    final version = cursor.readU1();
    if (version != 0x65 && version != 0x66) {
      throw FormatException('Unsupported WOLF .mps version: 0x${version.toRadixString(16)}');
    }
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

    // Skip the map pixel block: first_pixel u4 then width*height*12-4 bytes
    // (unless the map is absent, signalled by first_pixel == 0xffffffff).
    final firstPixel = cursor.readU4();
    if (firstPixel != 0xffffffff) {
      cursor.skip(width * height * 12 - 4);
    }

    final events = <WolfMpsEvent>[];
    for (var eventIndex = 0; eventIndex < eventCount; eventIndex++) {
      events.add(_readEvent(cursor, eventIndex));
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
    );
  }

  WolfMpsEvent _readEvent(_MpsCursor cursor, int eventIndex) {
    cursor.expectU1(0x6f, 'event header');
    cursor.expectU4(0x3039, 'event header2');
    final eventId = cursor.readU4();
    final title = cursor.readTString();
    final mapX = cursor.readU4();
    final mapY = cursor.readU4();
    final pageCount = cursor.readU4();
    if (pageCount > maxPages) {
      throw FormatException('WOLF .mps event $eventId has too many pages: $pageCount');
    }
    cursor.expectU4(0, 'event separator');
    final pages = <WolfMpsPage>[];
    for (var pageIndex = 0; pageIndex < pageCount; pageIndex++) {
      pages.add(_readPage(cursor, eventId, pageIndex));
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

  WolfMpsPage _readPage(_MpsCursor cursor, int eventId, int pageIndex) {
    cursor.expectU1(0x79, 'page header');
    final graphicChipId = cursor.readU4();
    final graphicFilename = cursor.readTString();
    final graphicRow = cursor.readU1();
    final graphicCol = cursor.readU1();
    final graphicOpacity = cursor.readU1();
    final graphicDisplayType = cursor.readU1();
    final triggerCondition = cursor.readU1();
    // 4 × (operator b4 + enabled b4) = 4 bytes.
    cursor.skip(4);
    // 4 × magic_number u4 = 16 bytes.
    cursor.skip(16);
    // 4 × s4 = 16 bytes.
    cursor.skip(16);
    _readRoute(cursor);
    final commandCount = cursor.readU4();
    if (commandCount > maxCommands) {
      throw FormatException('WOLF .mps event $eventId page $pageIndex has too many commands: $commandCount');
    }
    final commands = <WolfMpsCommand>[];
    for (var commandIndex = 0; commandIndex < commandCount; commandIndex++) {
      commands.add(_readCommand(cursor, eventId, pageIndex, commandIndex));
    }
    cursor.expectU4(3, 'page unknown3');
    cursor.skip(1); // shadow graphic id
    cursor.skip(1); // range extension x
    cursor.skip(1); // range extension y
    cursor.expectU1(0x7a, 'page footer');
    return WolfMpsPage(
      graphicChipId: graphicChipId,
      graphicFilename: graphicFilename,
      graphicRow: graphicRow,
      graphicCol: graphicCol,
      graphicOpacity: graphicOpacity,
      graphicDisplayType: graphicDisplayType,
      triggerCondition: triggerCondition,
      commands: List.unmodifiable(commands),
    );
  }

  void _readRoute(_MpsCursor cursor) {
    cursor.skip(4); // animation frequency, move speed, move frequency, mode
    cursor.skip(1); // behavior options
    cursor.skip(1); // route options
    final routeLength = cursor.readU4();
    if (routeLength > maxRouteSteps) {
      throw FormatException('WOLF .mps movement route has too many steps: $routeLength');
    }
    for (var i = 0; i < routeLength; i++) {
      _readRouteStep(cursor);
    }
  }

  void _readRouteStep(_MpsCursor cursor) {
    final opcode = cursor.readU1();
    if (_isParameterlessRouteOpcode(opcode)) {
      cursor.expectBytes(const [0, 1, 0], 'parameterless movement-route payload');
      return;
    }
    // General route step: u4_arg_len u1 + u4×N + u1_arg_len u1 + u1×N.
    final u4Count = cursor.readU1();
    if (u4Count > 64) {
      throw FormatException('Movement-route u4 argument count is unreasonable: $u4Count');
    }
    cursor.skip(u4Count * 4);
    final u1Count = cursor.readU1();
    if (u1Count > 64) {
      throw FormatException('Movement-route u1 argument count is unreasonable: $u1Count');
    }
    cursor.skip(u1Count);
  }

  bool _isParameterlessRouteOpcode(int opcode) {
    // 0x00-0x14 移动/朝向，0x16-0x1b 转向/朝向随机，0x20-0x29 动画开关，
    // 0x30-0x34 半格/整格/图案，0x38-0x39 图案4/5。0x2a/0x2b 未定义，
    // 0x2c-0x2f（set_graphic/opacity/sound/wait）与 0x35-0x37（approach/add）
    // 都带参数，走 general 分支。
    return (opcode >= 0x00 && opcode <= 0x14) ||
        (opcode >= 0x16 && opcode <= 0x1b) ||
        (opcode >= 0x20 && opcode <= 0x29) ||
        (opcode >= 0x30 && opcode <= 0x34) ||
        opcode == 0x38 ||
        opcode == 0x39;
  }

  WolfMpsCommand _readCommand(
    _MpsCursor cursor,
    int eventId,
    int pageIndex,
    int commandIndex,
  ) {
    final paramCount = cursor.readU1();
    if (paramCount == 0) {
      return WolfMpsCommand(
        commandIndex: commandIndex,
        commandType: null,
        strings: const [],
        paramCount: 0,
      );
    }
    final commandType = cursor.readU4();
    // parameter block: param_count * 4 - 4 bytes.
    final payloadBytes = paramCount * 4 - 4;
    if (payloadBytes < 0) {
      throw FormatException('Invalid parameter count in WOLF .mps event $eventId page $pageIndex command $commandIndex');
    }
    cursor.skip(payloadBytes);
    cursor.skip(1); // branch depth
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
    final haveRoute = cursor.readU1();
    if (haveRoute != 0) {
      _readRoute(cursor);
    }
    return WolfMpsCommand(
      commandIndex: commandIndex,
      commandType: commandType,
      strings: List.unmodifiable(strings),
      paramCount: paramCount,
    );
  }
}

class WolfMpsParseResult {
  const WolfMpsParseResult({
    required this.versionHeader,
    required this.version,
    required this.title,
    required this.tileset,
    required this.width,
    required this.height,
    required this.events,
  });

  /// Command types whose string payloads are player-visible dialogue/choices
  /// and therefore safe to translate. Everything else — 103 comment, 106
  /// debug, 122 SetString (often a file path), 150 Picture (image path),
  /// 210/212/213 call/label, 250 database operation — carries metadata or
  /// resource paths that must NOT be rewritten.
  /// Reference: WolfTL README command table and linguagacha WolfRPG skill.
  static const Set<int> translatableCommandTypes = {101, 102};

  final int versionHeader;
  final int version;
  final String title;
  final int tileset;
  final int width;
  final int height;
  final List<WolfMpsEvent> events;

  Iterable<WolfMpsString> get strings sync* {
    for (final event in events) {
      for (final page in event.pages) {
        for (final command in page.commands) {
          if (!translatableCommandTypes.contains(command.commandType)) continue;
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
    required this.graphicChipId,
    required this.graphicFilename,
    required this.graphicRow,
    required this.graphicCol,
    required this.graphicOpacity,
    required this.graphicDisplayType,
    required this.triggerCondition,
    required this.commands,
  });

  final int graphicChipId;
  final String graphicFilename;
  final int graphicRow;
  final int graphicCol;
  final int graphicOpacity;
  final int graphicDisplayType;
  final int triggerCondition;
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
  final int? commandType;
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
      throw FormatException('Invalid $label at byte ${offset - 1}: expected 0x${expected.toRadixString(16)}, got 0x${actual.toRadixString(16)}.');
    }
  }

  void expectU4(int expected, String label) {
    final actual = readU4();
    if (actual != expected) {
      throw FormatException('Invalid $label at byte ${offset - 4}: expected 0x${expected.toRadixString(16)}, got 0x${actual.toRadixString(16)}.');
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
    if (length > WolfMpsParser.maxStringBytes) {
      throw FormatException('WOLF .mps string length exceeds safety limit: $length');
    }
    require(length);
    final end = offset + length;
    if (bytes[end - 1] != 0) {
      throw FormatException('Unterminated WOLF .mps string near byte $offset.');
    }
    final raw = bytes.sublist(offset, end - 1);
    offset = end;
    if (raw.contains(0)) {
      throw FormatException('Embedded NUL in WOLF .mps string near byte ${offset - length}.');
    }
    String value;
    try {
      value = utf8.decode(raw, allowMalformed: false);
    } on FormatException {
      try {
        value = shiftJis.decode(raw);
      } on FormatException {
        throw FormatException('Invalid WOLF .mps string near byte ${offset - length}.');
      }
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
}

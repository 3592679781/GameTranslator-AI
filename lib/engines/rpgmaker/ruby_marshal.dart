import 'dart:convert';
import 'dart:typed_data';

import 'package:charset/charset.dart';

/// Bounded pure-Dart reader for Ruby Marshal 4.8 streams used by RPG Maker
/// XP/VX/VX Ace data files (.rxdata, .rvdata, .rvdata2).
///
/// The reader never instantiates Ruby objects and never executes code. Every
/// node keeps its exact byte span in the original stream so a rebuild can
/// splice only changed string payloads and leave all other records untouched.
class RubyMarshalDocument {
  RubyMarshalDocument._(this.bytes, this.root);

  final Uint8List bytes;
  final MarshalNode root;

  static const int maxFileBytes = 64 * 1024 * 1024;
  static const int maxDepth = 64;
  static const int maxItems = 2000000;
  static const int maxIvars = 10000;
  static const int maxBignumWords = 64;

  static RubyMarshalDocument parse(Uint8List bytes) {
    if (bytes.length > maxFileBytes) {
      throw const FormatException('Ruby Marshal 文件超过 64 MiB 安全上限。');
    }
    if (bytes.length < 2 || bytes[0] != 4 || bytes[1] != 8) {
      throw const FormatException('不是受支持的 Ruby Marshal 4.8 数据。');
    }
    final reader = _MarshalReader(bytes)..offset = 2;
    final root = reader.readValue(0);
    if (!reader.isAtEnd) {
      throw FormatException('Ruby Marshal 尾部存在 ${reader.remaining} 字节未消费数据。');
    }
    return RubyMarshalDocument._(bytes, root);
  }

  /// Walks all translatable string nodes with their stable locator.
  ///
  /// A Ruby object can appear at several paths through the link table. The
  /// first path wins; use [stringReferenceCounts] to detect shared nodes.
  Map<String, MarshalNode> collectStrings() {
    final result = <String, MarshalNode>{};
    final seen = Set<MarshalNode>.identity();
    _walk(root, r'$', result, seen);
    return result;
  }

  /// Counts how many paths resolve to each string node, including link-table
  /// aliases. A count above one means editing the node changes every alias.
  Map<MarshalNode, int> stringReferenceCounts() {
    final counts = <MarshalNode, int>{};
    final visited = Set<MarshalNode>.identity();
    _countReferences(root, counts, visited);
    return counts;
  }

  void _countReferences(
    MarshalNode node,
    Map<MarshalNode, int> counts,
    Set<MarshalNode> visited,
  ) {
    if (node.kind == MarshalKind.string) {
      counts[node] = (counts[node] ?? 0) + 1;
      return;
    }
    if (!visited.add(node)) return;
    if (node.kind == MarshalKind.object) {
      final ivars = node.ivars;
      if (ivars != null) {
        for (final value in ivars.values) {
          _countReferences(value, counts, visited);
        }
      }
      return;
    }
    if (node.kind == MarshalKind.array) {
      final items = node.items;
      if (items != null) {
        for (final item in items) {
          _countReferences(item, counts, visited);
        }
      }
      return;
    }
    if (node.kind == MarshalKind.hash) {
      final entries = node.entries;
      if (entries != null) {
        for (final entry in entries) {
          _countReferences(entry.value, counts, visited);
        }
      }
      final defaultValue = node.defaultValue;
      if (defaultValue != null) {
        _countReferences(defaultValue, counts, visited);
      }
    }
  }

  void _walk(
    MarshalNode node,
    String path,
    Map<String, MarshalNode> out,
    Set<MarshalNode> seen,
  ) {
    if (!seen.add(node)) return;
    final target = node.linkTarget;
    if (target != null) {
      // A link-table reference is its own path to the same object. Record it
      // so callers can see every alias of a shared string.
      if (target.kind == MarshalKind.string) {
        out[path] = target;
      } else {
        _walk(target, path, out, seen);
      }
      return;
    }
    if (node.kind == MarshalKind.string) {
      out[path] = node;
      return;
    }
    if (node.kind == MarshalKind.object) {
      final ivars = node.ivars;
      if (ivars != null) {
        for (final entry in ivars.entries) {
          _walk(entry.value, '$path.${entry.key}', out, seen);
        }
      }
      return;
    }
    if (node.kind == MarshalKind.array) {
      final items = node.items;
      if (items != null) {
        for (var i = 0; i < items.length; i++) {
          _walk(items[i], '$path[$i]', out, seen);
        }
      }
      return;
    }
    if (node.kind == MarshalKind.hash) {
      final entries = node.entries;
      if (entries != null) {
        for (final entry in entries) {
          _walk(entry.value, '$path{${_keyPath(entry.key)}}', out, seen);
        }
      }
      final defaultValue = node.defaultValue;
      if (defaultValue != null) {
        _walk(defaultValue, '$path{default}', out, seen);
      }
    }
  }

  String _keyPath(MarshalNode key) {
    switch (key.kind) {
      case MarshalKind.fixnum:
        return '${key.intValue}';
      case MarshalKind.symbol:
        return ':${key.text}';
      case MarshalKind.string:
        return '"${key.text?.replaceAll('"', r'\"')}"';
      default:
        return '?${key.kind.name}';
    }
  }

  /// Applies translated strings and returns the rebuilt stream.
  ///
  /// Each [MarshalStringEdit] targets a node obtained from [collectStrings].
  /// The node's original text must equal [MarshalStringEdit.source].
  Uint8List rebuild(List<MarshalStringEdit> edits) {
    if (edits.isEmpty) return Uint8List.fromList(bytes);
    final byNode = <MarshalNode, MarshalStringEdit>{};
    for (final edit in edits) {
      if (byNode.containsKey(edit.node)) {
        throw const FormatException('同一 Ruby Marshal 字符串节点被重复修改。');
      }
      final node = edit.node;
      if (node.kind != MarshalKind.string || node.text != edit.source) {
        throw FormatException('Ruby Marshal 原文已变化，拒绝覆盖：${node.locatorHint ?? node.start}');
      }
      byNode[node] = edit;
    }
    final patches = <_Patch>[];
    for (final edit in edits) {
      final node = edit.node;
      final dataEnd = node.stringDataEnd;
      if (dataEnd == null) {
        throw const FormatException('Ruby Marshal 字符串节点缺少数据区间。');
      }
      final encoded = _encodeText(edit.target, node.encoding);
      final payload = <int>[
        ...MarshalCodec.writeLong(encoded.length),
        ...encoded,
      ];
      // Replace from the length prefix (right after the '"' tag) through the
      // original payload, so a changed length cannot leave stale bytes behind.
      patches.add(_Patch(node.start + 1, dataEnd, payload));
    }
    patches.sort((a, b) => b.start.compareTo(a.start));
    var previousStart = bytes.length + 1;
    final output = <int>[...bytes];
    for (final patch in patches) {
      if (patch.end > previousStart) {
        throw const FormatException('Ruby Marshal 字符串区间重叠。');
      }
      output.replaceRange(patch.start, patch.end, patch.bytes);
      previousStart = patch.start;
    }
    return Uint8List.fromList(output);
  }

  static List<int> _encodeText(String text, String encoding) {
    switch (encoding) {
      case 'utf-8':
        return utf8.encode(text);
      case 'shift_jis':
        final encoded = shiftJis.encode(text);
        if (shiftJis.decode(encoded) != text) {
          throw const FormatException('译文包含 Shift-JIS/CP932 无法表示的字符。');
        }
        return encoded;
      case 'gbk':
        final encoded = gbk.encode(text);
        if (gbk.decode(encoded) != text) {
          throw const FormatException('译文包含 GBK 无法表示的字符。');
        }
        return encoded;
      default:
        throw const FormatException('该字符串为二进制编码，拒绝写入译文。');
    }
  }
}

class MarshalStringEdit {
  const MarshalStringEdit({required this.node, required this.source, required this.target});
  final MarshalNode node;
  final String source;
  final String target;
}

class _Patch {
  _Patch(this.start, this.end, this.bytes);
  final int start;
  final int end;
  final List<int> bytes;
}

enum MarshalKind {
  nilValue,
  trueValue,
  falseValue,
  fixnum,
  float,
  bignum,
  symbol,
  string,
  array,
  hash,
  object,
}

class MarshalHashEntry {
  MarshalHashEntry(this.key, this.value);
  final MarshalNode key;
  final MarshalNode value;
}

/// A parsed node. Only strings and objects carry decoded data; the rest is
/// kept for structural checks and traversal.
class MarshalNode {
  MarshalNode(this.kind, this.start, this.end);

  final MarshalKind kind;
  final int start;
  final int end;

  int? intValue;
  String? text;
  String encoding = 'binary';
  int? stringDataStart;
  int? stringDataEnd;
  String? className;
  Map<String, MarshalNode>? ivars;
  List<MarshalNode>? items;
  List<MarshalHashEntry>? entries;
  MarshalNode? defaultValue;
  MarshalNode? linkTarget;
  int? locatorHint;
}

class MarshalCodec {
  static List<int> writeLong(int value) {
    if (value == 0) return const [0];
    if (value > 0 && value < 123) return [value + 5];
    if (value < 0 && value > -124) return [(value - 5) & 0xff];
    final out = <int>[];
    var current = value;
    while (current != 0 && current != -1) {
      out.add(current & 0xff);
      current >>= 8;
    }
    out.insert(0, value > 0 ? out.length : (-out.length) & 0xff);
    return out;
  }
}

class _MarshalReader {
  _MarshalReader(this.bytes);
  final Uint8List bytes;
  int offset = 0;

  int get remaining => bytes.length - offset;
  bool get isAtEnd => offset >= bytes.length;

  final List<MarshalNode> _objects = [];
  final List<String> _symbols = [];

  int readU1() {
    if (offset >= bytes.length) throw const FormatException('Ruby Marshal 数据被截断。');
    return bytes[offset++];
  }

  Uint8List readBytes(int length) {
    if (length < 0 || offset + length > bytes.length) {
      throw FormatException('Ruby Marshal 数据被截断（需要 $length 字节）。');
    }
    final result = Uint8List.sublistView(bytes, offset, offset + length);
    offset += length;
    return result;
  }

  int readLong() {
    final first = readU1();
    final signed = first >= 128 ? first - 256 : first;
    if (signed == 0) return 0;
    if (signed > 4) return signed - 5;
    if (signed < -4) return signed + 5;
    if (signed > 0) {
      if (signed > 4) throw const FormatException('Ruby Marshal 整数长度无效。');
      var value = 0;
      for (var i = 0; i < signed; i++) {
        value |= readU1() << (8 * i);
      }
      return value;
    }
    final count = -signed;
    var value = -1;
    for (var i = 0; i < count; i++) {
      value &= ~(0xff << (8 * i));
      value |= readU1() << (8 * i);
    }
    return value;
  }

  MarshalNode readValue(int depth) {
    if (depth > RubyMarshalDocument.maxDepth) {
      throw const FormatException('Ruby Marshal 嵌套层级过深。');
    }
    final tag = readU1();
    switch (tag) {
      case 0x30:
        return MarshalNode(MarshalKind.nilValue, offset - 1, offset);
      case 0x54:
        return MarshalNode(MarshalKind.trueValue, offset - 1, offset);
      case 0x46:
        return MarshalNode(MarshalKind.falseValue, offset - 1, offset);
      case 0x69:
        final start = offset - 1;
        final value = readLong();
        return MarshalNode(MarshalKind.fixnum, start, offset)..intValue = value;
      case 0x66:
        return _readFloat();
      case 0x6c:
        return _readBignum();
      case 0x3a:
        return _readSymbolNode();
      case 0x3b:
        return _readSymbolLink();
      case 0x40:
        return _readObjectLink();
      case 0x22:
        return _readString(null);
      case 0x49:
        return _readIvar(depth);
      case 0x5b:
        return _readArray(depth);
      case 0x7b:
      case 0x7d:
        return _readHash(depth, hasDefault: tag == 0x7d);
      case 0x6f:
        return _readObject(depth);
      case 0x2f:
      case 0x75:
      case 0x55:
      case 0x53:
      case 0x65:
      case 0x64:
      case 0x63:
      case 0x6d:
        throw FormatException(
          'Ruby Marshal 记录类型 0x${tag.toRadixString(16)} 尚未支持安全解析，已拒绝写回。',
        );
      default:
        throw FormatException('未知的 Ruby Marshal 记录类型：0x${tag.toRadixString(16)}');
    }
  }

  MarshalNode _readFloat() {
    final start = offset - 1;
    final raw = readBytes(readLong());
    final node = MarshalNode(MarshalKind.float, start, offset)
      ..text = ascii.decode(raw, allowInvalid: true);
    _objects.add(node);
    return node;
  }

  MarshalNode _readBignum() {
    final start = offset - 1;
    final sign = readU1();
    if (sign != 0x2b && sign != 0x2d) {
      throw const FormatException('Ruby Marshal Bignum 符号无效。');
    }
    final words = readLong();
    if (words < 0 || words > RubyMarshalDocument.maxBignumWords) {
      throw FormatException('Ruby Marshal Bignum 长度无效：$words');
    }
    readBytes(words * 2);
    final node = MarshalNode(MarshalKind.bignum, start, offset);
    _objects.add(node);
    return node;
  }

  String _readSymbolName() {
    final tag = readU1();
    if (tag == 0x3a) {
      final name = utf8.decode(readBytes(readLong()), allowMalformed: true);
      _symbols.add(name);
      return name;
    }
    if (tag == 0x3b) {
      final index = readLong();
      if (index < 0 || index >= _symbols.length) {
        throw FormatException('Ruby Marshal 符号链接无效：$index');
      }
      return _symbols[index];
    }
    if (tag == 0x49) {
      final innerTag = readU1();
      if (innerTag != 0x3a) {
        throw const FormatException('Ruby Marshal 符号编码包装格式错误。');
      }
      final name = utf8.decode(readBytes(readLong()), allowMalformed: true);
      _symbols.add(name);
      final count = readLong();
      if (count < 0 || count > 4) {
        throw FormatException('Ruby Marshal 符号实例变量数量无效：$count');
      }
      for (var i = 0; i < count; i++) {
        _readSymbolName();
        readValue(1);
      }
      return name;
    }
    throw FormatException('Ruby Marshal 符号格式错误：0x${tag.toRadixString(16)}');
  }

  MarshalNode _readSymbolNode() {
    // The ':' tag byte was already consumed by readValue.
    final start = offset - 1;
    final name = utf8.decode(readBytes(readLong()), allowMalformed: true);
    _symbols.add(name);
    return MarshalNode(MarshalKind.symbol, start, offset)..text = name;
  }

  MarshalNode _readSymbolLink() {
    final start = offset - 1;
    final index = readLong();
    if (index < 0 || index >= _symbols.length) {
      throw FormatException('Ruby Marshal 符号链接无效：$index');
    }
    return MarshalNode(MarshalKind.symbol, start, offset)..text = _symbols[index];
  }

  MarshalNode _readObjectLink() {
    final start = offset - 1;
    final index = readLong();
    if (index < 0 || index >= _objects.length) {
      throw FormatException('Ruby Marshal 对象链接无效：$index');
    }
    return MarshalNode(MarshalKind.object, start, offset)..linkTarget = _objects[index];
  }

  MarshalNode _readString(Map<String, MarshalNode>? ivars) {
    final start = offset - 1;
    final raw = readBytes(readLong());
    final dataStart = offset - raw.length;
    final node = MarshalNode(MarshalKind.string, start, offset)
      ..stringDataStart = dataStart
      ..stringDataEnd = offset;
    _decodeString(node, raw, ivars);
    _objects.add(node);
    return node;
  }

  void _decodeString(MarshalNode node, Uint8List raw, Map<String, MarshalNode>? ivars) {
    String? explicit;
    if (ivars != null) {
      final e = ivars['E'];
      if (e != null && e.kind == MarshalKind.trueValue) explicit = 'utf-8';
      if (e != null && e.kind == MarshalKind.falseValue) explicit = 'ascii';
      final name = ivars['encoding'];
      if (name != null && name.kind == MarshalKind.string) explicit = name.text;
    }
    if (explicit != null) {
      final normalized = explicit.toLowerCase();
      if (normalized == 'utf-8' || normalized == 'utf8') {
        try {
          node.text = utf8.decode(raw);
          node.encoding = 'utf-8';
          return;
        } on FormatException {
          node.text = latin1.decode(raw);
          node.encoding = 'binary';
          return;
        }
      }
      if (normalized == 'shift_jis' || normalized == 'windows-31j' || normalized == 'cp932') {
        _decodeShiftJis(node, raw);
        return;
      }
      if (normalized == 'gbk' || normalized == 'gb2312' || normalized == 'cp936') {
        _decodeGbk(node, raw);
        return;
      }
      node.text = latin1.decode(raw);
      node.encoding = 'binary';
      return;
    }
    // Ruby 1.8 strings (XP/VX) carry no encoding. Try UTF-8, then pick the
    // better of CP932 and GBK by a simple script heuristic: a GBK-encoded
    // Chinese string often decodes as half-width katakana under CP932.
    try {
      final text = utf8.decode(raw);
      if (_looksReasonable(text)) {
        node.text = text;
        node.encoding = 'utf-8';
        return;
      }
    } on FormatException {
      // fall through
    }
    String? bestText;
    String? bestEncoding;
    var bestScore = -1 << 30;
    for (final candidate in const ['shift_jis', 'gbk']) {
      String? text;
      try {
        text = candidate == 'shift_jis' ? shiftJis.decode(raw) : gbk.decode(raw);
      } catch (_) {
        continue;
      }
      if (!_looksReasonable(text)) continue;
      final score = _scoreText(text);
      if (score > bestScore) {
        bestScore = score;
        bestText = text;
        bestEncoding = candidate;
      }
    }
    if (bestText != null && bestEncoding != null) {
      node.text = bestText;
      node.encoding = bestEncoding;
      return;
    }
    node.text = latin1.decode(raw);
    node.encoding = 'binary';
  }

  int _scoreText(String text) {
    var score = 0;
    for (final rune in text.runes) {
      if (rune >= 0x4E00 && rune <= 0x9FFF) {
        score += 3; // CJK ideograph
      } else if (rune >= 0x3040 && rune <= 0x30FF) {
        score += 3; // full-width kana
      } else if (rune >= 0xFF61 && rune <= 0xFF9F) {
        score -= 4; // half-width katakana, typical CP932 misdecode of GBK
      } else if (rune >= 0x20 && rune <= 0x7E) {
        score += 1;
      } else if (rune == 0x0A || rune == 0x0D || rune == 0x09) {
        score += 1;
      } else if (rune < 0x20 || rune == 0xFFFD) {
        score -= 8;
      }
    }
    return score;
  }

  bool _decodeShiftJis(MarshalNode node, Uint8List raw) {
    try {
      final text = shiftJis.decode(raw);
      if (_looksReasonable(text)) {
        node.text = text;
        node.encoding = 'shift_jis';
        return true;
      }
    } catch (_) {}
    return false;
  }

  bool _decodeGbk(MarshalNode node, Uint8List raw) {
    try {
      final text = gbk.decode(raw);
      if (_looksReasonable(text)) {
        node.text = text;
        node.encoding = 'gbk';
        return true;
      }
    } catch (_) {}
    return false;
  }

  bool _looksReasonable(String text) {
    for (final rune in text.runes) {
      if (rune == 0xfffd) return false;
      if (rune < 0x20 && rune != 0x09 && rune != 0x0a && rune != 0x0d) return false;
    }
    return true;
  }

  MarshalNode _readIvar(int depth) {
    final inner = readValue(depth + 1);
    final count = readLong();
    if (count < 0 || count > RubyMarshalDocument.maxIvars) {
      throw FormatException('Ruby Marshal 实例变量数量无效：$count');
    }
    final ivars = <String, MarshalNode>{};
    for (var i = 0; i < count; i++) {
      final key = _readSymbolName();
      ivars[key] = readValue(depth + 1);
    }
    if (inner.kind == MarshalKind.string &&
        inner.stringDataStart != null &&
        inner.stringDataEnd != null) {
      final raw = Uint8List.sublistView(
        bytes,
        inner.stringDataStart!,
        inner.stringDataEnd!,
      );
      _decodeString(inner, raw, ivars);
    }
    inner.ivars = {...?inner.ivars, ...ivars};
    return inner;
  }

  MarshalNode _readArray(int depth) {
    final start = offset - 1;
    final length = readLong();
    if (length < 0 || length > RubyMarshalDocument.maxItems) {
      throw FormatException('Ruby Marshal 数组长度无效：$length');
    }
    final node = MarshalNode(MarshalKind.array, start, offset);
    _objects.add(node);
    final items = <MarshalNode>[];
    for (var i = 0; i < length; i++) {
      items.add(readValue(depth + 1));
    }
    node.items = items;
    node.locatorHint = offset;
    return node;
  }

  MarshalNode _readHash(int depth, {required bool hasDefault}) {
    final start = offset - 1;
    final length = readLong();
    if (length < 0 || length > RubyMarshalDocument.maxItems) {
      throw FormatException('Ruby Marshal 哈希长度无效：$length');
    }
    final node = MarshalNode(MarshalKind.hash, start, offset);
    _objects.add(node);
    final entries = <MarshalHashEntry>[];
    for (var i = 0; i < length; i++) {
      final key = readValue(depth + 1);
      final value = readValue(depth + 1);
      entries.add(MarshalHashEntry(key, value));
    }
    node.entries = entries;
    if (hasDefault) {
      node.defaultValue = readValue(depth + 1);
    }
    return node;
  }

  MarshalNode _readObject(int depth) {
    final start = offset - 1;
    final className = _readSymbolName();
    final count = readLong();
    if (count < 0 || count > RubyMarshalDocument.maxIvars) {
      throw FormatException('Ruby Marshal 对象实例变量数量无效：$count');
    }
    final node = MarshalNode(MarshalKind.object, start, offset)..className = className;
    _objects.add(node);
    final ivars = <String, MarshalNode>{};
    for (var i = 0; i < count; i++) {
      final key = _readSymbolName();
      ivars[key] = readValue(depth + 1);
    }
    node.ivars = ivars;
    return node;
  }
}

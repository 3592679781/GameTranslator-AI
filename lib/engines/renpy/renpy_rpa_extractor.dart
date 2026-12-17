import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:path/path.dart' as p;

/// Restricted Ren'Py RPA 2.0/3.0 and legacy 4.0 reader. Pickle callables are never executed.
class RenpyRpaExtractor {
  static const maxIndex = 64 * 1024 * 1024;
  static const maxFile = 128 * 1024 * 1024;
  static const maxTotal = 512 * 1024 * 1024;
  static const maxEntries = 100000;

  Future<RenpyRpaExtractionResult> extractScripts(File archive, Directory destination,
      {void Function(int completed, int total, String path)? onProgress}) async {
    if (!await archive.exists()) throw FileSystemException('RPA 文件不存在', archive.path);
    await destination.create(recursive: true);
    final f = await archive.open();
    final written = <File>[];
    try {
      final size = await f.length();
      final header = latin1.decode(await f.read(min(40, size)));
      final v3 = RegExp(r'^RPA-3\.0 ([0-9a-fA-F]{16}) ([0-9a-fA-F]{8})').firstMatch(header);
      final v4Legacy = RegExp(r'^RPA-4\.0 ([0-9a-fA-F]{16}) ([0-9a-fA-F]{8})').firstMatch(header);
      final v2 = RegExp(r'^RPA-2\.0 ([0-9a-fA-F]{16})').firstMatch(header);
      late final int indexOffset, key;
      late final String version;
      if (v3 != null || v4Legacy != null) {
        final match = v3 ?? v4Legacy!;
        version = v3 != null ? '3.0' : '4.0-legacy';
        indexOffset = int.parse(match.group(1)!, radix: 16);
        key = int.parse(match.group(2)!, radix: 16);
      } else if (header.startsWith('RPA-4.0 ')) {
        throw const FormatException(
          '检测到密封 RPA-4.0 归档：文件表可加密成员数据，但脚本内容需要游戏专属密钥。当前不会把密文当作脚本解包。',
        );
      } else if (v2 != null) {
        version = '2.0'; indexOffset = int.parse(v2.group(1)!, radix: 16); key = 0;
      } else {
        throw const FormatException('不支持的 RPA 格式，仅支持 RPA-2.0 / RPA-3.0 / 旧式 RPA-4.0。');
      }
      if (indexOffset < header.length || indexOffset >= size || size - indexOffset > maxIndex) {
        throw const FormatException('RPA 索引偏移或大小超出安全范围。');
      }
      await f.setPosition(indexOffset);
      final compressed = await f.read(size - indexOffset);
      final bounded = _RpaSink(maxIndex);
      final decoder = ZLibDecoder().startChunkedConversion(bounded);
      decoder.add(compressed);
      decoder.close();
      final index = _PickleReader(bounded.bytes()).read();
      if (index is! Map || index.length > maxEntries) {
        throw const FormatException('RPA 索引结构无效或条目过多。');
      }

      final tasks = <_RpaTask>[];
      final names = <String>{};
      var expected = 0;
      for (final e in index.entries) {
        final name = _name(e.key);
        if (name == null || !_safe(name)) throw FormatException('RPA 索引包含无效路径：' + (name ?? 'unknown'));
        final lower = name.toLowerCase();
        if (!lower.endsWith('.rpy') && !lower.endsWith('.rpym') &&
            !lower.endsWith('.rpyc') && !lower.endsWith('.rpymc')) continue;
        if (!names.add(lower)) throw FormatException('RPA 索引包含重复路径：' + name);
        final chunks = _chunks(e.value, version, key, indexOffset);
        final length = chunks.fold<int>(0, (n, c) => n + c.length + c.prefix.length);
        if (length > maxFile) throw FormatException('RPA 脚本超过 128 MB：' + name);
        expected += length;
        if (expected > maxTotal) throw const FormatException('RPA 脚本总大小超过 512 MB。');
        tasks.add(_RpaTask(name, chunks));
      }
      // An RPA may legitimately contain only images/audio. Treat an empty
      // script selection as a successful no-op rather than a broken archive.
      if (tasks.isEmpty) {
        return RenpyRpaExtractionResult(version: version, files: const [], totalBytes: 0);
      }

      var totalBytes = 0;
      for (var i = 0; i < tasks.length; i++) {
        final task = tasks[i];
        final rel = p.normalize(task.path.replaceAll('\\', '/'));
        if (!_safe(rel)) throw FormatException('拒绝不安全的输出路径：' + task.path);
        final out = File(p.join(destination.path, rel));
        await out.parent.create(recursive: true);
        final data = BytesBuilder(copy: false);
        for (final c in task.chunks) {
          if (c.prefix.isNotEmpty) data.add(c.prefix);
          await f.setPosition(c.offset);
          final part = await f.read(c.length);
          if (part.length != c.length) throw FormatException('RPA 数据读取不完整：' + task.path);
          data.add(part);
        }
        final bytes = data.takeBytes();
        if (bytes.length > maxFile) throw FormatException('RPA 输出超过单文件上限：' + task.path);
        await out.writeAsBytes(bytes, flush: true);
        written.add(out);
        totalBytes += bytes.length;
        onProgress?.call(i + 1, tasks.length, task.path);
      }
      return RenpyRpaExtractionResult(version: version, files: written, totalBytes: totalBytes);
    } catch (_) {
      for (final f in written) { if (await f.exists()) await f.delete(); }
      rethrow;
    } finally {
      await f.close();
    }
  }

  List<_RpaPart> _chunks(Object? value, String version, int key, int indexOffset) {
    if (value is! List || value.isEmpty) throw const FormatException('RPA 分段列表无效。');
    final result = <_RpaPart>[];
    for (final item in value) {
      if (item is! List || item.length < 2 || item.length > 3 ||
          item[0] is! int || item[1] is! int) {
        throw const FormatException('RPA 分段格式不受支持。');
      }
      final usesXor = version == '3.0' || version == '4.0-legacy';
      final offset = usesXor ? (item[0] as int) ^ key : item[0] as int;
      final length = usesXor ? (item[1] as int) ^ key : item[1] as int;
      final prefix = item.length == 3 ? _bytes(item[2]) : Uint8List(0);
      if (offset < 0 || length < 0 || length > maxFile ||
          offset > indexOffset || offset + length > indexOffset) {
        throw const FormatException('RPA 分段偏移或长度无效。');
      }
      result.add(_RpaPart(offset, length, prefix));
    }
    return result;
  }

  static String? _name(Object? v) {
    if (v is String) return v;
    if (v is _PBytes) { try { return utf8.decode(v.value); } on FormatException { return null; } }
    return null;
  }
  static Uint8List _bytes(Object? v) {
    if (v == null) return Uint8List(0);
    if (v is _PBytes) return v.value;
    if (v is String) return Uint8List.fromList(latin1.encode(v));
    throw const FormatException('RPA 前缀不是字节串。');
  }
  static bool _safe(String s) => s.isNotEmpty && !s.startsWith('/') && !s.contains('\\') &&
      s.split('/').every((x) => x.isNotEmpty && x != '.' && x != '..');
}

class _RpaPart {
  const _RpaPart(this.offset, this.length, this.prefix);
  final int offset, length;
  final Uint8List prefix;
}
class _RpaTask {
  const _RpaTask(this.path, this.chunks);
  final String path;
  final List<_RpaPart> chunks;
}
class RenpyRpaExtractionResult {
  const RenpyRpaExtractionResult({required this.version, required this.files, required this.totalBytes});
  final String version;
  final List<File> files;
  final int totalBytes;
  int get rpyCount => files.where((f) => f.path.toLowerCase().endsWith('.rpy')).length;
  int get rpymCount => files.where((f) => f.path.toLowerCase().endsWith('.rpym')).length;
  int get rpycCount => files.where((f) => f.path.toLowerCase().endsWith('.rpyc')).length;
  int get rpymcCount => files.where((f) => f.path.toLowerCase().endsWith('.rpymc')).length;
}
class _RpaSink implements Sink<List<int>> {
  _RpaSink(this.limit);
  final int limit;
  final BytesBuilder _b = BytesBuilder(copy: false);
  int _size = 0;
  @override void add(List<int> chunk) {
    _size += chunk.length;
    if (_size > limit) throw const FormatException('RPA 索引解压超过 64 MB。');
    _b.add(chunk);
  }
  @override void close() {}
  Uint8List bytes() => _b.takeBytes();
}
class _PBytes { const _PBytes(this.value); final Uint8List value; }
class _PMark { const _PMark(); }

/// Accepts only data/container pickle opcodes used by Ren'Py indexes.
class _PickleReader {
  _PickleReader(this.bytes) : d = ByteData.sublistView(bytes);
  final Uint8List bytes;
  final ByteData d;
  final List<Object?> stack = [];
  final Map<int, Object?> memo = {};
  int pos = 0;

  Object? read() {
    var count = 0;
    while (pos < bytes.length) {
      if (++count > 5000000) throw const FormatException('Pickle 操作数量超过限制。');
      final op = _u8();
      switch (op) {
        case 0x80:
          if (_u8() > 5) throw const FormatException('暂不支持 Pickle 协议 6 以上。');
          break;
        case 0x95: _take(8); break; // FRAME header; opcodes remain in the same stream.
        case 0x94: memo[(memo.keys.isEmpty ? 0 : memo.keys.reduce((a, b) => a > b ? a : b) + 1)] = _peek(); break; // MEMOIZE
        case 0x2e:
          if (stack.length != 1) throw const FormatException('Pickle 栈状态无效。');
          return stack.single;
        case 0x28: stack.add(const _PMark()); break;
        case 0x7d: stack.add(<Object?, Object?>{}); break;
        case 0x5d: stack.add(<Object?>[]); break;
        case 0x4e: stack.add(null); break;
        case 0x55: stack.add(_PBytes(_takeBytes(_u8()))); break;
        case 0x43: stack.add(_PBytes(_takeBytes(_u8()))); break; // SHORT_BINBYTES
        case 0x42: stack.add(_PBytes(_takeBytes(_length()))); break; // BINBYTES
        case 0x8c: stack.add(utf8.decode(_takeBytes(_u8()))); break; // SHORT_BINUNICODE
        case 0x54: stack.add(_PBytes(_takeBytes(_length()))); break;
        case 0x58: stack.add(utf8.decode(_takeBytes(_length()))); break;
        case 0x4a: stack.add(d.getInt32(_take(4), Endian.little)); break;
        case 0x4b: stack.add(_u8()); break;
        case 0x4d: stack.add(_u16()); break;
        case 0x8a: stack.add(_long(_u8())); break;
        case 0x71: memo[_u8()] = _peek(); break;
        case 0x72: memo[_u32()] = _peek(); break;
        case 0x68: stack.add(_get(_u8())); break;
        case 0x6a: stack.add(_get(_u32())); break;
        case 0x61:
          final v = _pop(), list = _peek();
          if (list is! List) throw const FormatException('Pickle APPEND 类型错误。');
          list.add(v); break;
        case 0x65:
          final vals = _popMark(), list = _peek();
          if (list is! List) throw const FormatException('Pickle APPENDS 类型错误。');
          list.addAll(vals); break;
        case 0x74: stack.add(_popMark()); break;
        case 0x86: final b = _pop(), a = _pop(); stack.add([a, b]); break;
        case 0x87: final c = _pop(), b = _pop(), a = _pop(); stack.add([a, b, c]); break;
        case 0x73:
          final v = _pop(), k = _pop(), m = _peek();
          if (m is! Map) throw const FormatException('Pickle SETITEM 类型错误。');
          m[k] = v; break;
        case 0x75:
          final vals = _popMark(), m = _peek();
          if (m is! Map || vals.length.isOdd) throw const FormatException('Pickle SETITEMS 类型错误。');
          for (var i = 0; i < vals.length; i += 2) { m[vals[i]] = vals[i + 1]; }
          break;
        case 0x30: _pop(); break;
        case 0x31: _popMark(); break;
        case 0x32: stack.add(_peek()); break;
        default: throw FormatException('不支持的 Pickle 操作码：0x' + op.toRadixString(16));
      }
      if (stack.length > 1000000 || memo.length > 1000000) {
        throw const FormatException('Pickle 数据结构超过限制。');
      }
    }
    throw const FormatException('Pickle 缺少 STOP。');
  }

  Object? _get(int i) {
    if (!memo.containsKey(i)) throw const FormatException('Pickle memo 引用无效。');
    return memo[i];
  }
  Object? _peek() {
    if (stack.isEmpty) throw const FormatException('Pickle 栈为空。');
    return stack.last;
  }
  Object? _pop() {
    if (stack.isEmpty) throw const FormatException('Pickle 栈为空。');
    return stack.removeLast();
  }
  List<Object?> _popMark() {
    final i = stack.lastIndexWhere((v) => v is _PMark);
    if (i < 0) throw const FormatException('Pickle 缺少 MARK。');
    final r = stack.sublist(i + 1);
    stack.removeRange(i, stack.length);
    return r;
  }
  int _u8() {
    if (pos >= bytes.length) throw const FormatException('Pickle 数据意外结束。');
    return bytes[pos++];
  }
  int _u16() => d.getUint16(_take(2), Endian.little);
  int _u32() => d.getUint32(_take(4), Endian.little);
  int _length() {
    final n = _u32();
    if (n > RenpyRpaExtractor.maxIndex || n > bytes.length - pos) {
      throw const FormatException('Pickle 字符串长度越界。');
    }
    return n;
  }
  Uint8List _takeBytes(int n) {
    final i = _take(n);
    return Uint8List.sublistView(bytes, i, i + n);
  }
  int _take(int n) {
    if (n < 0 || pos + n > bytes.length) throw const FormatException('Pickle 字段越界。');
    final i = pos; pos += n; return i;
  }
  int _long(int n) {
    if (n > 8) throw const FormatException('Pickle 整数超过 64 位。');
    if (n == 0) return 0;
    final b = _takeBytes(n);
    var v = 0;
    for (var i = b.length - 1; i >= 0; i--) { v = (v << 8) | b[i]; }
    if ((b.last & 0x80) != 0 && n < 8) v -= 1 << (n * 8);
    return v;
  }
}
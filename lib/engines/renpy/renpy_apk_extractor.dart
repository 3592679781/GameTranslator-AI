import 'dart:io';
import 'dart:typed_data';
import 'dart:convert';
import 'dart:math';
import 'package:path/path.dart' as p;

/// Extracts only Ren'Py-related files from an APK ZIP without expanding
/// unrelated Android resources. All paths and expansion sizes are bounded.
class RenpyApkExtractor {
  static const int maxEntries = 100000;
  static const int maxCentralDirectoryBytes = 64 * 1024 * 1024;
  static const int maxSingleFileBytes = 128 * 1024 * 1024;
  static const int maxTotalBytes = 512 * 1024 * 1024;

  Future<RenpyApkExtractionResult> extractScripts(
    File apk,
    Directory destination, {
    void Function(int completed, int total, String path)? onProgress,
  }) async {
    if (!await apk.exists()) throw FileSystemException('APK 文件不存在', apk.path);
    await destination.create(recursive: true);
    final handle = await apk.open();
    final written = <File>[];
    try {
      final length = await handle.length();
      if (length < 22) throw const FormatException('不是有效 ZIP/APK。');
      final tailLength = min(length, 65557);
      await handle.setPosition(length - tailLength);
      final tail = await handle.read(tailLength);
      final tailData = ByteData.sublistView(tail);
      var eocd = -1;
      for (var i = tail.length - 22; i >= 0; i--) {
        if (_u32(tailData, i) == 0x06054b50 &&
            i + 22 + _u16(tailData, i + 20) == tail.length) {
          eocd = i;
          break;
        }
      }
      if (eocd < 0) throw const FormatException('APK ZIP 目录损坏或不支持 ZIP64。');
      final entries = _u16(tailData, eocd + 10);
      final centralSize = _u32(tailData, eocd + 12);
      final centralOffset = _u32(tailData, eocd + 16);
      if (_u16(tailData, eocd + 4) != 0 ||
          _u16(tailData, eocd + 6) != 0 ||
          _u16(tailData, eocd + 8) != entries) {
        throw const FormatException('不支持分卷 ZIP APK。');
      }
      if (entries == 0xffff || centralSize == 0xffffffff ||
          centralOffset == 0xffffffff) {
        throw const FormatException('暂不支持 ZIP64 APK。');
      }
      if (entries > maxEntries || centralSize > maxCentralDirectoryBytes ||
          centralOffset + centralSize > length) {
        throw const FormatException('APK ZIP 目录超过安全扫描范围。');
      }
      await handle.setPosition(centralOffset);
      final central = await handle.read(centralSize);
      if (central.length != centralSize) throw const FormatException('APK ZIP 目录读取不完整。');
      final data = ByteData.sublistView(central);
      final candidates = <_ZipEntry>[];
      final outputPaths = <String>{};
      var offset = 0;
      String? root;
      for (var i = 0; i < entries; i++) {
        if (offset + 46 > central.length || _u32(data, offset) != 0x02014b50) {
          throw const FormatException('APK ZIP 条目损坏。');
        }
        final flags = _u16(data, offset + 8);
        final method = _u16(data, offset + 10);
        final crc = _u32(data, offset + 16);
        final compressed = _u32(data, offset + 20);
        final uncompressed = _u32(data, offset + 24);
        final nameLength = _u16(data, offset + 28);
        final extraLength = _u16(data, offset + 30);
        final commentLength = _u16(data, offset + 32);
        final localOffset = _u32(data, offset + 42);
        final recordLength = 46 + nameLength + extraLength + commentLength;
        if (offset + recordLength > central.length) {
          throw const FormatException('APK ZIP 文件名字段越界。');
        }
        final nameBytes = central.sublist(offset + 46, offset + 46 + nameLength);
        final path = (flags & 0x0800) != 0
            ? utf8.decode(nameBytes, allowMalformed: true)
            : latin1.decode(nameBytes);
        if ((flags & 0x0001) != 0) {
          throw FormatException('APK 中包含加密 ZIP 条目，无法提取：$path');
        }
        offset += recordLength;
        final normalized = path.replaceAll('\\', '/');
        if (normalized.startsWith('/') || normalized.split('/').contains('..') ||
            normalized.endsWith('/')) continue;
        final lower = normalized.toLowerCase();
        final candidateRoot = lower.startsWith('assets/x-game/')
            ? 'assets/x-game/'
            : lower.startsWith('assets/game/')
                ? 'assets/game/'
                : null;
        if (candidateRoot == null) continue;
        root ??= candidateRoot;
        if (candidateRoot != root) continue;
        if (!(lower.endsWith('.rpy') || lower.endsWith('.rpym') ||
            lower.endsWith('.rpyc') || lower.endsWith('.rpymc') ||
            lower.endsWith('.rpa'))) continue;
        if (uncompressed > maxSingleFileBytes) {
          throw FormatException('资源文件超过单文件安全上限：${normalized}');
        }
        if (uncompressed > 0 && compressed == 0 ||
            (compressed > 0 && uncompressed / compressed > 200)) {
          throw FormatException('资源压缩比例超过安全上限：${normalized}');
        }
        if (method != 0 && method != 8) {
          throw FormatException('不支持的 ZIP 压缩方式 $method：${normalized}');
        }
        final outputPath = normalized.substring(root.length);
        if (!outputPaths.add(outputPath.toLowerCase())) {
          throw FormatException('APK 中存在重复资源路径，拒绝覆盖：${outputPath}');
        }
        candidates.add(_ZipEntry(
          path: outputPath,
          method: method,
          crc32: crc,
          compressedSize: compressed,
          uncompressedSize: uncompressed,
          localHeaderOffset: localOffset,
        ));
      }
      if (root == null || candidates.isEmpty) {
        throw const FormatException('未发现可提取的 Ren’Py .rpy、.rpyc 或 .rpa 资源。');
      }
      final totalExpected = candidates.fold<int>(0, (sum, e) => sum + e.uncompressedSize);
      if (totalExpected > maxTotalBytes) {
        throw const FormatException('Ren’Py 脚本与归档总大小超过 512 MB 安全上限。');
      }
      var totalWritten = 0;
      for (var i = 0; i < candidates.length; i++) {
        final entry = candidates[i];
        final relative = p.normalize(entry.path);
        if (p.isAbsolute(relative) || relative == '.' || relative == '..' ||
            relative.startsWith('../') || relative.startsWith('..\\')) {
          throw FormatException('拒绝不安全的 APK 资源路径：${entry.path}');
        }
        final output = File(p.join(destination.path, relative));
        await output.parent.create(recursive: true);
        final bytes = await _readEntry(handle, entry, length);
        if (bytes.length != entry.uncompressedSize || _crc32(bytes) != entry.crc32) {
          throw FormatException('APK 资源校验失败：${entry.path}');
        }
        await output.writeAsBytes(bytes, flush: true);
        written.add(output);
        totalWritten += bytes.length;
        onProgress?.call(i + 1, candidates.length, relative);
      }
      return RenpyApkExtractionResult(root: root, files: written, totalBytes: totalWritten);
    } catch (_) {
      for (final file in written) {
        if (await file.exists()) await file.delete();
      }
      rethrow;
    } finally {
      await handle.close();
    }
  }

  Future<Uint8List> _readEntry(RandomAccessFile handle, _ZipEntry entry, int apkLength) async {
    if (entry.localHeaderOffset < 0 || entry.localHeaderOffset + 30 > apkLength) {
      throw const FormatException('APK ZIP 本地文件头越界。');
    }
    await handle.setPosition(entry.localHeaderOffset);
    final header = await handle.read(30);
    if (header.length != 30) throw const FormatException('APK ZIP 本地文件头不完整。');
    final data = ByteData.sublistView(header);
    if (_u32(data, 0) != 0x04034b50) throw const FormatException('APK ZIP 本地文件头签名错误。');
    final nameLength = _u16(data, 26);
    final extraLength = _u16(data, 28);
    final dataOffset = entry.localHeaderOffset + 30 + nameLength + extraLength;
    if (dataOffset + entry.compressedSize > apkLength) {
      throw const FormatException('APK ZIP 压缩数据越界。');
    }
    await handle.setPosition(dataOffset);
    final compressed = await handle.read(entry.compressedSize);
    if (compressed.length != entry.compressedSize) {
      throw const FormatException('APK ZIP 压缩数据不完整。');
    }
    if (entry.method == 0) return Uint8List.fromList(compressed);
    final sink = _BoundedBytesSink(maxSingleFileBytes);
    final decoder = ZLibDecoder(raw: true).startChunkedConversion(sink);
    decoder.add(compressed);
    decoder.close();
    return sink.takeBytes();
  }

  static int _u16(ByteData d, int o) => d.getUint16(o, Endian.little);
  static int _u32(ByteData d, int o) => d.getUint32(o, Endian.little);

  static int _crc32(List<int> bytes) {
    var crc = 0xffffffff;
    for (final byte in bytes) {
      crc ^= byte;
      for (var bit = 0; bit < 8; bit++) {
        crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xedb88320 : crc >> 1;
      }
    }
    return (crc ^ 0xffffffff) & 0xffffffff;
  }
}

class _ZipEntry {
  const _ZipEntry({
    required this.path,
    required this.method,
    required this.crc32,
    required this.compressedSize,
    required this.uncompressedSize,
    required this.localHeaderOffset,
  });
  final String path;
  final int method;
  final int crc32;
  final int compressedSize;
  final int uncompressedSize;
  final int localHeaderOffset;
}

class RenpyApkExtractionResult {
  const RenpyApkExtractionResult({
    required this.root,
    required this.files,
    required this.totalBytes,
  });
  final String? root;
  final List<File> files;
  final int totalBytes;
  int get rpyCount => files.where((f) => f.path.toLowerCase().endsWith('.rpy')).length;
  int get rpymCount => files.where((f) => f.path.toLowerCase().endsWith('.rpym')).length;
  int get rpycCount => files.where((f) => f.path.toLowerCase().endsWith('.rpyc')).length;
  int get rpymcCount => files.where((f) => f.path.toLowerCase().endsWith('.rpymc')).length;
  int get rpaCount => files.where((f) => f.path.toLowerCase().endsWith('.rpa')).length;
}

class _BoundedBytesSink implements Sink<List<int>> {
  _BoundedBytesSink(this.limit);
  final int limit;
  final BytesBuilder _builder = BytesBuilder(copy: false);
  int _length = 0;

  @override
  void add(List<int> chunk) {
    _length += chunk.length;
    if (_length > limit) {
      throw const FormatException('解压结果超过单文件安全上限。');
    }
    _builder.add(chunk);
  }

  @override
  void close() {}

  Uint8List takeBytes() => _builder.takeBytes();
}

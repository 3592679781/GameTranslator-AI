import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Lightweight APK ZIP central-directory scanner. It reads only the ZIP index,
/// never inflates game assets or loads the entire APK into memory.
class RenpyApkInspector {
  static const int maxEntries = 100000;
  static const int maxCentralDirectoryBytes = 64 * 1024 * 1024;

  Future<RenpyApkInspection> inspect(File apk) async {
    if (!await apk.exists()) throw FileSystemException('APK 文件不存在', apk.path);
    final handle = await apk.open();
    try {
      final length = await handle.length();
      if (length < 22) throw const FormatException('文件太小，不是有效 ZIP/APK。');
      final tailLength = length < 65557 ? length : 65557;
      await handle.setPosition(length - tailLength);
      final tail = await handle.read(tailLength);
      final tailData = ByteData.sublistView(tail);
      var eocd = -1;
      for (var i = tail.length - 22; i >= 0; i--) {
        if (_u32(tailData, i) == 0x06054b50) {
          final commentLength = _u16(tailData, i + 20);
          if (i + 22 + commentLength == tail.length) {
            eocd = i;
            break;
          }
        }
      }
      if (eocd < 0) throw const FormatException('找不到 ZIP 中央目录，APK 可能损坏或使用不支持的 ZIP64 格式。');

      final disk = _u16(tailData, eocd + 4);
      final centralDisk = _u16(tailData, eocd + 6);
      final diskEntries = _u16(tailData, eocd + 8);
      final totalEntries = _u16(tailData, eocd + 10);
      final centralSize = _u32(tailData, eocd + 12);
      final centralOffset = _u32(tailData, eocd + 16);
      if (disk != 0 || centralDisk != 0 || diskEntries != totalEntries) {
        throw const FormatException('不支持分卷 ZIP APK。');
      }
      if (totalEntries == 0xffff || centralSize == 0xffffffff || centralOffset == 0xffffffff) {
        throw const FormatException('检测到 ZIP64 APK；当前版本暂不支持 ZIP64 中央目录。');
      }
      if (totalEntries > maxEntries || centralSize > maxCentralDirectoryBytes ||
          centralOffset + centralSize > length) {
        throw const FormatException('APK 中央目录超出安全扫描上限或文件边界。');
      }

      await handle.setPosition(centralOffset);
      final central = await handle.read(centralSize);
      if (central.length != centralSize) throw const FormatException('APK 中央目录不完整。');
      final data = ByteData.sublistView(central);
      var offset = 0;
      var rpy = 0, rpyc = 0, rpa = 0, totalGameFiles = 0;
      var totalUncompressedBytes = 0;
      final samplePaths = <String>[];
      String? assetRoot;

      for (var index = 0; index < totalEntries; index++) {
        if (offset + 46 > central.length || _u32(data, offset) != 0x02014b50) {
          throw const FormatException('APK ZIP 中央目录条目损坏。');
        }
        final flags = _u16(data, offset + 8);
        final uncompressed = _u32(data, offset + 24);
        final nameLength = _u16(data, offset + 28);
        final extraLength = _u16(data, offset + 30);
        final commentLength = _u16(data, offset + 32);
        final recordLength = 46 + nameLength + extraLength + commentLength;
        if (offset + recordLength > central.length) {
          throw const FormatException('APK ZIP 文件名或扩展字段越界。');
        }
        final nameBytes = central.sublist(offset + 46, offset + 46 + nameLength);
        final path = (flags & 0x0800) != 0
            ? utf8.decode(nameBytes, allowMalformed: true)
            : latin1.decode(nameBytes);
        offset += recordLength;

        final normalized = path.replaceAll('\\\\', '/');
        if (normalized.startsWith('/') || normalized.split('/').contains('..')) continue;
        final lower = normalized.toLowerCase();
        final root = lower.startsWith('assets/x-game/')
            ? 'assets/x-game/'
            : lower.startsWith('assets/game/')
                ? 'assets/game/'
                : null;
        if (root == null || normalized.endsWith('/')) continue;
        assetRoot ??= root;
        if (root != assetRoot) continue;
        totalGameFiles++;
        totalUncompressedBytes += uncompressed;
        if (lower.endsWith('.rpy')) rpy++;
        if (lower.endsWith('.rpyc')) rpyc++;
        if (lower.endsWith('.rpa')) rpa++;
        if (samplePaths.length < 8) samplePaths.add(normalized);
      }
      if (offset != central.length) {
        // Digital-signature records can follow the central directory. Accept
        // trailing records, but never read beyond the declared directory.
        if (offset > central.length) throw const FormatException('中央目录偏移异常。');
      }
      final found = assetRoot != null && (rpy + rpyc + rpa > 0 || totalGameFiles > 0);
      return RenpyApkInspection(
        isRenpy: found,
        assetRoot: assetRoot,
        rpyFiles: rpy,
        rpycFiles: rpyc,
        rpaArchives: rpa,
        gameFiles: totalGameFiles,
        uncompressedBytes: totalUncompressedBytes,
        samplePaths: samplePaths,
        note: found
            ? '已识别 Ren’Py 常见 APK 资源目录。当前仅扫描文件清单，不会解包、修改或重签 APK。'
            : '未发现 assets/game 或 assets/x-game 资源目录；可能不是 Ren’Py APK，或使用了不同的打包布局。',
      );
    } finally {
      await handle.close();
    }
  }

  static int _u16(ByteData data, int offset) => data.getUint16(offset, Endian.little);
  static int _u32(ByteData data, int offset) => data.getUint32(offset, Endian.little);
}

class RenpyApkInspection {
  const RenpyApkInspection({
    required this.isRenpy,
    required this.assetRoot,
    required this.rpyFiles,
    required this.rpycFiles,
    required this.rpaArchives,
    required this.gameFiles,
    required this.uncompressedBytes,
    required this.samplePaths,
    required this.note,
  });

  final bool isRenpy;
  final String? assetRoot;
  final int rpyFiles;
  final int rpycFiles;
  final int rpaArchives;
  final int gameFiles;
  final int uncompressedBytes;
  final List<String> samplePaths;
  final String note;

  String get summary => [
    'Ren’Py APK：${isRenpy ? '已识别' : '未确认'}',
    if (assetRoot != null) '资源目录：$assetRoot',
    '游戏资源文件：$gameFiles',
    '.rpy：$rpyFiles',
    '.rpyc：$rpycFiles',
    '.rpa：$rpaArchives',
    '资源解压后总大小：${(uncompressedBytes / (1024 * 1024)).toStringAsFixed(1)} MB',
    note,
  ].join('\\n');
}

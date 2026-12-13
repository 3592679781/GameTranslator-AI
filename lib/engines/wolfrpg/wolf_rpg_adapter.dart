import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../core/models/entry.dart';
import '../engine_adapter.dart';

/// Conservative first-stage WOLF RPG Editor adapter.
///
/// WOLF's native .dat/.mps records are binary command/data structures. This
/// adapter deliberately handles only loose UTF-8 .txt resources under Data/.
/// Native binary extraction and .wolf archive support are separate milestones;
/// never decode or rewrite those files as if they were plain text.
class WolfRpgAdapter implements EngineAdapter {
  @override
  String get id => 'wolfrpg';

  @override
  String get displayName => 'WOLF RPG Editor（文本资源阶段）';

  Directory _dataDirectory(String rootPath) {
    final root = Directory(rootPath);
    final candidates = [
      Directory(p.join(root.path, 'Data')),
      Directory(p.join(root.path, 'data')),
    ];
    return candidates.firstWhere(
      (directory) => directory.existsSync(),
      orElse: () => candidates.first,
    );
  }

  Future<bool> _hasMarker(String rootPath) async {
    final root = Directory(rootPath);
    final data = _dataDirectory(rootPath);
    if (!await root.exists()) return false;
    if (await File(p.join(root.path, '.game-translator', 'wolf-archives.txt')).exists()) return true;
    if (!await data.exists()) return false;
    final markers = [
      File(p.join(data.path, 'BasicData', 'Game.dat')),
      File(p.join(data.path, 'BasicData', 'GamePro.dat')),
      File(p.join(data.path, 'BasicData', 'CommonEvent.dat')),
      File(p.join(data.path, 'BasicData', 'DataBase.dat')),
      File(p.join(data.path, 'BasicData', 'CDataBase.dat')),
      File(p.join(data.path, 'BasicData', 'SysDatabase.dat')),
      File(p.join(data.path, 'BasicData', 'UserDatabase.dat')),
      File(p.join(root.path, 'BasicData', 'Game.dat')),
    ];
    for (final marker in markers) {
      if (await marker.exists()) return true;
    }
    return false;
  }

  @override
  Future<bool> detect(String directoryUri) => _hasMarker(directoryUri);

  bool _isSupportedText(String relative) {
    final normalized = relative.replaceAll('\\', '/');
    final lower = normalized.toLowerCase();
    return lower.startsWith('data/') && lower.endsWith('.txt') ||
        lower.startsWith('basicdata/') && lower.endsWith('.txt');
  }

  @override
  Future<List<TranslationEntry>> extract(String directoryUri) async {
    if (!await _hasMarker(directoryUri)) {
      throw const FormatException('未找到 WOLF RPG Editor 的 BasicData/Game.dat 标记。');
    }
    final root = Directory(directoryUri);
    final archiveMarker = File(p.join(root.path, '.game-translator', 'wolf-archives.txt'));
    if (await archiveMarker.exists()) {
      final archives = await archiveMarker.readAsLines();
      throw FormatException(
        '检测到 WOLF RPG 封包：${archives.join('、')}。当前版本不会复制、解密或重建 .wolf 封包，因此暂时无法安全提取其中的游戏文本。',
      );
    }
    final result = <TranslationEntry>[];
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final relative = p.relative(entity.path, from: root.path);
      if (!_isSupportedText(relative)) continue;

      final bytes = await entity.readAsBytes();
      final hasBom = _hasUtf8Bom(bytes);
      String text;
      try {
        text = utf8.decode(hasBom ? bytes.sublist(3) : bytes, allowMalformed: false);
      } on FormatException {
        // Older WOLF projects commonly use Shift-JIS/CP932. Do not emit
        // corrupted text or attempt unsafe write-back without a codec.
        continue;
      }
      final lines = _splitLines(text);
      for (var index = 0; index < lines.length; index++) {
        final value = lines[index].content;
        if (value.trim().isEmpty || value.trimLeft().startsWith('#')) continue;
        final locator = 'line:${index + 1}';
        result.add(TranslationEntry(
          id: sha1.convert(utf8.encode('wolfrpg|$relative|$locator')).toString(),
          file: relative,
          locator: locator,
          source: value,
          context: 'WOLF RPG loose UTF-8 text resource',
        ));
      }
    }
    if (result.isEmpty) {
      final nativeFiles = <String>[];
      await for (final entity in root.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        final relative = p.relative(entity.path, from: root.path).replaceAll('\\\\', '/');
        final lower = relative.toLowerCase();
        if (((lower.startsWith('basicdata/') || lower.contains('/basicdata/')) &&
                (lower.endsWith('.dat') || lower.endsWith('.project')) &&
                !lower.endsWith('/game.dat')) ||
            ((lower.startsWith('mapdata/') || lower.contains('/mapdata/')) && lower.endsWith('.mps'))) {
          nativeFiles.add(relative);
        }
      }
      if (nativeFiles.isNotEmpty) {
        throw FormatException(
          '已识别 WOLF RPG 原生数据文件（${nativeFiles.length} 个），但当前版本尚未启用 .dat/.mps 二进制文本解析；不会把二进制内容误当作文本。请等待原生解析器版本。',
        );
      }
    }
    return result;
  }

  @override
  Future<void> apply(
    String directoryUri,
    List<TranslationEntry> entries, {
    required bool createBackup,
    String? targetLanguage,
  }) async {
    if (!await _hasMarker(directoryUri)) {
      throw const FormatException('WOLF RPG 项目标记不存在，拒绝写回。');
    }
    if (await File(p.join(directoryUri, '.game-translator', 'wolf-archives.txt')).exists()) {
      throw const FormatException('检测到 WOLF RPG .wolf 封包；当前版本不支持封包写回，已拒绝修改。');
    }
    final grouped = <String, List<TranslationEntry>>{};
    for (final entry in entries.where((entry) => entry.target?.isNotEmpty == true)) {
      if (!_isSupportedText(entry.file)) {
        throw FormatException('当前 WOLF RPG 阶段不支持写回此文件：${entry.file}');
      }
      grouped.putIfAbsent(entry.file, () => []).add(entry);
    }

    final root = Directory(directoryUri);
    for (final group in grouped.entries) {
      final relative = p.normalize(group.key);
      if (p.isAbsolute(relative) || relative == '..' ||
          relative.startsWith('..${p.separator}')) {
        throw FormatException('WOLF RPG 文件路径无效：${group.key}');
      }
      final file = File(p.join(root.path, relative));
      if (!await file.exists()) throw FileSystemException('待写回文件不存在', relative);
      final originalBytes = await file.readAsBytes();
      final hasBom = _hasUtf8Bom(originalBytes);
      final original = utf8.decode(hasBom ? originalBytes.sublist(3) : originalBytes, allowMalformed: false);
      final lines = _splitLines(original);

      for (final entry in group.value) {
        final match = RegExp(r'^line:(\d+)$').firstMatch(entry.locator);
        if (match == null) throw FormatException('WOLF RPG 行定位符无效：${entry.locator}');
        final index = int.parse(match.group(1)!) - 1;
        if (index < 0 || index >= lines.length) {
          throw FormatException('WOLF RPG 行号越界：${entry.locator}');
        }
        if (lines[index].content != entry.source) {
          throw FormatException('WOLF RPG 原文已变化，拒绝覆盖：${entry.locator}');
        }
        lines[index] = _TextLine(entry.target!, lines[index].ending);
      }

      final updated = lines.map((line) => line.content + line.ending).join();
      final backup = File('${file.path}.game-translator.bak');
      if (createBackup && !await backup.exists()) {
        await backup.writeAsBytes(originalBytes, flush: true);
      }
      final temp = File('${file.path}.game-translator.tmp');
      final encoded = utf8.encode(updated);
      await temp.writeAsBytes(hasBom ? [0xEF, 0xBB, 0xBF, ...encoded] : encoded, flush: true);
      // Re-open and compare the intended replacements before atomic rename.
      final check = await temp.readAsString(encoding: utf8);
      if (check != updated) throw const FormatException('WOLF RPG 临时文件校验失败。');
      await temp.rename(file.path);
    }
  }

  bool _hasUtf8Bom(List<int> bytes) =>
      bytes.length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF;

  List<_TextLine> _splitLines(String text) {
    final result = <_TextLine>[];
    var start = 0;
    var index = 0;
    while (index < text.length) {
      final char = text[index];
      if (char == '\n' || char == '\r') {
        final ending = char == '\r' && index + 1 < text.length &&
                text[index + 1] == '\n'
            ? '\r\n'
            : char;
        result.add(_TextLine(text.substring(start, index), ending));
        index += ending.length;
        start = index;
      } else {
        index++;
      }
    }
    if (start < text.length || text.isEmpty) {
      result.add(_TextLine(text.substring(start), ''));
    }
    return result;
  }
}

class _TextLine {
  const _TextLine(this.content, this.ending);
  final String content;
  final String ending;
}

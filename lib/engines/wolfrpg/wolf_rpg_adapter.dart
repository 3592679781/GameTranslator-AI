import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:charset/charset.dart';
import 'package:dart_lz4/dart_lz4.dart';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../core/models/entry.dart';
import '../engine_adapter.dart';
import 'wolf_common_event_parser.dart';
import 'wolf_database_data_parser.dart';
import 'wolf_database_project_parser.dart';
import 'wolf_mps_parser.dart';
import 'wolf_writeback_gate.dart';

/// Conservative first-stage WOLF RPG Editor adapter.
///
/// WOLF native support includes legacy CommonEvent.dat message extraction and
/// extraction and LZ4 write-back for v3.5+ CommonEvent containers, plus loose
/// UTF-8 .txt. Database write-back and other native formats remain unsupported.
class WolfRpgAdapter implements EngineAdapter {
  WolfRpgAdapter({WolfWritebackGate writebackGate = const WolfWritebackGate()})
      : _writebackGate = writebackGate;

  final WolfWritebackGate _writebackGate;

  final WolfCommonEventParser _commonEventParser = const WolfCommonEventParser();
  final WolfDatabaseProjectParser _databaseProjectParser = const WolfDatabaseProjectParser();
  final WolfDatabaseDataParser _databaseDataParser = const WolfDatabaseDataParser();
  final WolfMpsParser _mpsParser = const WolfMpsParser();

  @override
  String get id => 'wolfrpg';

  @override
  String get displayName => 'WOLF RPG Editor（.wolf 解包 / TXT / CommonEvent / 数据库 / .mps）';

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
    // An in-place .wolf unpack puts BasicData beside Data.wolf at the root, so
    // the root marker must be checked before the Data/ directory is required.
    final rootMarkers = [
      File(p.join(root.path, 'BasicData', 'Game.dat')),
      File(p.join(root.path, 'BasicData', 'CommonEvent.dat')),
      File(p.join(root.path, 'BasicData', 'DataBase.dat')),
    ];
    for (final marker in rootMarkers) {
      if (await marker.exists()) return true;
    }
    if (!await data.exists()) return false;
    final markers = [
      File(p.join(data.path, 'BasicData', 'Game.dat')),
      File(p.join(data.path, 'BasicData', 'GamePro.dat')),
      File(p.join(data.path, 'BasicData', 'CommonEvent.dat')),
      File(p.join(data.path, 'BasicData', 'DataBase.dat')),
      File(p.join(data.path, 'BasicData', 'CDataBase.dat')),
      File(p.join(data.path, 'BasicData', 'SysDatabase.dat')),
      File(p.join(data.path, 'BasicData', 'UserDatabase.dat')),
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

  bool _isCommonEventFile(String relative) {
    final lower = relative.replaceAll('\\', '/').toLowerCase();
    return lower == 'basicdata/commonevent.dat' ||
        lower.endsWith('/basicdata/commonevent.dat');
  }

  bool _isMpsFile(String relative) {
    final lower = relative.replaceAll('\\', '/').toLowerCase();
    return lower.endsWith('.mps') &&
        (lower.startsWith('mapdata/') || lower.contains('/mapdata/'));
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
      // The native fenriir unpacker expands .wolf into this workspace on
      // import. Only complain when no BasicData tree exists yet, i.e. the
      // unpack really has not happened.
      final hasUnpackedData = await Directory(p.join(root.path, 'BasicData')).exists() ||
          await Directory(p.join(root.path, 'Data', 'BasicData')).exists();
      if (!hasUnpackedData) {
        final errorFile = File(p.join(root.path, '.game-translator', 'wolf-unpack-error.txt'));
        final reason = await errorFile.exists()
            ? (await errorFile.readAsString()).trim()
            : '';
        throw FormatException(
          '检测到 WOLF RPG 封包：${archives.join('、')}，工作区里没有解包后的 BasicData 目录。'
          '${reason.isEmpty ? '请移除该项目后重新导入（导入时自动解包 .wolf）；旧版本导入的项目记录不含归档本体，必须重新导入。' : '解包失败：$reason'}',
        );
      }
    }
    final result = <TranslationEntry>[];
    final unsupportedCommonEvents = <String>[];
    final unsupportedDatabases = <String>[];
    final filesByPath = <String, ({String path, File file})>{};
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        final relative = p.relative(entity.path, from: root.path).replaceAll('\\\\', '/');
        filesByPath[relative.toLowerCase()] = (path: relative, file: entity);
      }
    }
    for (final item in filesByPath.entries) {
      if (!item.key.toLowerCase().endsWith('.project')) continue;
      final projectPath = item.value.path;
      final dataPath = projectPath.substring(0, projectPath.length - '.project'.length) + '.dat';
      final dataRecord = filesByPath[dataPath.toLowerCase()];
      if (dataRecord == null) continue;
      final dataFile = dataRecord.file;
      final actualDataPath = dataRecord.path;
      final projectFile = item.value.file;
      if (!item.key.toLowerCase().contains('basicdata/')) continue;
      try {
        final schema = _databaseProjectParser.parse(
          Uint8List.fromList(await projectFile.readAsBytes()),
        );
        final database = _databaseDataParser.parse(
          Uint8List.fromList(await dataFile.readAsBytes()), schema);
        for (final value in database.stringValues.where((value) => value.isTranslatable && value.source.trim().isNotEmpty)) {
          final locator = 'database:' + value.locator;
          result.add(TranslationEntry(
            id: sha1.convert(utf8.encode('wolfrpg|$actualDataPath|$locator')).toString(),
            file: actualDataPath,
            locator: locator,
            source: value.source,
            context: 'WOLF RPG database (read-only) / ' + value.context,
          ));
        }
      } on FormatException catch (error) {
        unsupportedDatabases.add('$actualDataPath：${error.message}');
      }
    }
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final relative = p.relative(entity.path, from: root.path);
      if (_isMpsFile(relative)) {
        try {
          final parsed = _mpsParser.parse(
            Uint8List.fromList(await entity.readAsBytes()),
          );
          for (final text in parsed.strings) {
            if (text.source.trim().isEmpty) continue;
            result.add(TranslationEntry(
              id: sha1.convert(utf8.encode('wolfrpg|$relative|${text.locator}')).toString(),
              file: relative,
              locator: text.locator,
              source: text.source,
              context: 'WOLF RPG .mps / event ${text.eventId} / ${parsed.title}',
            ));
          }
        } on FormatException catch (error) {
          unsupportedCommonEvents.add('$relative：${error.message}');
        }
        continue;
      }
      if (_isCommonEventFile(relative)) {
        try {
          final parsed = _commonEventParser.parse(
            Uint8List.fromList(await entity.readAsBytes()),
          );
          for (final text in parsed.texts) {
            result.add(TranslationEntry(
              id: sha1.convert(utf8.encode('wolfrpg|$relative|${text.locator}')).toString(),
              file: relative,
              locator: text.locator,
              source: text.source,
              context: 'WOLF RPG CommonEvent.dat / event ${text.eventId} / ${text.eventTitle}',
            ));
          }
        } on FormatException catch (error) {
          unsupportedCommonEvents.add('$relative：${error.message}');
        }
        continue;
      }
      if (!_isSupportedText(relative)) continue;

      final bytes = await entity.readAsBytes();
      final hasBom = _hasUtf8Bom(bytes);
      final payload = hasBom ? bytes.sublist(3) : bytes;
      String text;
      String encoding = 'utf-8';
      try {
        text = utf8.decode(payload, allowMalformed: false);
      } on FormatException {
        try {
          text = shiftJis.decode(payload);
          encoding = 'shift-jis';
        } on FormatException {
          // Neither UTF-8 nor Shift-JIS/CP932; do not emit corrupted text.
          continue;
        }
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
          context: 'WOLF RPG loose $encoding text resource',
        ));
      }
    }
    if (unsupportedDatabases.isNotEmpty) {
      throw FormatException('发现无法解析的 WOLF 数据库文件：${unsupportedDatabases.join('；')}。当前数据库解析仅支持已识别的旧版未压缩 UTF-8 .dat 与配套 .project；压缩数据库、CP932 和未知版本暂不支持。');
    }
    if (unsupportedCommonEvents.isNotEmpty) {
      throw FormatException(
        '发现无法解析的 WOLF CommonEvent.dat：${unsupportedCommonEvents.join('；')}。当前支持旧版未压缩与 3.5+ LZ4 的 UTF-8 文件；Shift-JIS/CP932 和新版路线扩展暂不支持。',
      );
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
      // The app unpacks .wolf into loose Data/ and never rebuilds the archive.
      // Writing loose files is fine once the data tree exists; the caller is
      // told the archive itself is left untouched.
      final hasUnpackedData = await Directory(p.join(directoryUri, 'BasicData')).exists() ||
          await Directory(p.join(directoryUri, 'Data', 'BasicData')).exists();
      if (!hasUnpackedData) {
        throw const FormatException('检测到 WOLF RPG .wolf 封包且尚未解包；请先重新导入以自动解包，不会改写归档本身。');
      }
    }
    final databaseEntries = <TranslationEntry>[];
    final mpsEntries = <TranslationEntry>[];
    final grouped = <String, List<TranslationEntry>>{};
    for (final entry in entries.where((entry) => entry.target?.isNotEmpty == true)) {
      // Fail closed first: any gated or unimplemented format raises before we
      // touch the filesystem. Enabling a lane is an explicit opt-in.
      _writebackGate.assertWritable(entry);
      if (entry.locator.startsWith('database:')) {
        databaseEntries.add(entry);
        continue;
      }
      if (_isMpsFile(entry.file)) {
        mpsEntries.add(entry);
        continue;
      }
      if (!_isSupportedText(entry.file) && !_isCommonEventFile(entry.file)) {
        throw FormatException('当前 WOLF RPG 阶段不支持写回此文件：${entry.file}');
      }
      grouped.putIfAbsent(entry.file, () => []).add(entry);
    }
    if (databaseEntries.isNotEmpty) {
      await _applyDatabaseEntries(
        directoryUri,
        databaseEntries,
        createBackup: createBackup,
      );
    }
    if (mpsEntries.isNotEmpty) {
      await _applyMpsEntries(
        directoryUri,
        mpsEntries,
        createBackup: createBackup,
      );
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
      if (_isCommonEventFile(relative)) {
        await _applyCommonEventFile(file, group.value, createBackup: createBackup);
        continue;
      }
      final originalBytes = await file.readAsBytes();
      final hasBom = _hasUtf8Bom(originalBytes);
      final payload = hasBom ? originalBytes.sublist(3) : originalBytes;
      String original;
      var sourceEncoding = 'utf-8';
      try {
        original = utf8.decode(payload, allowMalformed: false);
      } on FormatException {
        original = shiftJis.decode(payload);
        sourceEncoding = 'shift-jis';
      }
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
      // Preserve the source encoding. Loose UTF-8 text keeps UTF-8; CP932 text
      // keeps Shift-JIS bytes so the game still reads them correctly.
      //
      // Shift-JIS cannot carry most simplified Chinese: `shiftJis.encode`
      // silently emits U+FFFD for every character outside CP932, which then
      // fails the read-back check. When that happens the file is promoted to
      // UTF-8 with a BOM instead, which WOLF reads for text files.
      List<int> encoded;
      var wroteUtf8Bom = hasBom;
      if (sourceEncoding == 'shift-jis') {
        final sjis = shiftJis.encode(updated);
        var lossless = false;
        try {
          lossless = shiftJis.decode(sjis) == updated;
        } on FormatException {
          lossless = false;
        }
        if (lossless) {
          encoded = sjis;
        } else {
          encoded = [0xEF, 0xBB, 0xBF, ...utf8.encode(updated)];
          wroteUtf8Bom = true;
        }
      } else {
        encoded = hasBom ? [0xEF, 0xBB, 0xBF, ...utf8.encode(updated)] : utf8.encode(updated);
      }
      final backup = File('${file.path}.game-translator.bak');
      if (createBackup && !await backup.exists()) {
        await backup.writeAsBytes(originalBytes, flush: true);
      }
      final temp = File('${file.path}.game-translator.tmp');
      await temp.writeAsBytes(encoded, flush: true);
      final checkBytes = await temp.readAsBytes();
      final decodedCheck = wroteUtf8Bom
          ? utf8.decode(checkBytes.sublist(3))
          : (sourceEncoding == 'shift-jis'
              ? shiftJis.decode(checkBytes)
              : utf8.decode(checkBytes));
      if (decodedCheck != updated) throw const FormatException('WOLF RPG 临时文件校验失败。');
      await temp.rename(file.path);
    }
  }

  Future<void> _applyMpsEntries(
    String directoryUri,
    List<TranslationEntry> entries, {
    required bool createBackup,
  }) async {
    final grouped = <String, List<TranslationEntry>>{};
    for (final entry in entries) {
      final relative = p.normalize(entry.file);
      if (p.isAbsolute(relative) || relative == '..' ||
          relative.startsWith('..${p.separator}')) {
        throw FormatException('WOLF .mps 文件路径无效：${entry.file}');
      }
      grouped.putIfAbsent(relative, () => []).add(entry);
    }
    final root = Directory(directoryUri);
    for (final group in grouped.entries) {
      final mpsFile = File(p.join(root.path, group.key));
      if (!await mpsFile.exists()) {
        throw FileSystemException('待写回 .mps 文件不存在', group.key);
      }
      final originalBytes = await mpsFile.readAsBytes();
      final parsed = _mpsParser.parse(Uint8List.fromList(originalBytes));
      final byLocator = <String, WolfMpsString>{};
      for (final value in parsed.strings) {
        byLocator[value.locator] = value;
      }
      // String byte offsets are relative to the *expanded* payload. A WOLF 3.5+
      // map stores everything after a 25-byte header as one LZ4 block, so the
      // patch has to run on the unpacked buffer and the container be rebuilt
      // afterwards. Patching the raw file at these offsets was the overlap
      // error: the offsets landed inside compressed bytes.
      final workingBytes = parsed.isCompressed
          ? Uint8List.fromList(_mpsParser.unpackContainer(Uint8List.fromList(originalBytes)))
          : Uint8List.fromList(originalBytes);
      final patches = <({int offset, int length, String locator, String target, List<int> bytes})>[];
      final seen = <String>{};
      for (final entry in group.value) {
        if (!seen.add(entry.locator)) {
          throw FormatException('WOLF .mps 重复定位符：${entry.locator}');
        }
        final value = byLocator[entry.locator];
        if (value == null) {
          throw FormatException('WOLF .mps 定位符不存在：${entry.locator}');
        }
        if (value.source != entry.source) {
          throw FormatException('WOLF .mps 原文已变化，拒绝覆盖：${entry.locator}');
        }
        final target = entry.target!;
        if (target.codeUnits.contains(0)) {
          throw FormatException('WOLF .mps 译文不能包含 NUL：${entry.locator}');
        }
        final encoded = utf8.encode(target);
        final length = encoded.length + 1;
        if (length > WolfMpsParser.maxStringBytes) {
          throw FormatException('WOLF .mps 译文超过安全上限：${entry.locator}');
        }
        patches.add((
          offset: value.byteOffset,
          length: value.byteLength,
          locator: entry.locator,
          target: target,
          bytes: <int>[
            ..._u32Bytes(length),
            ...encoded,
            0,
          ],
        ));
      }
      patches.sort((a, b) => b.offset.compareTo(a.offset));
      final updatedExpanded = <int>[...workingBytes];
      var previousStart = workingBytes.length + 1;
      for (final patch in patches) {
        if (patch.offset + patch.length > previousStart) {
          throw FormatException('WOLF .mps 字符串区间重叠：${patch.locator}');
        }
        updatedExpanded.replaceRange(
          patch.offset,
          patch.offset + patch.length,
          patch.bytes,
        );
        previousStart = patch.offset;
      }
      final updated = parsed.isCompressed
          ? _mpsParser.repackContainer(Uint8List.fromList(updatedExpanded))
          : Uint8List.fromList(updatedExpanded);
      final verified = _mpsParser.parse(Uint8List.fromList(updated));
      final verifiedByLocator = <String, WolfMpsString>{};
      for (final value in verified.strings) {
        verifiedByLocator[value.locator] = value;
      }
      for (final patch in patches) {
        final value = verifiedByLocator[patch.locator];
        if (value == null || value.source != patch.target) {
          throw FormatException('WOLF .mps 写回后校验失败：${patch.locator}');
        }
      }
      final backup = File('${mpsFile.path}.game-translator.bak');
      if (createBackup && !await backup.exists()) {
        await backup.writeAsBytes(originalBytes, flush: true);
      }
      final temp = File('${mpsFile.path}.game-translator.tmp');
      try {
        await temp.writeAsBytes(updated, flush: true);
        final check = await temp.readAsBytes();
        _mpsParser.parse(Uint8List.fromList(check));
        await temp.rename(mpsFile.path);
      } catch (_) {
        if (await temp.exists()) await temp.delete();
        rethrow;
      }
    }
  }

  Future<void> _applyDatabaseEntries(
    String directoryUri,
    List<TranslationEntry> entries, {
    required bool createBackup,
  }) async {
    // Group entries by their .dat file. Each locator is
    // `database:type:X/record:Y/string:Z`; the paired .project sits beside it.
    final grouped = <String, List<TranslationEntry>>{};
    for (final entry in entries) {
      final relative = p.normalize(entry.file);
      if (p.isAbsolute(relative) || relative == '..' ||
          relative.startsWith('..${p.separator}')) {
        throw FormatException('WOLF 数据库文件路径无效：${entry.file}');
      }
      grouped.putIfAbsent(relative, () => []).add(entry);
    }
    final root = Directory(directoryUri);
    for (final group in grouped.entries) {
      final datFile = File(p.join(root.path, group.key));
      if (!await datFile.exists()) {
        throw FileSystemException('待写回数据库文件不存在', group.key);
      }
      final projectFile = File(datFile.path.replaceFirst(RegExp(r'\.dat$'), '.project'));
      if (!await projectFile.exists()) {
        throw FormatException('缺少配套 .project 文件：${projectFile.path}');
      }
      final schema = _databaseProjectParser.parse(
        Uint8List.fromList(await projectFile.readAsBytes()),
      );
      final originalBytes = await datFile.readAsBytes();
      final parsed = _databaseDataParser.parse(
        Uint8List.fromList(originalBytes),
        schema,
      );
      // A 3.5+ 0xc4 database needs its own explicit opt-in. This used to be
      // checked only by the gate's public helper, which nothing called, so a
      // compressed database could be rewritten even when the lane was off.
      _writebackGate.assertContainerSupported(compressed: parsed.compressed);
      final byLocator = <String, WolfDatabaseStringValue>{};
      for (final value in parsed.stringValues) {
        byLocator[value.locator] = value;
      }
      // The parser hands back string offsets relative to the *decompressed*
      // bytes (for 0xc4) or the raw bytes (for legacy). Patch on the decoded
      // payload, then re-wrap it if the container was LZ4-compressed.
      final decodedBytes = parsed.compressed
          ? _databaseDataParser.unpackC4(Uint8List.fromList(originalBytes))
          : originalBytes;
      final patches = <({int offset, int length, String locator, String target, List<int> bytes})>[];
      final seen = <String>{};
      for (final entry in group.value) {
        final suffix = entry.locator.startsWith('database:')
            ? entry.locator.substring('database:'.length)
            : entry.locator;
        if (!seen.add(suffix)) {
          throw FormatException('WOLF 数据库重复定位符：${entry.locator}');
        }
        final value = byLocator[suffix];
        if (value == null) {
          throw FormatException('WOLF 数据库定位符不存在：${entry.locator}');
        }
        if (value.source != entry.source) {
          throw FormatException('WOLF 数据库原文已变化，拒绝覆盖：${entry.locator}');
        }
        if (!value.isTranslatable) {
          throw FormatException('WOLF 数据库字段不可翻译，拒绝覆盖：${entry.locator}');
        }
        final target = entry.target!;
        if (target.codeUnits.contains(0)) {
          throw FormatException('WOLF 数据库译文不能包含 NUL：${entry.locator}');
        }
        final encoded = parsed.utf8Encoded
            ? utf8.encode(target)
            : shiftJis.encode(target);
        final length = encoded.length + 1;
        if (length > WolfDatabaseDataParser.maxStringBytes) {
          throw FormatException('WOLF 数据库译文超过安全上限：${entry.locator}');
        }
        patches.add((
          offset: value.byteOffset,
          length: value.byteLength,
          locator: entry.locator,
          target: target,
          bytes: <int>[
            ..._u32Bytes(length),
            ...encoded,
            0,
          ],
        ));
      }
      patches.sort((a, b) => b.offset.compareTo(a.offset));
      final updatedDecoded = <int>[...decodedBytes];
      var previousStart = decodedBytes.length + 1;
      for (final patch in patches) {
        if (patch.offset + patch.length > previousStart) {
          throw FormatException('WOLF 数据库字符串区间重叠：${patch.locator}');
        }
        updatedDecoded.replaceRange(
          patch.offset,
          patch.offset + patch.length,
          patch.bytes,
        );
        previousStart = patch.offset;
      }
      final updated = parsed.compressed
          ? _databaseDataParser.repackC4(updatedDecoded)
          : Uint8List.fromList(updatedDecoded);
      // Re-parse and verify every edited string reads back as the target.
      final verified = _databaseDataParser.parse(
        updated,
        schema,
      );
      final verifiedByLocator = <String, WolfDatabaseStringValue>{};
      for (final value in verified.stringValues) {
        verifiedByLocator[value.locator] = value;
      }
      for (final patch in patches) {
        final suffix = patch.locator.startsWith('database:')
            ? patch.locator.substring('database:'.length)
            : patch.locator;
        final value = verifiedByLocator[suffix];
        if (value == null || value.source != patch.target) {
          throw FormatException('WOLF 数据库写回后校验失败：${patch.locator}');
        }
      }
      final backup = File('${datFile.path}.game-translator.bak');
      if (createBackup && !await backup.exists()) {
        await backup.writeAsBytes(originalBytes, flush: true);
      }
      final temp = File('${datFile.path}.game-translator.tmp');
      try {
        await temp.writeAsBytes(updated, flush: true);
        final check = await temp.readAsBytes();
        _databaseDataParser.parse(Uint8List.fromList(check), schema);
        await temp.rename(datFile.path);
      } catch (_) {
        if (await temp.exists()) await temp.delete();
        rethrow;
      }
    }
  }

  Future<void> _applyCommonEventFile(
    File file,
    List<TranslationEntry> entries, {
    required bool createBackup,
  }) async {
    final originalBytes = await file.readAsBytes();
    final parsed = _commonEventParser.parse(Uint8List.fromList(originalBytes));
    if (parsed.isCompressed) {
      await _applyCompressedCommonEventFile(
        file,
        originalBytes,
        parsed,
        entries,
        createBackup: createBackup,
      );
      return;
    }
    final patches = _buildCommonEventPatches(parsed, entries);
    final updatedBytes = _applyCommonEventPatches(
      originalBytes,
      patches,
      Uint8List.fromList(originalBytes),
    );
    final verified = _commonEventParser.parse(Uint8List.fromList(updatedBytes));
    for (final patch in patches) {
      final match = verified.texts.where((item) => item.locator == patch.locator);
      if (match.length != 1 || match.single.source != patch.target) {
        throw FormatException('WOLF CommonEvent 写回后校验失败：${patch.locator}');
      }
    }
    final backup = File('${file.path}.game-translator.bak');
    if (createBackup && !await backup.exists()) {
      await backup.writeAsBytes(originalBytes, flush: true);
    }
    final temp = File('${file.path}.game-translator.tmp');
    try {
      await temp.writeAsBytes(updatedBytes, flush: true);
      final tempBytes = await temp.readAsBytes();
      _commonEventParser.parse(Uint8List.fromList(tempBytes));
      await temp.rename(file.path);
    } catch (_) {
      if (await temp.exists()) await temp.delete();
      rethrow;
    }
  }

  List<({int offset, int length, String locator, String target, List<int> bytes})>
      _buildCommonEventPatches(
    WolfCommonEventParseResult parsed,
    List<TranslationEntry> entries,
  ) {
    final patches =
        <({int offset, int length, String locator, String target, List<int> bytes})>[];
    final seenLocators = <String>{};
    for (final entry in entries) {
      if (!seenLocators.add(entry.locator)) {
        throw FormatException('WOLF CommonEvent 重复定位符：${entry.locator}');
      }
      final matches =
          parsed.texts.where((item) => item.locator == entry.locator).toList();
      if (matches.length != 1) {
        throw FormatException('WOLF CommonEvent 定位符不存在或不唯一：${entry.locator}');
      }
      final current = matches.single;
      if (current.source != entry.source) {
        throw FormatException('WOLF CommonEvent 原文已变化，拒绝覆盖：${entry.locator}');
      }
      final target = entry.target!;
      if (target.codeUnits.contains(0)) {
        throw FormatException('WOLF CommonEvent 译文不能包含 NUL 字符：${entry.locator}');
      }
      final encoded = utf8.encode(target);
      final length = encoded.length + 1;
      if (length > WolfCommonEventParser.maxStringBytes) {
        throw FormatException('WOLF CommonEvent 译文超过单条字符串安全上限：${entry.locator}');
      }
      final replacement = <int>[
        length & 0xff,
        (length >> 8) & 0xff,
        (length >> 16) & 0xff,
        (length >> 24) & 0xff,
        ...encoded,
        0,
      ];
      patches.add((
        offset: current.byteOffset,
        length: current.byteLength,
        locator: current.locator,
        target: target,
        bytes: replacement,
      ));
    }
    patches.sort((a, b) => b.offset.compareTo(a.offset));
    return patches;
  }

  List<int> _applyCommonEventPatches(
    List<int> sourceBytes,
    List<({int offset, int length, String locator, String target, List<int> bytes})>
        patches,
    Uint8List original,
  ) {
    final updatedBytes = <int>[...sourceBytes];
    var previousStart = original.length + 1;
    for (final patch in patches) {
      if (patch.offset + patch.length > previousStart) {
        throw FormatException('WOLF CommonEvent 字符串区间重叠：${patch.locator}');
      }
      updatedBytes.replaceRange(
        patch.offset,
        patch.offset + patch.length,
        patch.bytes,
      );
      previousStart = patch.offset;
    }
    return updatedBytes;
  }

  Future<void> _applyCompressedCommonEventFile(
    File file,
    List<int> originalBytes,
    WolfCommonEventParseResult parsed,
    List<TranslationEntry> entries, {
    required bool createBackup,
  }) async {
    // WOLF 3.5+ layout: 11-byte prefix (10-byte magic + version byte), u32
    // expanded tail size, u32 compressed size, then a raw LZ4 block.
    const header = 11;
    final prefix = originalBytes.sublist(0, header);
    final expandedTailSize = ByteData.sublistView(
      Uint8List.fromList(originalBytes),
      header,
      header + 4,
    ).getUint32(0, Endian.little);
    final compressedSize = ByteData.sublistView(
      Uint8List.fromList(originalBytes),
      header + 4,
      header + 8,
    ).getUint32(0, Endian.little);
    if (compressedSize != originalBytes.length - header - 8) {
      throw const FormatException('WOLF CommonEvent 压缩长度字段与文件长度不一致，拒绝写回。');
    }
    final tail = lz4Decompress(
      Uint8List.fromList(originalBytes.sublist(header + 8)),
      decompressedSize: expandedTailSize,
    );
    if (tail.length != expandedTailSize) {
      throw const FormatException('WOLF CommonEvent LZ4 解压长度不一致，拒绝写回。');
    }
    final expanded = <int>[...prefix, ...tail];
    final patches = _buildCommonEventPatches(parsed, entries);
    final updatedExpanded = _applyCommonEventPatches(
      expanded,
      patches,
      Uint8List.fromList(expanded),
    );
    final updatedTail = updatedExpanded.sublist(header);
    if (updatedTail.length > WolfCommonEventParser.maxFileBytes) {
      throw const FormatException('WOLF CommonEvent 译文展开后超过 64 MiB 安全上限。');
    }
    final recompressed = lz4Compress(Uint8List.fromList(updatedTail));
    final output = <int>[
      ...prefix,
      ..._u32Bytes(updatedTail.length),
      ..._u32Bytes(recompressed.length),
      ...recompressed,
    ];
    final verified = _commonEventParser.parse(Uint8List.fromList(output));
    for (final patch in patches) {
      final match = verified.texts.where((item) => item.locator == patch.locator);
      if (match.length != 1 || match.single.source != patch.target) {
        throw FormatException('WOLF CommonEvent 写回后校验失败：${patch.locator}');
      }
    }
    final backup = File('${file.path}.game-translator.bak');
    if (createBackup && !await backup.exists()) {
      await backup.writeAsBytes(originalBytes, flush: true);
    }
    final temp = File('${file.path}.game-translator.tmp');
    try {
      await temp.writeAsBytes(output, flush: true);
      final tempBytes = await temp.readAsBytes();
      _commonEventParser.parse(Uint8List.fromList(tempBytes));
      await temp.rename(file.path);
    } catch (_) {
      if (await temp.exists()) await temp.delete();
      rethrow;
    }
  }

  List<int> _u32Bytes(int value) => [
        value & 0xff,
        (value >> 8) & 0xff,
        (value >> 16) & 0xff,
        (value >> 24) & 0xff,
      ];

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

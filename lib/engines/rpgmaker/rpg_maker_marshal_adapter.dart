import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../core/models/entry.dart';
import '../engine_adapter.dart';
import 'ruby_marshal.dart';

/// RPG Maker XP / VX / VX Ace adapter backed by a bounded Ruby Marshal reader.
///
/// Only `.rxdata` / `.rvdata` / `.rvdata2` files under the project data
/// directory are inspected. Extraction and write-back touch only string nodes
/// that map to known RGSS fields or event message commands; every other record
/// is copied through byte-for-byte.
class RpgMakerMarshalAdapter implements EngineAdapter {
  RpgMakerMarshalAdapter(this.version);

  /// One of `xp`, `vx`, `vx_ace`.
  final String version;

  static const Set<String> _xpDataFiles = {
    'Actors.rxdata', 'Classes.rxdata', 'Skills.rxdata', 'Items.rxdata',
    'Weapons.rxdata', 'Armors.rxdata', 'Enemies.rxdata', 'Troops.rxdata',
    'States.rxdata', 'Animations.rxdata', 'Tilesets.rxdata',
    'CommonEvents.rxdata', 'System.rxdata', 'MapInfos.rxdata',
  };

  static const Set<String> _vxDataFiles = {
    'Actors.rvdata', 'Classes.rvdata', 'Skills.rvdata', 'Items.rvdata',
    'Weapons.rvdata', 'Armors.rvdata', 'Enemies.rvdata', 'Troops.rvdata',
    'States.rvdata', 'Animations.rvdata', 'Tilesets.rvdata',
    'CommonEvents.rvdata', 'System.rvdata', 'MapInfos.rvdata',
  };

  static const Set<String> _vxAceDataFiles = {
    'Actors.rvdata2', 'Classes.rvdata2', 'Skills.rvdata2', 'Items.rvdata2',
    'Weapons.rvdata2', 'Armors.rvdata2', 'Enemies.rvdata2', 'Troops.rvdata2',
    'States.rvdata2', 'Animations.rvdata2', 'Tilesets.rvdata2',
    'CommonEvents.rvdata2', 'System.rvdata2', 'MapInfos.rvdata2',
  };

  static const Map<String, String> _fieldLabels = {
    '@name': 'name',
    '@nickname': 'nickname',
    '@description': 'description',
    '@display_name': 'displayName',
    '@battleback_name': 'battlebackName',
    '@title1': 'title1',
    '@title2': 'title2',
    '@currency_unit': 'currencyUnit',
    '@message1': 'message1',
    '@message2': 'message2',
    '@message3': 'message3',
    '@message4': 'message4',
    '@help': 'help',
    '@note': 'note',
  };

  String get _extension => switch (version) {
        'xp' => '.rxdata',
        'vx' => '.rvdata',
        'vx_ace' => '.rvdata2',
        _ => throw ArgumentError('未知 RPG Maker 版本：$version'),
      };

  Set<String> get _knownDataFiles => switch (version) {
        'xp' => _xpDataFiles,
        'vx' => _vxDataFiles,
        'vx_ace' => _vxAceDataFiles,
        _ => const {},
      };

  @override
  String get id => 'rpgmaker_$version';

  @override
  String get displayName => switch (version) {
        'xp' => 'RPG Maker XP（.rxdata Marshal）',
        'vx' => 'RPG Maker VX（.rvdata Marshal）',
        'vx_ace' => 'RPG Maker VX Ace（.rvdata2 Marshal）',
        _ => 'RPG Maker $version',
      };

  Directory? _dataDirectory(String rootPath) {
    for (final name in const ['Data', 'data']) {
      final dir = Directory(p.join(rootPath, name));
      if (dir.existsSync()) return dir;
    }
    return null;
  }

  @override
  Future<bool> detect(String directoryUri) async {
    final data = _dataDirectory(directoryUri);
    if (data == null) return false;
    await for (final entity in data.list()) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (name.endsWith(_extension) &&
          (_knownDataFiles.contains(name) || name.startsWith('Map'))) {
        return true;
      }
    }
    return false;
  }

  @override
  Future<List<TranslationEntry>> extract(String directoryUri) async {
    final data = _dataDirectory(directoryUri);
    if (data == null) return const [];
    final files = await data.list().where((e) => e is File).cast<File>().toList();
    files.sort((a, b) => a.path.compareTo(b.path));
    final result = <TranslationEntry>[];
    for (final file in files) {
      final name = p.basename(file.path);
      if (!name.endsWith(_extension)) continue;
      if (!_knownDataFiles.contains(name) && !name.startsWith('Map')) continue;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) continue;
      final relative = p.relative(file.path, from: directoryUri);
      try {
        final document = RubyMarshalDocument.parse(bytes);
        final translatable = _translatablePaths(document);
        for (final entry in translatable.entries) {
          final node = entry.value;
          final text = node.text;
          if (text == null || text.trim().isEmpty) continue;
          result.add(_entry(relative, entry.key, text));
        }
      } catch (_) {
        // One undecodable file must not hide the rest of the project.
        // Write-back refuses files it cannot parse again.
        continue;
      }
    }
    return result;
  }

  /// Walks the parsed tree and returns path -> string node for text the RGSS
  /// runtime actually displays or stores as user-visible strings.
  Map<String, MarshalNode> _translatablePaths(RubyMarshalDocument document) {
    final out = <String, MarshalNode>{};
    final seen = <MarshalNode>{};
    _visit(document.root, r'$', out, seen, null);
    return out;
  }

  void _visit(
    MarshalNode node,
    String path,
    Map<String, MarshalNode> out,
    Set<MarshalNode> seen,
    int? eventCode,
  ) {
    if (node.linkTarget != null) node = node.linkTarget!;
    if (node.kind == MarshalKind.string) {
      if (!seen.add(node)) return;
      if (_stringIsTranslatable(path, node, eventCode)) out[path] = node;
      return;
    }
    if (node.kind == MarshalKind.object) {
      final ivars = node.ivars ?? const <String, MarshalNode>{};
      final codeNode = ivars['@code'];
      final parameters = ivars['@parameters'];
      final code = codeNode?.kind == MarshalKind.fixnum ? codeNode!.intValue : null;
      final isEventCommand = code != null && parameters?.kind == MarshalKind.array;
      if (isEventCommand) {
        _visitEventParameters(parameters!, '$path.@parameters', out, seen, code);
        for (final entry in ivars.entries) {
          if (entry.key == '@parameters') continue;
          _visit(entry.value, '$path.${entry.key}', out, seen, null);
        }
        return;
      }
      if (!seen.add(node)) return;
      for (final entry in ivars.entries) {
        _visit(entry.value, '$path.${entry.key}', out, seen, null);
      }
      return;
    }
    if (node.kind == MarshalKind.array) {
      if (!seen.add(node)) return;
      final items = node.items;
      if (items == null) return;
      for (var i = 0; i < items.length; i++) {
        _visit(items[i], '$path[$i]', out, seen, eventCode);
      }
      return;
    }
    if (node.kind == MarshalKind.hash) {
      if (!seen.add(node)) return;
      final entries = node.entries;
      if (entries == null) return;
      for (final entry in entries) {
        _visit(entry.value, '$path{${_keyText(entry.key)}}', out, seen, eventCode);
      }
      final defaultValue = node.defaultValue;
      if (defaultValue != null) {
        _visit(defaultValue, '$path{default}', out, seen, null);
      }
    }
  }

  void _visitEventParameters(
    MarshalNode parameters,
    String path,
    Map<String, MarshalNode> out,
    Set<MarshalNode> seen,
    int code,
  ) {
    final items = parameters.items ?? const <MarshalNode>[];
    void emit(int index) {
      if (index < 0 || index >= items.length) return;
      _visit(items[index], '$path[$index]', out, seen, code);
    }

    switch (code) {
      case 101:
        // XP keeps the first message line in parameter 0. VX/VX Ace put the
        // face graphic there; VX Ace adds a speaker name in parameter 4.
        if (version == 'xp') emit(0);
        if (version == 'vx_ace') emit(4);
      case 401:
      case 405:
        emit(0);
      case 102:
        // Choices: parameter 0 is an array of option strings.
        emit(0);
      case 320:
      case 324:
      case 325:
        emit(1);
      case 108:
      case 408:
        // Comments are not shown in game; skip so they are not translated.
        break;
    }
  }

  bool _stringIsTranslatable(String path, MarshalNode node, int? eventCode) {
    if (node.encoding == 'binary') return false;
    if (eventCode != null) {
      switch (eventCode) {
        case 101:
          if (version == 'xp') return path.endsWith('.@parameters[0]');
          if (version == 'vx_ace') return path.endsWith('.@parameters[4]');
          return false;
        case 401:
        case 405:
        case 105:
        case 320:
        case 324:
        case 325:
          return true;
        case 102:
          return path.endsWith(']') && path.contains('.@parameters[0][');
      }
    }
    final leaf = RegExp(r'\.(@[A-Za-z0-9_]+)$').firstMatch(path)?.group(1);
    return leaf != null && _fieldLabels.containsKey(leaf);
  }

  String _keyText(MarshalNode key) {
    switch (key.kind) {
      case MarshalKind.fixnum:
        return '${key.intValue}';
      case MarshalKind.symbol:
        return ':${key.text}';
      case MarshalKind.string:
        return '"${(key.text ?? '').replaceAll('"', r'\"')}"';
      default:
        return '?${key.kind.name}';
    }
  }

  TranslationEntry _entry(String file, String locator, String source) {
    final id = sha1.convert(utf8.encode('rpgmaker_$version|$file|$locator')).toString();
    return TranslationEntry(id: id, file: file, locator: locator, source: source);
  }

  @override
  Future<void> apply(
    String directoryUri,
    List<TranslationEntry> entries, {
    required bool createBackup,
    String? targetLanguage,
  }) async {
    final grouped = <String, List<TranslationEntry>>{};
    for (final entry in entries.where((e) => e.target?.isNotEmpty == true)) {
      final relative = p.normalize(entry.file);
      if (p.isAbsolute(relative) || relative == '..' ||
          relative.startsWith('..${p.separator}')) {
        throw FormatException('RPG Maker 文件路径无效：${entry.file}');
      }
      if (!relative.endsWith(_extension)) {
        throw FormatException(
          'RPG Maker Marshal 适配器只写入 $_extension 文件，拒绝：${entry.file}',
        );
      }
      grouped.putIfAbsent(relative, () => []).add(entry);
    }
    final root = Directory(directoryUri);
    for (final group in grouped.entries) {
      final file = File(p.join(root.path, group.key));
      if (!await file.exists()) throw FileSystemException('待写回文件不存在', group.key);
      final original = await file.readAsBytes();
      final document = RubyMarshalDocument.parse(original);
      final strings = document.collectStrings();
      final edits = <MarshalStringEdit>[];
      final seenPaths = <String>{};
      for (final entry in group.value) {
        if (!seenPaths.add(entry.locator)) {
          throw FormatException('RPG Maker 重复定位符：${entry.locator}');
        }
        final node = strings[entry.locator];
        if (node == null) {
          throw FormatException('RPG Maker 定位符不存在：${entry.locator}');
        }
        if (node.text != entry.source) {
          throw FormatException('RPG Maker 原文已变化，拒绝覆盖：${entry.locator}');
        }
        if (node.encoding == 'binary') {
          throw FormatException('RPG Maker 字符串为二进制编码，拒绝写入：${entry.locator}');
        }
        edits.add(MarshalStringEdit(node: node, source: entry.source, target: entry.target!));
      }
      final rebuilt = document.rebuild(edits);
      // Re-parse the rebuilt stream and confirm every edited path reads back.
      final verified = RubyMarshalDocument.parse(rebuilt);
      final verifiedStrings = verified.collectStrings();
      for (final entry in group.value) {
        final node = verifiedStrings[entry.locator];
        if (node == null || node.text != entry.target) {
          throw FormatException('RPG Maker 写回后校验失败：${entry.locator}');
        }
      }
      final backup = File('${file.path}.game-translator.bak');
      if (createBackup && !await backup.exists()) {
        await backup.writeAsBytes(original, flush: true);
      }
      final temp = File('${file.path}.game-translator.tmp');
      try {
        await temp.writeAsBytes(rebuilt, flush: true);
        final check = await temp.readAsBytes();
        if (check.length != rebuilt.length) {
          throw const FormatException('RPG Maker 临时文件长度校验失败。');
        }
        await temp.rename(file.path);
      } catch (_) {
        if (await temp.exists()) await temp.delete();
        rethrow;
      }
    }
  }
}

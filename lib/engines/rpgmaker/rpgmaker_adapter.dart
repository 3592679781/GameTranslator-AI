import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import '../../core/models/entry.dart';
import '../engine_adapter.dart';

class RpgMakerAdapter implements EngineAdapter {
  @override String get id => 'rpgmaker';
  @override String get displayName => 'RPG Maker MV/MZ';

  @override
  Future<bool> detect(String directoryUri) async {
    final root = Directory(directoryUri);
    return await File(p.join(root.path, 'www', 'data', 'Map001.json')).exists() ||
        await Directory(p.join(root.path, 'data')).exists() &&
        (await Directory(p.join(root.path, 'data')).list().any((e) => p.basename(e.path).startsWith('Map') && e.path.endsWith('.json')));
  }

  @override
  Future<List<TranslationEntry>> extract(String directoryUri) async {
    final root = Directory(directoryUri);
    final dataDir = Directory(p.join(root.path, 'www', 'data')).existsSync()
        ? Directory(p.join(root.path, 'www', 'data')) : Directory(p.join(root.path, 'data'));
    final result = <TranslationEntry>[];
    await for (final entity in dataDir.list()) {
      if (entity is! File || !entity.path.endsWith('.json')) continue;
      final name = p.basename(entity.path);
      if (!(name.startsWith('Map') || const {'CommonEvents.json','Troops.json','Actors.json','Classes.json','Items.json','Weapons.json','Armors.json','Skills.json','States.json','Enemies.json','System.json','MapInfos.json','Tilesets.json','Animations.json'}.contains(name))) continue;
      dynamic json;
      try { json = jsonDecode(await entity.readAsString()); } catch (_) { continue; }
      _walk(json, p.relative(entity.path, from: root.path), r'$', result);
    }
    return result;
  }

  void _walk(dynamic node, String file, String path, List<TranslationEntry> out) {
    if (node is Map) {
      for (final entry in node.entries) {
        final key = entry.key.toString();
        final child = entry.value;
        final childPath = '$path.${key.replaceAll('.', r'\.')}' ;
        if (child is String && child.trim().isNotEmpty && _isTranslatableKey(key, path)) {
          out.add(_entry(file, childPath, child));
        } else { _walk(child, file, childPath, out); }
      }
    } else if (node is List) {
      for (var i = 0; i < node.length; i++) {
        final child = node[i];
        final childPath = '$path[$i]';
        if (child is String && child.trim().isNotEmpty && path.contains('.terms')) {
          out.add(_entry(file, childPath, child));
          continue;
        }
        if (child is Map && (child['code'] == 401 || child['code'] == 405)) {
          final code = child['code'];
          final lines = <String>[];
          var cursor = i;
          while (cursor < node.length) {
            final command = node[cursor];
            if (command is! Map || command['code'] != code || command['parameters'] is! List || (command['parameters'] as List).isEmpty) break;
            final line = command['parameters'][0];
            if (line is! String) break;
            lines.add(line);
            cursor++;
          }
          if (lines.isNotEmpty) {
            out.add(_entry(file, '$path#block=$i,${lines.length}', lines.join('\n')));
            i = cursor - 1;
            continue;
          }
        }
        // RPG Maker MZ Show Text (101) can carry a speaker name in
        // parameters[4]. MV files normally omit this field.
        if (child is Map && child['code'] == 101 && child['parameters'] is List) {
          final parameters = child['parameters'] as List;
          if (parameters.length > 4 &&
              parameters[4] is String &&
              (parameters[4] as String).trim().isNotEmpty) {
            out.add(_entry(file, '$childPath.parameters[4]', parameters[4] as String));
          }
        }
        if (child is Map && child['code'] == 102 && child['parameters'] is List && (child['parameters'] as List).isNotEmpty) {
          final options = child['parameters'][0];
          if (options is List) {
            for (var j = 0; j < options.length; j++) {
              if (options[j] is String && (options[j] as String).trim().isNotEmpty) {
                out.add(_entry(file, '$childPath.parameters[0][$j]', options[j] as String));
              }
            }
          }
        } else if (child is Map && (child['code'] == 320 || child['code'] == 324 || child['code'] == 325) && child['parameters'] is List) {
          final parameters = child['parameters'] as List;
          if (parameters.length > 1 && parameters[1] is String && (parameters[1] as String).trim().isNotEmpty) {
            out.add(_entry(file, '$childPath.parameters[1]', parameters[1] as String));
          }
        }
        _walk(child, file, childPath, out);
      }
    }
  }

  bool _isTranslatableKey(String key, String path) =>
      const {'name','description','nickname','profile','message1','message2','message3','message4','gameTitle','currencyUnit'}.contains(key) ||
      path.contains('.terms.') || path.endsWith('.terms');

  TranslationEntry _entry(String file, String locator, String source) {
    final id = sha1.convert(utf8.encode('rpgmaker|$file|$locator')).toString();
    return TranslationEntry(id: id, file: file, locator: locator, source: source);
  }

  @override
  Future<void> apply(String directoryUri, List<TranslationEntry> entries, {required bool createBackup, String? targetLanguage}) async {
    final grouped = <String, List<TranslationEntry>>{};
    for (final entry in entries.where((e) => e.target != null && e.target!.isNotEmpty)) {
      grouped.putIfAbsent(entry.file, () => []).add(entry);
    }

    // Preflight every affected file before touching any original file. This
    // prevents a stale locator in a later map from leaving earlier maps
    // already translated.
    final prepared = <({File file, String original, String updated, File temp})>[];
    try {
      for (final group in grouped.entries) {
        final file = File(p.join(directoryUri, group.key));
        if (!await file.exists()) {
          throw FileSystemException('RPG Maker JSON 文件不存在', file.path);
        }
        final original = await file.readAsString(encoding: utf8);
        final data = jsonDecode(original);
        final seenLocators = <String>{};

        for (final entry in group.value) {
          if (!seenLocators.add(entry.locator)) {
            throw FormatException('RPG Maker 定位符重复，拒绝写回: ${entry.locator}');
          }
          final block = RegExp(r'#block=(\d+),(\d+).firstMatch(entry.locator);
          final current = block == null
              ? _resolvePath(data, entry.locator)
              : _readBlockSource(data, entry.locator);
          if (current is! String || current != entry.source) {
            throw FormatException('RPG Maker 原文已变化，拒绝覆盖: ${entry.locator}');
          }
        }

        for (final entry in group.value) {
          _setAtLocator(data, entry.locator, entry.target!);
        }
        final updated = const JsonEncoder.withIndent('  ').convert(data);
        jsonDecode(updated);
        final temp = File('${file.path}.game-translator.tmp');
        if (await temp.exists()) await temp.delete();
        prepared.add((file: file, original: original, updated: updated, temp: temp));
        await temp.writeAsString(updated, encoding: utf8, flush: true);
        jsonDecode(await temp.readAsString(encoding: utf8));
      }

      // Backups are created only after all files have passed validation and
      // their temporary JSON files have been parsed successfully.
      if (createBackup) {
        for (final item in prepared) {
          final backup = File('${item.file.path}.game-translator.bak');
          if (!await backup.exists()) {
            await backup.writeAsString(item.original, encoding: utf8, flush: true);
          }
        }
      }

      // Each individual file replacement is atomic on the Android/Linux
      // filesystem. All predictable parse/locator failures happened above.
      for (final item in prepared) {
        await item.temp.rename(item.file.path);
      }
    } finally {
      for (final item in prepared) {
        if (await item.temp.exists()) await item.temp.delete();
      }
    }
  }

  String _readBlockSource(dynamic root, String locator) {
    final match = RegExp(r'#block=(\d+),(\d+)$').firstMatch(locator);
    if (match == null) throw FormatException('RPG Maker 文本块定位符无效: $locator');
    final list = _resolvePath(root, locator.substring(0, match.start));
    final start = int.parse(match.group(1)!);
    final count = int.parse(match.group(2)!);
    if (list is! List || count < 1 || start < 0 || start + count > list.length) {
      throw FormatException('无法定位 RPG Maker 连续文本块: $locator');
    }
    final lines = <String>[];
    int? commandCode;
    for (var i = start; i < start + count; i++) {
      final command = list[i];
      if (command is! Map ||
          (command['code'] != 401 && command['code'] != 405) ||
          command['parameters'] is! List ||
          (command['parameters'] as List).isEmpty ||
          command['parameters'][0] is! String) {
        throw FormatException('RPG Maker 文本块结构已变化: $locator');
      }
      final code = command['code'] as int;
      commandCode ??= code;
      if (code != commandCode) {
        throw FormatException('RPG Maker 文本块命令类型不一致: $locator');
      }
      lines.add(command['parameters'][0] as String);
    }
    return lines.join('\n');
  }

  void _setAtLocator(dynamic root, String locator, String value) {
    final block = RegExp(r'#block=(\d+),(\d+)$').firstMatch(locator);
    if (block != null) {
      final listPath = locator.substring(0, block.start);
      final start = int.parse(block.group(1)!);
      final count = int.parse(block.group(2)!);
      final list = _resolvePath(root, listPath);
      if (list is! List || start < 0 || start + count > list.length) {
        throw FormatException('无法定位 RPG Maker 连续文本块: $locator');
      }
      final lines = value.split('\n');
      final fitted = lines.length <= count
          ? [...lines, ...List.filled(count - lines.length, '')]
          : [...lines.take(count - 1), lines.skip(count - 1).join(' ')];
      for (var i = 0; i < count; i++) {
        final command = list[start + i];
        if (command is! Map || command['parameters'] is! List || (command['parameters'] as List).isEmpty) {
          throw FormatException('RPG Maker 文本块结构已变化: $locator');
        }
        command['parameters'][0] = fitted[i];
      }
      return;
    }

    final parts = _pathSegments(locator);
    if (parts.isEmpty) throw FormatException('JSON 定位符为空: ' + locator);
    dynamic current = root;
    for (var i = 0; i < parts.length; i++) {
      final key = parts[i];
      final isLast = i == parts.length - 1;
      if (current is Map && key is String) {
        if (!current.containsKey(key)) throw FormatException('JSON 键不存在: ' + locator);
        if (isLast) {
          current[key] = value;
        } else {
          current = current[key];
        }
      } else if (current is List && key is int && key >= 0 && key < current.length) {
        if (isLast) {
          current[key] = value;
        } else {
          current = current[key];
        }
      } else {
        throw FormatException('无法定位 JSON 路径: ' + locator);
      }
    }
  }

  List<Object> _pathSegments(String locator) {
    final result = <Object>[];
    var i = locator.startsWith(r'$') ? 1 : 0;
    while (i < locator.length) {
      if (locator[i] == '.') {
        i++;
        final key = StringBuffer();
        while (i < locator.length && locator[i] != '.' && locator[i] != '[') {
          if (locator[i] == r'\' && i + 1 < locator.length) {
            key.write(locator[i + 1]);
            i += 2;
          } else {
            key.write(locator[i]);
            i++;
          }
        }
        if (key.isNotEmpty) result.add(key.toString());
      } else if (locator[i] == '[') {
        final close = locator.indexOf(']', i + 1);
        if (close < 0) throw FormatException('JSON 数组定位符格式错误: ' + locator);
        final index = int.tryParse(locator.substring(i + 1, close));
        if (index == null) throw FormatException('JSON 数组索引无效: ' + locator);
        result.add(index);
        i = close + 1;
      } else {
        i++;
      }
    }
    return result;
  }

  dynamic _resolvePath(dynamic root, String locator) {
    dynamic current = root;
    for (final key in _pathSegments(locator)) {
      if (current is Map && key is String && current.containsKey(key)) {
        current = current[key];
      } else if (current is List && key is int && key >= 0 && key < current.length) {
        current = current[key];
      } else {
        throw FormatException('无法定位 JSON 路径: ' + locator);
      }
    }
    return current;
  }
}
).firstMatch(entry.locator);
          final current = block == null
              ? _resolvePath(data, entry.locator)
              : _readBlockSource(data, entry.locator);
          if (current is! String || current != entry.source) {
            throw FormatException('RPG Maker 原文已变化，拒绝覆盖: ${entry.locator}');
          }
        }

        for (final entry in group.value) {
          _setAtLocator(data, entry.locator, entry.target!);
        }
        final updated = const JsonEncoder.withIndent('  ').convert(data);
        jsonDecode(updated);
        final temp = File('${file.path}.game-translator.tmp');
        if (await temp.exists()) await temp.delete();
        prepared.add((file: file, original: original, updated: updated, temp: temp));
        await temp.writeAsString(updated, encoding: utf8, flush: true);
        jsonDecode(await temp.readAsString(encoding: utf8));
      }

      // Backups are created only after all files have passed validation and
      // their temporary JSON files have been parsed successfully.
      if (createBackup) {
        for (final item in prepared) {
          final backup = File('${item.file.path}.game-translator.bak');
          if (!await backup.exists()) {
            await backup.writeAsString(item.original, encoding: utf8, flush: true);
          }
        }
      }

      // Each individual file replacement is atomic on the Android/Linux
      // filesystem. All predictable parse/locator failures happened above.
      for (final item in prepared) {
        await item.temp.rename(item.file.path);
      }
    } finally {
      for (final item in prepared) {
        if (await item.temp.exists()) await item.temp.delete();
      }
    }
  }

  String _readBlockSource(dynamic root, String locator) {
    final match = RegExp(r'#block=(\d+),(\d+)$').firstMatch(locator);
    if (match == null) throw FormatException('RPG Maker 文本块定位符无效: $locator');
    final list = _resolvePath(root, locator.substring(0, match.start));
    final start = int.parse(match.group(1)!);
    final count = int.parse(match.group(2)!);
    if (list is! List || count < 1 || start < 0 || start + count > list.length) {
      throw FormatException('无法定位 RPG Maker 连续文本块: $locator');
    }
    final lines = <String>[];
    int? commandCode;
    for (var i = start; i < start + count; i++) {
      final command = list[i];
      if (command is! Map ||
          (command['code'] != 401 && command['code'] != 405) ||
          command['parameters'] is! List ||
          (command['parameters'] as List).isEmpty ||
          command['parameters'][0] is! String) {
        throw FormatException('RPG Maker 文本块结构已变化: $locator');
      }
      final code = command['code'] as int;
      commandCode ??= code;
      if (code != commandCode) {
        throw FormatException('RPG Maker 文本块命令类型不一致: $locator');
      }
      lines.add(command['parameters'][0] as String);
    }
    return lines.join('\n');
  }

  void _setAtLocator(dynamic root, String locator, String value) {
    final block = RegExp(r'#block=(\d+),(\d+)$').firstMatch(locator);
    if (block != null) {
      final listPath = locator.substring(0, block.start);
      final start = int.parse(block.group(1)!);
      final count = int.parse(block.group(2)!);
      final list = _resolvePath(root, listPath);
      if (list is! List || start < 0 || start + count > list.length) {
        throw FormatException('无法定位 RPG Maker 连续文本块: $locator');
      }
      final lines = value.split('\n');
      final fitted = lines.length <= count
          ? [...lines, ...List.filled(count - lines.length, '')]
          : [...lines.take(count - 1), lines.skip(count - 1).join(' ')];
      for (var i = 0; i < count; i++) {
        final command = list[start + i];
        if (command is! Map || command['parameters'] is! List || (command['parameters'] as List).isEmpty) {
          throw FormatException('RPG Maker 文本块结构已变化: $locator');
        }
        command['parameters'][0] = fitted[i];
      }
      return;
    }

    final parts = _pathSegments(locator);
    if (parts.isEmpty) throw FormatException('JSON 定位符为空: ' + locator);
    dynamic current = root;
    for (var i = 0; i < parts.length; i++) {
      final key = parts[i];
      final isLast = i == parts.length - 1;
      if (current is Map && key is String) {
        if (!current.containsKey(key)) throw FormatException('JSON 键不存在: ' + locator);
        if (isLast) {
          current[key] = value;
        } else {
          current = current[key];
        }
      } else if (current is List && key is int && key >= 0 && key < current.length) {
        if (isLast) {
          current[key] = value;
        } else {
          current = current[key];
        }
      } else {
        throw FormatException('无法定位 JSON 路径: ' + locator);
      }
    }
  }

  List<Object> _pathSegments(String locator) {
    final result = <Object>[];
    var i = locator.startsWith(r'$') ? 1 : 0;
    while (i < locator.length) {
      if (locator[i] == '.') {
        i++;
        final key = StringBuffer();
        while (i < locator.length && locator[i] != '.' && locator[i] != '[') {
          if (locator[i] == r'\' && i + 1 < locator.length) {
            key.write(locator[i + 1]);
            i += 2;
          } else {
            key.write(locator[i]);
            i++;
          }
        }
        if (key.isNotEmpty) result.add(key.toString());
      } else if (locator[i] == '[') {
        final close = locator.indexOf(']', i + 1);
        if (close < 0) throw FormatException('JSON 数组定位符格式错误: ' + locator);
        final index = int.tryParse(locator.substring(i + 1, close));
        if (index == null) throw FormatException('JSON 数组索引无效: ' + locator);
        result.add(index);
        i = close + 1;
      } else {
        i++;
      }
    }
    return result;
  }

  dynamic _resolvePath(dynamic root, String locator) {
    dynamic current = root;
    for (final key in _pathSegments(locator)) {
      if (current is Map && key is String && current.containsKey(key)) {
        current = current[key];
      } else if (current is List && key is int && key >= 0 && key < current.length) {
        current = current[key];
      } else {
        throw FormatException('无法定位 JSON 路径: ' + locator);
      }
    }
    return current;
  }
}

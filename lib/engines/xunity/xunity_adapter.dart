import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import '../../core/models/entry.dart';
import '../engine_adapter.dart';

class XUnityAdapter implements EngineAdapter {
  @override String get id => 'xunity';
  @override String get displayName => 'Unity · XUnity.AutoTranslator';
  @override Future<bool> detect(String directoryUri) async =>
      await Directory(p.join(directoryUri, 'BepInEx', 'Translation')).exists() ||
      await Directory(p.join(directoryUri, 'BepInEx', 'config', 'Translation')).exists();

  @override
  Future<List<TranslationEntry>> extract(String directoryUri) async {
    final candidates = [
      Directory(p.join(directoryUri, 'BepInEx', 'Translation')),
      Directory(p.join(directoryUri, 'BepInEx', 'config', 'Translation')),
    ];
    final root = candidates.firstWhere((d) => d.existsSync(), orElse: () => candidates.first);
    final entries = <TranslationEntry>[];
    if (!await root.exists()) return entries;
    await for (final entity in root.list(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.txt') || const {'_Substitutions.txt', '_Preprocessors.txt'}.contains(p.basename(entity.path))) continue;
      final lines = await entity.readAsLines();
      for (var i=0;i<lines.length;i++) {
        final line = lines[i];
        final split = line.indexOf('=');
        if (split <= 0) continue;
        final source = _decode(line.substring(0, split));
        if (source.trim().isEmpty) continue;
        final locator = 'line:${i+1}';
        entries.add(TranslationEntry(id: sha1.convert(utf8.encode('xunity|${p.relative(entity.path, from: directoryUri)}|$locator')).toString(), file: p.relative(entity.path, from: directoryUri), locator: locator, source: source));
      }
    }
    return entries;
  }

  @override
  Future<void> apply(String directoryUri, List<TranslationEntry> entries, {required bool createBackup}) async {
    final grouped = <String,List<TranslationEntry>>{};
    for (final e in entries.where((e) => e.target?.isNotEmpty == true)) { grouped.putIfAbsent(e.file, () => []).add(e); }
    for (final group in grouped.entries) {
      final file = File(p.join(directoryUri, group.key));
      if (createBackup) await file.copy('${file.path}.game-translator.bak');
      final lines = await file.readAsLines();
      for (final e in group.value) {
        final index = int.parse(e.locator.substring(5))-1;
        final split = lines[index].indexOf('=');
        lines[index] = '${lines[index].substring(0, split)}=${_encode(e.target!)}';
      }
      await file.writeAsString('${lines.join('\n')}\n', encoding: utf8);
    }
  }

  String _decode(String value) => value.replaceAll('\\n', '\n').replaceAll('\\\\', '\\');
  String _encode(String value) => value.replaceAll('\\', '\\\\').replaceAll('\n', '\\n');
}

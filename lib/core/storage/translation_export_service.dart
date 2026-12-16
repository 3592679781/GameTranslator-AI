import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/entry.dart';

class TranslationExport {
  const TranslationExport({
    required this.directoryPath,
    required this.resultFilePath,
    required this.guideFilePath,
    required this.translatedCount,
  });

  final String directoryPath;
  final String resultFilePath;
  final String guideFilePath;
  final int translatedCount;
}

/// Saves a portable copy of the translated strings and engine-specific
/// replacement instructions. This never modifies the original game folder.
class TranslationExportService {
  static const _channel = MethodChannel('game_translator_ai/files');

  Future<String> _saveToDownloads({
    required String fileName,
    required String mimeType,
    required String relativePath,
    required String content,
  }) async {
    final uri = await _channel.invokeMethod<String>('saveToDownloads', {
      'fileName': fileName,
      'mimeType': mimeType,
      'relativePath': relativePath,
      'contentBase64': base64Encode(utf8.encode(content)),
    });
    if (uri == null || uri.isEmpty) throw StateError('Android 未返回下载文件 URI');
    return uri;
  }

  Future<TranslationExport> save({
    required String projectName,
    required String engineId,
    required String engineName,
    required String sourceLanguage,
    required String targetLanguage,
    required List<TranslationEntry> entries,
  }) async {
    final translated = entries.where((entry) => entry.target?.isNotEmpty == true).toList();
    final safeName = projectName.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final stamp = DateTime.now().toIso8601String().replaceAll(':', '-');
        final payload = <String, Object?>{
      'app': 'GameTranslator-AI',
      'project': projectName,
      'engineId': engineId,
      'engineName': engineName,
      'sourceLanguage': sourceLanguage,
      'targetLanguage': targetLanguage,
      'exportedAt': DateTime.now().toIso8601String(),
      'translatedCount': translated.length,
      'totalCount': entries.length,
      'entries': translated.map((entry) => {
        'file': entry.file,
        'locator': entry.locator,
        'source': entry.source,
        'target': entry.target,
        'speaker': entry.speaker,
        'context': entry.context,
      }).toList(),
    };

    final jsonContent = const JsonEncoder.withIndent('  ').convert(payload);
    final guideContent = _replacementGuide(engineId, engineName, projectName);
    if (Platform.isAndroid) {
      final relativePath = 'Download/GameTranslator/$safeName/$stamp';
      final resultUri = await _saveToDownloads(
        fileName: 'translation_result.json',
        mimeType: 'application/json',
        relativePath: relativePath,
        content: jsonContent,
      );
      final guideUri = await _saveToDownloads(
        fileName: '替换说明.txt',
        mimeType: 'text/plain',
        relativePath: relativePath,
        content: guideContent,
      );
      return TranslationExport(
        directoryPath: relativePath,
        resultFilePath: resultUri,
        guideFilePath: guideUri,
        translatedCount: translated.length,
      );
    }
    final documents = await getApplicationDocumentsDirectory();
    final output = Directory(p.join(documents.path, 'game_translator', 'exports', safeName, stamp));
    await output.create(recursive: true);
    final resultFile = File(p.join(output.path, 'translation_result.json'));
    await resultFile.writeAsString(jsonContent, encoding: utf8, flush: true);
    final guideFile = File(p.join(output.path, '替换说明.txt'));
    await guideFile.writeAsString(guideContent, encoding: utf8, flush: true);
    return TranslationExport(
      directoryPath: output.path,
      resultFilePath: resultFile.path,
      guideFilePath: guideFile.path,
      translatedCount: translated.length,
    );  }

  /// Exports a structured Agent QA report without changing project/game files.
  Future<String> saveQualityReport({
    required String projectName,
    required String reportText,
    required List<Map<String, Object?>> assessments,
    required List<Map<String, Object?>> suggestions,
  }) async {
    final safeName = projectName.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final stamp = DateTime.now().toIso8601String().replaceAll(':', '-');
    final payload = <String, Object?>{
      'app': 'GameTranslator-AI',
      'type': 'agent_quality_report',
      'project': projectName,
      'generatedAt': DateTime.now().toIso8601String(),
      'summary': reportText,
      'assessmentCount': assessments.length,
      'suggestionCount': suggestions.length,
      'assessments': assessments,
      'suggestions': suggestions,
    };
    final jsonContent = const JsonEncoder.withIndent('  ').convert(payload);
    if (Platform.isAndroid) {
      final relativePath = 'Download/GameTranslator/$safeName/QA-$stamp';
      return _saveToDownloads(
        fileName: 'Agent_Quality_Report.json',
        mimeType: 'application/json',
        relativePath: relativePath,
        content: jsonContent,
      );
    }
    final documents = await getApplicationDocumentsDirectory();
    final output = Directory(p.join(
      documents.path, 'game_translator', 'qa_reports', safeName,
    ));
    await output.create(recursive: true);
    final file = File(p.join(output.path, 'Agent_Quality_Report-$stamp.json'));
    await file.writeAsString(jsonContent, encoding: utf8, flush: true);
    return file.path;
  }

  String _replacementGuide(String id, String name, String project) {
    final specific = switch (id) {
      'rpgmaker' => '''
【RPG Maker MV / MZ】
当前导入适配的是 JSON 数据文件。正常写回位置是游戏根目录下的 www/data/（部分项目为 data/），例如 Map001.json、CommonEvents.json。
请保持原有相对目录和文件名，不要把 JSON 放到游戏根目录。替换前关闭游戏并备份原文件。不要替换 www/js、插件或整个 www 目录。
''',
      'renpy' => '''
【Ren'Py】
当前适配的是 game/tl/ 下的 .rpy 翻译脚本。应将对应译文写入原语言目录中的同名脚本，保持 translate 区块、标签和缩进不变。
不要把 .rpy 文件放到 game 根目录，也不要覆盖原始剧情脚本。替换前备份整个 game/tl/ 目标语言目录；修改后可使用 Ren'Py Launcher 重新生成/更新翻译。
''',
      'xunity' => '''
【Unity / XUnity.AutoTranslator】
当前适配的是 BepInEx/Translation/、AutoTranslator/Translation/ 或 Translation/ 中的 .txt 键值翻译文件。
通常按语言目录与 Text 子目录放置，例如 BepInEx/Translation/zh-CN/Text/。每行保持 原文=译文 格式，不能破坏转义符。不要替换 UnityPlayer.dll、GameAssembly.dll 或 UnityCrashHandler64.exe；它们只是引擎识别标记。
''',
      'godot' => '''
【Godot】
规划支持 CSV / PO 翻译资源。CSV 应放回项目原有的翻译资源路径并保持表头、列名与键值不变；PO 应保持 msgid、msgctxt、复数项结构，仅更新对应 msgstr。当前版本尚未提供 Godot 原生写回，不能直接把本导出 JSON 改名为 .csv/.po 覆盖。
''',
      'visionaire' => '''
【Visionaire Studio】
建议在 Visionaire Studio 中使用其官方导出/导入流程处理 PO 或 CSV。保留原始 ID、msgid 和上下文，只导入对应译文列。当前版本尚未提供 Visionaire 原生写回，不能直接覆盖项目数据库或场景文件。
''',
      'tyranoscript' => '''
【TyranoScript】
剧本通常位于 data/scenario/，扩展名为 .ks。写回时必须保留 [tag]、宏、参数、跳转标签与控制指令，只替换可翻译对白。当前版本尚未提供原生写回，请勿直接用导出 JSON 覆盖 .ks。
''',
      'kirikiri' => '''
【Kirikiri / KAG】
剧本常见为 .ks，启动脚本可能为 startup.tjs。必须保留 [tag]、@tag、宏、表达式和跳转目标。XP3 封包或加密资源不能当作普通文本文件替换。当前版本尚未提供原生写回。
''',
      'saki' => '''
【SakiEngine / SakiEngine2】
已规划识别 .sks（部分 SakiEngine2 项目可能含 .rpy）。必须保留演出指令、脚本控制符与多语言片段。SakiPack 等封包不能直接按文本文件覆盖。当前版本尚未提供经过验证的原生写回。
''',
      'rpgmaker_xp' => '''
【RPG Maker XP】
原生数据通常是 Data/*.rxdata（二进制 Ruby Marshal）。不能用文本编辑器或 JSON 导出文件覆盖。应使用兼容 XP 的导出/导入工具，或等待应用提供经过验证的 Marshal 写回。
''',
      'rpgmaker_vx' => '''
【RPG Maker VX】
原生数据通常是 Data/*.rvdata（二进制 Ruby Marshal）。必须使用 VX 对应的数据格式工具，不能与 XP 的 .rxdata 或 VX Ace 的 .rvdata2 混用。
''',
      'rpgmaker_vx_ace' => '''
【RPG Maker VX Ace】
原生数据通常是 Data/*.rvdata2（二进制 Ruby Marshal）。必须使用 VX Ace 对应的数据格式工具，不能把 JSON/CSV/文本导出直接覆盖到 .rvdata2。
''',
      _ => '''
【$name】
请先确认适配器支持的文件格式和原始相对路径。不要将 translation_result.json 直接覆盖到游戏资源。当前导出仅保存译文与定位信息。
''',
    };
    return '''
GameTranslator-AI 翻译文件替换说明

项目：$project
引擎：$name

一、导出文件
- translation_result.json：本次翻译结果与源文件相对路径、定位信息。
- 替换说明.txt：当前引擎的文件位置和注意事项。

二、重要安全提示
- Android 默认导出到公共下载目录：Download/GameTranslator/项目名/时间戳/；其他平台保存到应用文档目录。
- 本次导出不会自动修改游戏原文件。
- 只有在应用明确显示该引擎支持原生写回时，才使用“备份并写回游戏文件”。
- 写回前应关闭游戏；应用会先备份待修改文件。不要手动把 JSON 导出文件改名成游戏资源文件。

三、引擎专属说明
$specific
''';
  }
}

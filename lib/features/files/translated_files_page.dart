import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/translation/translation_eligibility.dart';

import '../../core/models/entry.dart';
import '../../core/storage/storage_providers.dart';
import '../projects/project_session.dart';

class TranslatedFilesPage extends ConsumerStatefulWidget {
  const TranslatedFilesPage({super.key, this.onSupplementTranslations});
  final Future<void> Function()? onSupplementTranslations;
  @override
  ConsumerState<TranslatedFilesPage> createState() => _TranslatedFilesPageState();
}

class _TranslatedFilesPageState extends ConsumerState<TranslatedFilesPage> {
  static const MethodChannel _channel = MethodChannel('game_translator_ai/files');
  late Future<List<Map<String, dynamic>>> _filesFuture;
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    _filesFuture = _loadFiles();
  }

  Future<List<Map<String, dynamic>>> _loadFiles() async {
    final rows = await _channel.invokeListMethod<dynamic>('listTranslatedFiles') ?? [];
    return rows.whereType<Map>().map((row) => Map<String, dynamic>.from(row)).toList();
  }

  Future<void> _refresh() async {
    if (_refreshing || !mounted) return;
    setState(() {
      _refreshing = true;
      _filesFuture = _loadFiles();
    });
    try {
      await _filesFuture;
    } catch (_) {
      // FutureBuilder displays the error and retry action. Do not let the
      // refresh button leak an unhandled asynchronous exception.
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  String _formatSize(dynamic value) {
    final bytes = (value as num?)?.toInt() ?? 0;
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  String _formatDate(dynamic value) {
    final seconds = (value as num?)?.toInt() ?? 0;
    if (seconds <= 0) return '时间未知';
    final date = DateTime.fromMillisecondsSinceEpoch(seconds * 1000).toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${date.year}-${two(date.month)}-${two(date.day)} ${two(date.hour)}:${two(date.minute)}';
  }

  Future<void> _open(Map<String, dynamic> file) async {
    try {
      await _channel.invokeMethod<bool>('openDownloadFile', {
        'uri': file['uri'],
        'mimeType': file['mimeType'] ?? 'application/octet-stream',
      });
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('无法打开文件：$error')));
    }
  }

  Future<void> _openFolder() async {
    try {
      await _channel.invokeMethod<bool>('openDownloadsFolder');
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('无法打开 Download/GameTranslator：$error')));
    }
  }

  String _entryKey(String file, String locator, String source) =>
      '${file.trim()}\\u0000${locator.trim()}\\u0000${source}';

  Future<void> _importTranslationJson() async {
    try {
      final picked = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['json'],
      );
      if (picked.isEmpty) return;
      final selected = picked.single;
      final selectedPath = selected.path;
      if (selectedPath == null || selectedPath.isEmpty) {
        throw StateError('文件选择器没有返回可读取的文件路径，请重新选择本地 JSON 文件。');
      }
      final selectedFile = File(selectedPath);
      if (!await selectedFile.exists()) {
        throw StateError('所选文件已不存在或无法访问，请重新选择。');
      }
      final decoded = jsonDecode(await selectedFile.readAsString(encoding: utf8));
      if (decoded is! Map<String, dynamic> ||
          decoded['entries'] is! List) {
        throw const FormatException('无法识别此译文文件：需要包含 entries 数组的 JSON。');
      }
      final session = ref.read(projectSessionProvider);
      final project = session.project;
      if (project == null) throw StateError('请先到「项目」页面选择目标游戏项目，再导入译文。');
      final engineId = decoded['engineId']?.toString();
      final engineMismatch = engineId != null && engineId.isNotEmpty && engineId != project.engineId;
      final repository = ref.read(entryRepositoryProvider);
      final projectId = repository.projectIdFor(project.rootUri);
      final current = session.entries.isNotEmpty
          ? session.entries
          : await repository.loadEntries(projectId);
      if (current.isEmpty) throw StateError('当前项目还没有提取文本，无法匹配译文定位信息。');

      final queues = <String, List<int>>{};
      final sourceQueues = <String, List<int>>{};
      for (var i = 0; i < current.length; i++) {
        final entry = current[i];
        queues.putIfAbsent(_entryKey(entry.file, entry.locator, entry.source), () => []).add(i);
        sourceQueues.putIfAbsent(entry.source, () => []).add(i);
      }
      final updated = [...current];
      var imported = 0;
      var unmatched = 0;
      var protectedManual = 0;
      var exactMatched = 0;
      var sourceMatched = 0;
      var ambiguous = 0;
      var existingTranslations = 0;
      var incompleteSourceRows = 0;
      final rows = decoded['entries'] as List<dynamic>;
      for (final raw in rows) {
        if (raw is! Map) { unmatched++; continue; }
        final file = raw['file']?.toString() ?? '';
        final locator = raw['locator']?.toString() ?? '';
        final source = raw['source']?.toString() ?? '';
        final target = raw['target']?.toString() ?? '';
        if (source.isEmpty) {
          unmatched++;
          continue;
        }
        if (target.trim().isEmpty) {
          incompleteSourceRows++;
          continue;
        }
        final exactCandidates = queues[_entryKey(file, locator, source)];
        int? index;
        if (exactCandidates != null && exactCandidates.isNotEmpty) {
          index = exactCandidates.removeAt(0);
          sourceQueues[source]?.remove(index);
          exactMatched++;
        } else {
          final sourceCandidates = sourceQueues[source];
          if (sourceCandidates == null || sourceCandidates.isEmpty) {
            unmatched++;
            continue;
          }
          if (sourceCandidates.length != 1) {
            ambiguous++;
            unmatched++;
            continue;
          }
          index = sourceCandidates.removeAt(0);
          sourceMatched++;
        }
        final existing = updated[index];
        if (existing.status == EntryStatus.edited && existing.target?.trim().isNotEmpty == true) {
          protectedManual++;
          continue;
        }
        if (existing.target?.trim().isNotEmpty == true) existingTranslations++;
        updated[index] = existing.copyWith(
          target: target,
          status: EntryStatus.translated,
        );
        imported++;
      }
      if (imported == 0 && incompleteSourceRows == 0) {
        throw StateError('没有匹配并导入任何译文（未匹配 $unmatched 条，其中重复原文无法安全判断 $ambiguous 条，受保护的手动修改 $protectedManual 条）。请确认当前项目已提取文本，并选择对应游戏的译文文件。');
      }
      final confirm = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('确认导入译文'),
          content: Text('目标项目：${project.name}\n文件条目：${rows.length}\n可导入：$imported 条\n精确定位匹配：$exactMatched 条\n按唯一原文恢复：$sourceMatched 条\n未匹配：$unmatched 条\n重复原文无法判断：$ambiguous 条\n将覆盖已有普通译文：$existingTranslations 条\n保留手动修改：$protectedManual 条\n${engineMismatch ? '\n警告：文件引擎为 $engineId，当前项目为 ${project.engineId}。' : ''}\n\n只有确认后才会写入当前项目；手动编辑过的译文不会被覆盖。'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('确认导入 / 覆盖')),
          ],
        ),
      );
      if (confirm != true) return;
      await repository.saveEntries(projectId, updated);
      ref.read(projectSessionProvider.notifier).updateEntries(updated);
      final pendingByFile = <String, int>{};
      for (final entry in updated) {
        // Only rows that can actually be translated and still lack a target
        // count as pending; symbol/control-only rows can never be completed.
        if (TranslationEligibility.isDone(entry.source, entry.target)) continue;
        pendingByFile.update(entry.file, (count) => count + 1, ifAbsent: () => 1);
      }
      final pendingFiles = pendingByFile.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      final pendingCount = pendingByFile.values.fold<int>(0, (sum, value) => sum + value);
      if (!mounted) return;
      final startSupplement = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('译文导入完成'),
          content: SizedBox(
            width: double.maxFinite,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('已导入 $imported 条；当前项目剩余待翻译 $pendingCount 条，分布在 ${pendingFiles.length} 个文件。'),
                  const SizedBox(height: 10),
                  if (pendingFiles.isEmpty)
                    const Text('当前项目所有可识别文本均已有译文。')
                  else ...[
                    const Text('待翻译文件（按剩余条目数排序）：'),
                    const SizedBox(height: 6),
                    ...pendingFiles.take(20).map((item) => Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text('• ${item.key}（${item.value} 条）'),
                    )),
                    if (pendingFiles.length > 20)
                      Text('另有 ${pendingFiles.length - 20} 个文件未显示。'),
                    const SizedBox(height: 6),
                    const Text('返回「翻译任务」点击“继续 / 翻译剩余条目”，只会处理没有译文的条目。'),
                  ],
                  const SizedBox(height: 8),
                  Text('精确定位匹配 $exactMatched；按唯一原文恢复 $sourceMatched；译文文件中空白译文 $incompleteSourceRows；未匹配 $unmatched；保留手动修改 $protectedManual。'),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('稍后补充')),
            if (pendingCount > 0)
              FilledButton.icon(
                onPressed: () => Navigator.pop(dialogContext, true),
                icon: const Icon(Icons.play_arrow),
                label: const Text('立即补充翻译'),
              )
            else
              FilledButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('完成')),
          ],
        ),
      );
      if (startSupplement == true) {
        final start = widget.onSupplementTranslations;
        if (start != null) {
          await start();
        } else if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('请切换到「翻译」页面，点击「继续 / 翻译剩余条目」。')),
          );
        }
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('导入翻译失败：$error')),
      );
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('已翻译文件'),
      actions: [
        IconButton(tooltip: '刷新', onPressed: _refreshing ? null : _refresh, icon: _refreshing ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.refresh)),
        IconButton(tooltip: '导入已有译文到当前项目', onPressed: _importTranslationJson, icon: const Icon(Icons.file_download_outlined)),
        IconButton(tooltip: '打开下载目录', onPressed: _openFolder, icon: const Icon(Icons.folder_open)),
      ],
    ),
    body: Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Align(alignment: Alignment.centerLeft, child: Text(
            '导入到当前项目：点右上角下载图标，选择 translation_result.json。不要选择「替换说明.txt」。',
            style: Theme.of(context).textTheme.bodySmall,
          )),
        ),
        Expanded(child: FutureBuilder<List<Map<String, dynamic>>>(
      future: _filesFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return Center(child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.folder_off_outlined, size: 42),
              const SizedBox(height: 12),
              Text('读取 Download 文件失败：${snapshot.error}', textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton.tonal(onPressed: _refresh, child: const Text('重试')),
            ]),
          ));
        }
        final files = snapshot.data ?? [];
        if (files.isEmpty) {
          return Center(child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.folder_open_outlined, size: 52),
              const SizedBox(height: 14),
              const Text('还没有找到已导出的翻译文件', style: TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              const Text('完成一次翻译后，结果会自动保存到 Download/GameTranslator。', textAlign: TextAlign.center),
              const SizedBox(height: 14),
              OutlinedButton.icon(onPressed: _openFolder, icon: const Icon(Icons.open_in_new), label: const Text('打开 Download 文件夹')),
            ]),
          ));
        }
        return RefreshIndicator(
          onRefresh: _refresh,
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
            itemCount: files.length,
            separatorBuilder: (_, __) => const SizedBox(height: 8),
            itemBuilder: (context, index) {
              final file = files[index];
              final name = file['name']?.toString() ?? '未命名文件';
              final path = file['relativePath']?.toString() ?? 'Download/GameTranslator/';
              final isJson = name.toLowerCase().endsWith('.json');
              return Card(child: ListTile(
                leading: CircleAvatar(child: Icon(isJson ? Icons.data_object : Icons.description_outlined)),
                title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text('${path.replaceFirst('Download/', '')}\n${_formatDate(file['dateModified'])} · ${_formatSize(file['size'])}', maxLines: 2, overflow: TextOverflow.ellipsis),
                isThreeLine: true,
                trailing: const Icon(Icons.open_in_new),
                onTap: () => _open(file),
              ));
            },
          ),
        );
      },
    )),
      ],
    ),
  );
}

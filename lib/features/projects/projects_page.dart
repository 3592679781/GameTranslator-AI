import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:open_filex/open_filex.dart';
import '../../core/models/entry.dart';
import '../../core/storage/saf_game_project_service.dart';
import 'project_providers.dart';
import 'project_session.dart';
import '../../core/storage/storage_providers.dart';

class ProjectsPage extends ConsumerStatefulWidget {
  const ProjectsPage({super.key});
  @override ConsumerState<ProjectsPage> createState() => _ProjectsPageState();
}

class _ProjectsPageState extends ConsumerState<ProjectsPage> {
  GameProjectWorkspace? project;
  List<TranslationEntry> entries = [];
  bool busy = false;
  String? message;
  ProjectImportProgress? importProgress;
  String? renpyApkReport;
  Directory? renpyApkWorkspace;
  RenpyApkImportResult? renpyApkImport;
  File? renpyUnsignedApk;
  File? renpySignedApk;
  Map<String, dynamic>? renpySignatureResult;
  bool renpyRpycBridgeAvailable = false;
  int renpyRpaRpycCount = 0;
  bool renpyRpaExtractionFailed = false;

  @override
  void initState() {
    super.initState();
    unawaited(Future.microtask(() async {
      try {
        final restored = await ref.read(safGameProjectServiceProvider).restoreLastProject();
        if (mounted && restored != null) {
          final repo = ref.read(entryRepositoryProvider);
          final savedEntries = await repo.loadEntries(repo.projectIdFor(restored.rootUri));
          if (!mounted) return;
          setState(() { project = restored; entries = savedEntries; message = '已恢复上次项目与 ${savedEntries.length} 条文本记录'; });
          ref.read(projectSessionProvider.notifier).setProject(restored);
          ref.read(projectSessionProvider.notifier).setEntries(savedEntries);
        }
      } catch (_) { /* An expired SAF grant is handled by asking the user to reselect. */ }
    }));
  }


  Future<void> _chooseFolder() async {
    setState(() {
      busy = true;
      message = null;
      importProgress = const ProjectImportProgress(
        stage: ProjectImportStage.selecting, completed: 0, total: 0,
      );
    });
    try {
      final result = await ref.read(safGameProjectServiceProvider).pickAndImport(
        onProgress: (progress) {
          if (mounted) setState(() => importProgress = progress);
        },
      );
      if (!mounted) return;
      setState(() {
        project = result;
        entries = [];
        message = result == null ? '已取消选择' : '已读取 ${result.fileCount} 个候选文本文件';
        if (result == null) importProgress = null;
      });
      ref.read(projectSessionProvider.notifier).setProject(result);
    } catch (error) {
      if (mounted) setState(() {
        importProgress = ProjectImportProgress(
          stage: ProjectImportStage.failed,
          completed: importProgress?.completed ?? 0,
          total: importProgress?.total ?? 0,
          currentFile: importProgress?.currentFile,
        );
        message = '导入失败：$error';
      });
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _openWorkspaceFile(File file) async {
    try {
      final result = await OpenFilex.open(file.path);
      if (!mounted) return;
      if (result.type.toString() != 'ResultType.done') {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('没有可用的外部应用打开该文件：${result.message}')),
        );
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('调用外部应用失败：$error')),
      );
    }
  }

  String _formatBytes(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
    if (bytes >= 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '$bytes B';
  }

  Widget _apkArtifactTile({required String label, required String subtitle, required File file}) {
    return FutureBuilder<int>(
      future: file.exists().then((exists) => exists ? file.length() : 0),
      builder: (context, snapshot) {
        final exists = snapshot.hasData && snapshot.data! > 0;
        return ListTile(
          dense: true,
          contentPadding: const EdgeInsets.only(left: 16, right: 8),
          leading: Icon(exists ? Icons.android : Icons.file_present_outlined,
              color: exists ? Theme.of(context).colorScheme.primary : Theme.of(context).colorScheme.onSurfaceVariant),
          title: Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
          subtitle: Text(exists ? '${_formatBytes(snapshot.data!)} · $subtitle' : '尚未生成 · $subtitle'),
          trailing: exists ? IconButton(
            tooltip: '打开 APK',
            icon: const Icon(Icons.open_in_new),
            onPressed: () => _openWorkspaceFile(file),
          ) : const Icon(Icons.hourglass_empty, size: 18),
        );
      },
    );
  }

  Future<void> _showApkWorkspaceManager() async {
    if (busy) return;
    var workspaces = await ref.read(safGameProjectServiceProvider).listRenpyApkWorkspaces();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, refresh) => SafeArea(
          child: SizedBox(
            height: MediaQuery.of(context).size.height * 0.78,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 4, 18, 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('APK 工作区', style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 4),
                  Text('每个工作区都是独立副本。状态会区分原始 APK 副本、已写入翻译待重建、已内嵌翻译待签名、已内嵌翻译且已签名。删除工作区不会删除手机上原始 APK，也不会卸载已安装游戏。', style: Theme.of(context).textTheme.bodySmall),
                  const SizedBox(height: 12),
                  Expanded(
                    child: workspaces.isEmpty
                      ? const Center(child: Text('还没有 APK 工作区。点击“选择 APK 并自动导入”后会在这里显示。'))
                      : ListView.separated(
                          itemCount: workspaces.length,
                          separatorBuilder: (_, __) => const Divider(height: 1),
                          itemBuilder: (context, index) {
                            final item = workspaces[index];
                            final date = item.modified;
                            final source = item.sourceApk;
                            final unsigned = File('${item.directory.path}${Platform.pathSeparator}rebuilt${Platform.pathSeparator}game-translated-unsigned.apk');
                            final signed = File('${item.directory.path}${Platform.pathSeparator}rebuilt${Platform.pathSeparator}game-translated-signed.apk');
                            return Card(
                              margin: const EdgeInsets.symmetric(vertical: 6),
                              clipBehavior: Clip.antiAlias,
                              child: Column(
                                children: [
                                  ListTile(
                                    leading: const CircleAvatar(child: Icon(Icons.folder_zip_outlined)),
                                    title: Text(item.directory.path.split(Platform.pathSeparator).last, maxLines: 1, overflow: TextOverflow.ellipsis),
                                    subtitle: Text('${item.statusLabel} · ${item.translationFileCount} 个翻译脚本 · ${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}'),
                                    trailing: PopupMenuButton<String>(
                                      onSelected: (action) async {
                                        if (action == 'delete') {
                                          final ok = await showDialog<bool>(
                                            context: context,
                                            builder: (dialogContext) => AlertDialog(
                                              title: const Text('删除 APK 工作区？'),
                                              content: Text('将删除此工作区内的 APK 副本、提取资源和重建文件，共 ${_formatBytes(item.totalBytes)}。手机原始 APK 不受影响。'),
                                              actions: [
                                                TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
                                                FilledButton.tonal(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('删除工作区')),
                                              ],
                                            ),
                                          );
                                          if (ok == true) {
                                            try {
                                              await ref.read(safGameProjectServiceProvider).deleteRenpyApkWorkspace(item.directory);
                                              workspaces = await ref.read(safGameProjectServiceProvider).listRenpyApkWorkspaces();
                                              refresh(() {});
                                              if (mounted) ScaffoldMessenger.of(this.context).showSnackBar(const SnackBar(content: Text('APK 工作区已删除，原始 APK 未受影响。')));
                                            } catch (error) {
                                              if (mounted) ScaffoldMessenger.of(this.context).showSnackBar(SnackBar(content: Text('删除失败：$error')));
                                            }
                                          }
                                        } else if (action == 'details') {
                                          final files = <File>[];
                                          await for (final entity in item.directory.list(recursive: true, followLinks: false)) {
                                            if (entity is File) files.add(entity);
                                          }
                                          if (!context.mounted) return;
                                          await showDialog<void>(
                                            context: context,
                                            builder: (dialogContext) => AlertDialog(
                                              title: const Text('工作区文件'),
                                              content: SizedBox(
                                                width: double.maxFinite,
                                                child: files.isEmpty ? const Text('工作区为空。') : ListView(
                                                  shrinkWrap: true,
                                                  children: files.map((file) => FutureBuilder<int>(
                                                    future: file.length(),
                                                    builder: (context, snapshot) => ListTile(
                                                      dense: true,
                                                      leading: Icon(file.path.toLowerCase().endsWith('.apk') ? Icons.android : Icons.insert_drive_file_outlined),
                                                      title: Text(file.path.substring(item.directory.path.length + 1), maxLines: 2, overflow: TextOverflow.ellipsis),
                                                      subtitle: Text(snapshot.hasData ? _formatBytes(snapshot.data!) : '读取大小…'),
                                                      trailing: const Icon(Icons.open_in_new),
                                                      onTap: () => _openWorkspaceFile(file),
                                                    ),
                                                  )).toList(),
                                                ),
                                              ),
                                              actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('关闭'))],
                                            ),
                                          );
                                        }
                                      },
                                      itemBuilder: (_) => const [
                                        PopupMenuItem(value: 'details', child: Text('查看全部文件')),
                                        PopupMenuItem(value: 'delete', child: Text('删除整个工作区')),
                                      ],
                                    ),
                                  ),
                                  const Divider(height: 1),
                                  _apkArtifactTile(label: '原始 APK 副本', subtitle: '只读保留，不会被重建覆盖', file: source),
                                  _apkArtifactTile(label: '翻译版 APK（未签名）', subtitle: '重建产物，不能直接安装', file: unsigned),
                                  _apkArtifactTile(label: '翻译版 APK（已签名）', subtitle: '签名验证通过后可尝试安装', file: signed),
                                ],
                              ),
                            );
                          },
                        ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<int> _countRenpyCompiledScripts(Directory workspace) async {
    var count = 0;
    await for (final entity in workspace.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final lower = entity.path.toLowerCase();
      if (lower.endsWith('.rpyc') || lower.endsWith('.rpymc')) count++;
    }
    return count;
  }
  Future<void> _extractRenpyApk() async {
    if (busy) return;
    var shouldAutoExtractText = false;
    renpyRpycBridgeAvailable = false;
    renpyRpaRpycCount = 0;
    renpyRpaExtractionFailed = false;
    var rpycBridgeAvailable = false;
    String? rpycBridgeSummary;
    Map<String, dynamic>? rpycStats;
    String? rpycBridgeError;
    setState(() { busy = true; message = null; renpyApkReport = '等待选择 APK…'; });
    try {
      final result = await ref.read(safGameProjectServiceProvider).extractRenpyApk(
        onProgress: (completed, total, path) {
          if (mounted) setState(() => renpyApkReport = '正在提取 $completed / $total：$path');
        },
      );
      if (!mounted) return;
      final apkProject = result == null ? null : GameProjectWorkspace(
        name: 'Ren’Py APK 项目',
        rootUri: 'renpy-apk://' + result.directory.path,
        localPath: result.directory.path,
        engineId: 'renpy',
        engineName: 'Ren’Py（APK）',
        fileCount: result.extraction.files.length,
      );
      setState(() {
        renpyApkWorkspace = result?.directory;
        renpyApkImport = result;
        renpyUnsignedApk = null;
        renpySignedApk = null;
        renpySignatureResult = null;
        if (apkProject != null) {
          project = apkProject;
          entries = [];
        }
        renpyApkReport = result == null
            ? '已取消 APK 选择。'
            : [
                'APK 资源提取完成（原 APK 保留为工作副本，尚未重建）。',
                '资源目录：${result.assetRoot}',
                '原 APK 副本：${result.sourceApk.path}',
                '.rpy：${result.extraction.rpyCount}',
                '.rpyc：${result.extraction.rpycCount}',
                '.rpymc：${result.extraction.rpymcCount}',
                '.rpa：${result.extraction.rpaCount}',
                '提取大小：${(result.extraction.totalBytes / (1024 * 1024)).toStringAsFixed(1)} MB',
                '工作目录：${result.directory.path}',
                'APK 已自动导入项目。可继续提取 .rpyc 对白/选项、解包 RPA，或提取翻译文本。',
              ].join('\n');
      });
      if (apkProject != null) {
        ref.read(projectSessionProvider.notifier).setProject(apkProject);
        ref.read(projectSessionProvider.notifier).setEntries([]);
        shouldAutoExtractText = true;
      }
    } catch (error) {
      if (mounted) setState(() => renpyApkReport = 'APK 提取失败：$error');
    } finally {
      if (mounted) setState(() => busy = false);
    }
    // Continue the common Ren'Py path automatically: unpack embedded RPA
    // archives, create translation templates from compiled .rpyc scripts,
    // then load the generated .rpy files into the project database.
    if (shouldAutoExtractText && mounted) {
      final workspace = renpyApkWorkspace;
      if (workspace == null) return;
      setState(() { busy = true; renpyApkReport = 'APK 已解包，正在自动扫描并解包 RPA…'; });
      try {
        final rpaResults = await ref.read(safGameProjectServiceProvider).extractRenpyRpaArchives(workspace);
        renpyRpaRpycCount = rpaResults.items.fold<int>(0, (sum, item) => sum + item.extraction.rpycCount);
        if (rpaResults.failures.isNotEmpty) {
          renpyRpaExtractionFailed = true;
        }
        if (mounted) {
          final failureSummary = rpaResults.failures
              .map((failure) => '${failure.archive.path.split(Platform.pathSeparator).last}：${failure.error}')
              .join('；');
          setState(() => renpyApkReport = rpaResults.failures.isEmpty
              ? 'APK 资源已解包；RPA 归档 ${rpaResults.items.length} 个，其中包含 .rpyc ${renpyRpaRpycCount} 个。正在生成对白/选项翻译模板…'
              : 'RPA 批量解包部分失败：成功 ${rpaResults.items.length} 个，失败 ${rpaResults.failures.length} 个。已保留成功结果，但不允许不完整 APK 重建。失败详情：$failureSummary');
        }
      } catch (error) {
        renpyRpaExtractionFailed = true;
        if (mounted) setState(() => renpyApkReport = 'RPA 自动解包失败：$error；将继续读取可见脚本，但不会允许不完整 APK 重建。');
      }
      // Count the actual workspace after all RPA attempts. This includes
      // .rpyc/.rpymc files from both APK assets and successfully unpacked RPAs.
      renpyRpaRpycCount = await _countRenpyCompiledScripts(workspace);
      try {
        const channel = MethodChannel('game_translator_ai/renpy');
        rpycBridgeSummary = await channel.invokeMethod<String>('extractRpycTranslations', {'workspace': workspace.path, 'language': 'chinese'});
        final decoded = jsonDecode(rpycBridgeSummary ?? '');
        if (decoded is! Map) {
          throw const FormatException('rpycdec 返回内容不是有效的统计 JSON。');
        }
        final stats = Map<String, dynamic>.from(decoded);
        rpycStats = stats;
        final filesProcessed = (stats['filesProcessed'] as num?)?.toInt() ?? 0;
        final warnings = (stats['warnings'] as List?)?.whereType<String>().toList() ?? const <String>[];
        final failedFiles = warnings.where((warning) => warning.contains('Failed to process')).toList();
        final compiledCount = renpyRpaRpycCount;
        // rpycdec reports the number of matching .rpyc/.rpymc files it tried.
        // Require full file-count coverage and no per-file decode failures.
        rpycBridgeAvailable = compiledCount == 0 ||
            (filesProcessed >= compiledCount && failedFiles.isEmpty);
        if (!rpycBridgeAvailable) {
          throw StateError('rpycdec 处理统计与工作区编译脚本数量不匹配，或存在单文件解码错误；不能确认完整提取。');
        }
        renpyRpycBridgeAvailable = rpycBridgeAvailable;
      } catch (error) {
        rpycBridgeError = error.toString();
        renpyRpycBridgeAvailable = false;
        if (mounted) setState(() => renpyApkReport = '未能确认 .rpyc 解码成功：$error；仍会读取 APK 中已有的 .rpy 翻译脚本，但不会允许不完整重建。');
      } finally {
        if (mounted) setState(() => busy = false);
      }
      if (mounted) await _extract();
      if (mounted) {
        final extractedCount = entries.length;
        final compiledCount = renpyRpaRpycCount;
        final report = <String>[
          renpyApkReport ?? '',
          if (rpycBridgeAvailable && rpycStats != null) 'rpycdec 实际处理：${rpycStats['filesProcessed'] ?? 0} 个文件；发现对白 ${rpycStats['dialoguesFound'] ?? 0} 条、字符串 ${rpycStats['stringsFound'] ?? 0} 条；写入对白 ${rpycStats['dialoguesWritten'] ?? 0} 条、字符串 ${rpycStats['stringsWritten'] ?? 0} 条。',
          if (rpycBridgeError != null) '编译脚本解码未通过检查：$rpycBridgeError',
          '可翻译条目：$extractedCount',
          if (compiledCount > 0 && !rpycBridgeAvailable) '检测到 $compiledCount 个 .rpyc/.rpymc 编译脚本，但 rpycdec 未能确认全部处理成功；这些编译对白不能视为完整提取。',
          if (extractedCount == 0) '没有生成可翻译的 .rpy 模板。当前 APK 不能视为已完成文本提取；请勿直接重建并安装，避免得到没有译文的 APK。',
          if (extractedCount > 0 && compiledCount > 0 && !rpycBridgeAvailable) '当前只会翻译已提取到的 .rpy 文本，编译对白覆盖不完整；重建已被安全锁阻止。',
          if (extractedCount > 0 && (compiledCount == 0 || rpycBridgeAvailable)) '可以开始翻译；完成后再重建并签名 APK。',
        ].where((line) => line.trim().isNotEmpty).toList();
        setState(() => renpyApkReport = report.join('\n'));
      }
    }
  }
  Future<void> _rebuildRenpyApk() async {
    final imported = renpyApkImport;
    if (busy || imported == null) return;
    setState(() {
      busy = true;
      renpyApkReport = '正在重建 APK…';
      renpySignedApk = null;
      renpySignatureResult = null;
    });
    try {
      final activeProject = ref.read(projectSessionProvider).project;
      final translatedEntries = ref.read(projectSessionProvider).entries;
      if (activeProject == null ||
          !activeProject.rootUri.startsWith('renpy-apk://') ||
          activeProject.localPath != imported.directory.path) {
        throw StateError('当前活动项目与所选 APK 工作区不一致，请重新选择 APK 项目。');
      }
      if (translatedEntries.isEmpty ||
          !translatedEntries.any((entry) => entry.target?.trim().isNotEmpty == true)) {
        throw StateError('当前没有可写入 APK 的译文。请先完成文本提取和翻译。');
      }
      if (imported.extraction.rpaCount > 0 && renpyRpaExtractionFailed) {
        throw StateError('APK 中存在 ${imported.extraction.rpaCount} 个 RPA 归档，但至少一个归档未能解包。为避免漏掉归档内的游戏对白，已阻止重建。当前内置 RPA 解析器支持 RPA 2.0/3.0；不支持或加密的归档需要进一步适配。');
      }
      final compiledScriptCount = renpyRpaRpycCount;
      if (compiledScriptCount > 0 && !renpyRpycBridgeAvailable) {
        throw StateError(
          '检测到 $compiledScriptCount 个 .rpyc/.rpymc 编译脚本，但没有确认 rpycdec 全部处理成功。'
          '目前只能翻译已提取的 .rpy 文件，不能保证游戏对白完整。'
          '为避免生成看似成功、实际缺少大量译文的 APK，已阻止重建。'
          '请先解决编译脚本解码失败，或使用包含可编辑 .rpy/.rpym 源码的游戏版本。',
        );
      }
      setState(() => renpyApkReport = '正在将已翻译文本合并到 APK 工作区脚本…');
      await ref.read(safGameProjectServiceProvider).writeBack(
        activeProject,
        translatedEntries,
        targetLanguage: 'chinese',
      );
      // Ren'Py Android only loads compiled .rpyc from the APK; source .rpy is
      // skipped. Bake the translated text into slot 2 of the existing compiled
      // scripts so the rebuilt APK actually shows Chinese at runtime.
      setState(() => renpyApkReport = '正在把译文烘焙进 .rpyc 编译脚本…');
      final bakeStats = await ref.read(safGameProjectServiceProvider)
          .bakeRenpyTranslations(imported.directory, language: 'chinese');
      final bakeErrors = (bakeStats['errors'] as List?)?.whereType<String>().toList() ?? const <String>[];
      final bakedScripts = (bakeStats['filesRewritten'] as num?)?.toInt() ?? 0;
      if (bakedScripts == 0 || bakeErrors.isNotEmpty) {
        throw StateError(
          '译文烘焙失败：改写脚本 $bakedScripts 个；'
          '${bakeErrors.isEmpty ? '没有检测到可写入的译文。' : bakeErrors.join('；')}',
        );
      }
      final rebuilt = await ref.read(safGameProjectServiceProvider).rebuildRenpyApk(
        imported: imported,
        onProgress: (completed, total, path) {
          if (mounted) setState(() => renpyApkReport = '正在写入翻译 $completed / $total：$path');
        },
      );
      if (!mounted) return;
      setState(() {
        renpyUnsignedApk = rebuilt.outputApk;
        renpyApkReport = [
          'APK 重建完成，正在使用手机本地密钥签名…',
          '译文已烘焙进 .rpyc 脚本：${rebuilt.translationsAdded} 个',
          '对白替换：${bakeStats['dialoguesReplaced'] ?? 0} 条；字符串替换：${bakeStats['stringsReplaced'] ?? 0} 条',
          '启动即中文：译文直接写入 slot 2，无需游戏内切换语言',
          '原生库：${rebuilt.nativeLibraryCount} 个',
          ...rebuilt.nativeLibraryReports,
          rebuilt.note,
        ].join('\n');
      });
      final signedPath = '${imported.directory.path}${Platform.pathSeparator}rebuilt${Platform.pathSeparator}game-translated-signed.apk';
      const channel = MethodChannel('game_translator_ai/apk_signing');
      final signing = await channel.invokeMapMethod<String, dynamic>('signAndVerifyApk', {
        'inputPath': rebuilt.outputApk.path,
        'outputPath': signedPath,
      });
      if (signing == null || signing['verified'] != true) {
        throw StateError('签名完成但验证未通过：${signing?['message'] ?? '没有收到验证结果'}');
      }
      if (!mounted) return;
      setState(() {
        renpySignedApk = File(signedPath);
        renpySignatureResult = signing;
        renpyApkReport = [
          'APK 已完成重建、签名和签名验证。',
          '输出文件：$signedPath',
          '目标游戏包名：${signing['packageName'] ?? '未知'}',
          '译文已写入原有 .rpyc 的 slot 2，启动即为中文，无需语言设置。',
          '签名验证：通过',
          'V1：${signing['v1Verified'] == true ? '通过' : '未启用/未验证'}',
          'V2：${signing['v2Verified'] == true ? '通过' : '未启用/未验证'}',
          'V3：${signing['v3Verified'] == true ? '通过' : '未启用/未验证'}',
          '证书 SHA-256：${signing['certificateSha256'] ?? '未知'}',
          'ZIP 原生库对齐：16 KB',
          '提示：重签名证书与原游戏证书不同，不能直接覆盖安装原版游戏。',
          if (rebuilt.nativeLibraryCount > 0 && !rebuilt.nativeLibrary16KbCompatible)
            '注意：至少一个原生库未通过 16 KB ELF 段对齐筛查；签名无法修复 ELF 本身。需在目标手机实测。',
        ].join('\n');
      });
    } catch (error) {
      if (mounted) setState(() => renpyApkReport = 'APK 重建/签名失败：$error');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _installSignedRenpyApk() async {
    final signed = renpySignedApk;
    if (busy || signed == null || !await signed.exists()) return;
    try {
      const channel = MethodChannel('game_translator_ai/apk_signing');
      final result = await channel.invokeMapMethod<String, dynamic>('installApk', {
        'apkPath': signed.path,
      });
      if (!mounted) return;
      final status = result?['status'];
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(status == 'permission_required'
            ? '请在系统设置中允许 GameTranslator AI 安装未知应用，然后返回再次点击安装。'
            : '已打开 Android 安装程序，APK 目标包名：${result?['packageName'] ?? '未知'}。系统会按所选 APK 的包名安装，不会按已安装游戏列表顺序挑选。若提示签名冲突，请先备份存档并卸载原版游戏。'),
      ));
    } catch (error) {
      if (!mounted) return;
      setState(() => renpyApkReport = '安装预检查/启动失败：$error');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 8),
          content: Text('安装失败，详细原因已保留在 APK 报告中：$error'),
        ),
      );
    }
  }

  Future<void> _launchInstalledRenpyGame() async {
    final signed = renpySignedApk;
    if (busy || signed == null) return;
    try {
      const channel = MethodChannel('game_translator_ai/apk_signing');
      final result = await channel.invokeMapMethod<String, dynamic>('launchInstalledGame', {
        'apkPath': signed.path,
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('已请求启动游戏：${result?['packageName'] ?? '未知包名'}。请检查游戏是否进入主界面。'),
      ));
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('启动游戏失败：$error')),
      );
    }
  }

  Future<void> _removeProject() async {
    final current = project;
    if (current == null || busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('移除这个游戏项目？'),
        content: Text('将从应用中移除「${current.name}」的项目记录、已提取文本和本地工作副本。不会删除原游戏目录，也不会修改游戏文件。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('取消')),
          FilledButton.tonal(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('确认移除')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() { busy = true; message = null; });
    try {
      final repo = ref.read(entryRepositoryProvider);
      await repo.deleteProject(repo.projectIdFor(current.rootUri));
      await ref.read(safGameProjectServiceProvider).removeProject(current);
      if (!mounted) return;
      setState(() {
        project = null;
        entries = [];
        importProgress = null;
        message = '项目已从应用中移除，原游戏文件未更改。';
      });
      ref.read(projectSessionProvider.notifier).setProject(null);
    } catch (error) {
      if (mounted) setState(() => message = '移除失败：$error');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _extract() async {
    final current = project;
    if (current == null) return;
    setState(() { busy = true; message = null; importProgress = null; });
    try {
      final found = await ref.read(safGameProjectServiceProvider).extract(current);
      if (!mounted) return;
      setState(() {
        entries = found;
        message = found.isEmpty && current.engineId == 'xunity'
            ? '已识别 Unity 游戏，但没有找到 XUnity 翻译缓存。请先安装/运行 XUnity.AutoTranslator，或检查 BepInEx/Translation、BepInEx/config/Translation、AutoTranslator/Translation、Plugins/Translation 或 UnityInjector/Config/Translation。Unity 原生资源解析尚未启用。'
            : '文本提取完成：${found.length} 条';
      });
      ref.read(projectSessionProvider.notifier).setEntries(found);
        final projectId = ref.read(entryRepositoryProvider).projectIdFor(current.rootUri);
        await ref.read(entryRepositoryProvider).replaceEntries(projectId, found);
    } catch (error) {
      if (mounted) setState(() => message = '提取失败：$error');
    } finally { if (mounted) setState(() => busy = false); }
  }


  Future<void> _copyMessage(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('报错已复制到剪贴板')),
    );
  }

  Future<void> _showMessageDialog() async {
    final text = message;
    if (text == null || text.trim().isEmpty) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('完整报错'),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(child: SelectableText(text, style: const TextStyle(fontSize: 12))),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('关闭'),
          ),
          FilledButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: text));
              if (!dialogContext.mounted) return;
              Navigator.pop(dialogContext);
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('报错已复制到剪贴板')),
              );
            },
            icon: const Icon(Icons.copy, size: 18),
            label: const Text('复制全部'),
          ),
        ],
      ),
    );
  }

  Widget _buildImportProgress(BuildContext context) {
    final progress = importProgress!;
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(progress.title, style: const TextStyle(fontWeight: FontWeight.w600))),
              if (progress.stage == ProjectImportStage.copying || progress.stage == ProjectImportStage.complete)
                Text('${progress.completed} / ${progress.total}', style: Theme.of(context).textTheme.labelMedium),
            ],
          ),
          const SizedBox(height: 8),
          LinearProgressIndicator(value: progress.value, minHeight: 6),
          const SizedBox(height: 6),
          Text(progress.detail, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => CustomScrollView(slivers: [
    SliverPadding(padding: const EdgeInsets.fromLTRB(20, 20, 20, 12), sliver: SliverToBoxAdapter(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('GameTranslator AI', style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
      const SizedBox(height: 6), Text('手机端游戏本地化工作台', style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
      const SizedBox(height: 22),
      Card(child: Padding(padding: const EdgeInsets.all(18), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [const Icon(Icons.add_to_drive_outlined), const SizedBox(width: 10), Text('导入游戏项目', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700))]),
        const SizedBox(height: 8), const Text('通过 Android SAF 授权游戏目录，授权可复用。注意：部分 Android 版本禁止选择 Android/data 和 Android/obb。'),
        const SizedBox(height: 16), SizedBox(width: double.infinity, child: FilledButton.icon(onPressed: busy ? null : _chooseFolder, icon: const Icon(Icons.folder_open), label: Text(busy ? '正在读取游戏文件…' : '选择游戏文件夹'))),
        if (importProgress != null) _buildImportProgress(context),
        if (project != null) ...[
          const Divider(height: 24),
          Text(project!.name, style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 4), Text('引擎：${project!.engineName}'),
          Text('候选文件：${project!.fileCount} 个', style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 12),
          SizedBox(width: double.infinity, child: OutlinedButton.icon(onPressed: busy ? null : _extract, icon: const Icon(Icons.text_snippet_outlined), label: const Text('提取游戏文本'))),
          const SizedBox(height: 8),
          SizedBox(width: double.infinity, child: TextButton.icon(onPressed: busy ? null : _removeProject, icon: const Icon(Icons.delete_outline, color: Colors.red), label: const Text('移除这个游戏项目', style: TextStyle(color: Colors.red)))),
          if (entries.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text('已提取 ${entries.length} 条文本', style: TextStyle(color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.w600))),
        ],
        if (message != null) Padding(padding: const EdgeInsets.only(top: 10), child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: InkWell(
              onTap: message!.length > 60 ? _showMessageDialog : null,
              child: Text(message!, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: message!.contains('失败') || message!.contains('未识别') ? Theme.of(context).colorScheme.error : Theme.of(context).colorScheme.onSurfaceVariant))),
            ),
            IconButton(
              tooltip: '复制报错',
              icon: const Icon(Icons.copy, size: 18),
              onPressed: message!.trim().isEmpty ? null : () => _copyMessage(message!),
            ),
          ],
        )),
      ]))),
      const SizedBox(height: 14),
      Card(child: Padding(padding: const EdgeInsets.all(18), child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            const Icon(Icons.android_outlined),
            const SizedBox(width: 10),
            Text('Ren’Py 安卓 APK 工具', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          ]),
          const SizedBox(height: 8),
           const Text('选择 APK 后自动提取 .rpy/.rpyc/.rpa，解包 RPA，并通过内置 Python + rpycdec 尝试生成对白/选项翻译模板。程序会核对实际处理文件数；未确认解码成功时禁止不完整重建。原 APK 不会被修改。'),
          const SizedBox(height: 12),
          SizedBox(width: double.infinity, child: OutlinedButton.icon(
            onPressed: busy ? null : _showApkWorkspaceManager,
            icon: const Icon(Icons.folder_open),
            label: const Text('APK 工作区：查看、管理与删除'),
           )),
          const SizedBox(height: 12),
          SizedBox(width: double.infinity, child: FilledButton.tonalIcon(
            onPressed: busy ? null : _extractRenpyApk,
            icon: const Icon(Icons.android_outlined),
            label: Text(busy ? '正在导入并提取…' : '选择 APK 并自动导入'),
          )),
           const SizedBox(height: 8),
           SizedBox(width: double.infinity, child: OutlinedButton.icon(
             onPressed: busy || renpyApkWorkspace == null ? null : _extract,
             icon: const Icon(Icons.refresh),
             label: const Text('重新扫描已有 .rpy 翻译脚本'),
            )),
           const SizedBox(height: 8),
           SizedBox(width: double.infinity, child: FilledButton.tonalIcon(
             onPressed: busy || renpyApkImport == null ? null : _rebuildRenpyApk,
             icon: const Icon(Icons.build_outlined),
             label: const Text('重建并签名 APK'),
          )),
          if (renpySignedApk != null) ...[
            const SizedBox(height: 8),
            SizedBox(width: double.infinity, child: FilledButton.icon(
              onPressed: busy ? null : _installSignedRenpyApk,
              icon: const Icon(Icons.install_mobile),
              label: const Text('安装已签名 APK'),
            )),
            const SizedBox(height: 8),
            SizedBox(width: double.infinity, child: OutlinedButton.icon(
              onPressed: busy ? null : _launchInstalledRenpyGame,
              icon: const Icon(Icons.play_arrow),
              label: const Text('启动已安装游戏'),
            )),
            const SizedBox(height: 6),
            const Text('如果原版游戏已安装，因签名证书不同通常不能覆盖安装。请先备份游戏存档，再卸载原版后安装。', style: TextStyle(fontSize: 12)),
          ],
          if (renpyApkReport != null) Padding(
            padding: const EdgeInsets.only(top: 12),
            child: SelectableText(renpyApkReport!, style: Theme.of(context).textTheme.bodySmall),
          ),
        ],
      ))),
      const SizedBox(height: 18), Text('支持的游戏引擎', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
    ]))),
    SliverPadding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 24), sliver: SliverList(delegate: SliverChildListDelegate([
      const _EngineCard(icon: Icons.account_tree_outlined, name: 'RPG Maker MV / MZ（JSON 项目）', detail: '已实现地图事件、公共事件和常见数据库文本的提取与定位写回。', formats: 'data/*.json、www/data/*.json；Map、CommonEvents、Troops、Actors、Classes、Items、Weapons、Armors、Skills、States、Enemies、System 等。', limitations: '加密/封包资源（rpgmvp/rpgmvo/rpgmvm）不处理；插件自定义字段可能漏提；XP / VX / VX Ace 的 Ruby Marshal 数据尚未支持。'),
      const _EngineCard(icon: Icons.article_outlined, name: 'Ren’Py（目录 / Android APK）', detail: '目录脚本提取写回；APK 可提取已有 .rpy / .rpyc / RPA 资源并重建签名。', formats: 'game/tl/**/*.rpy；APK 中已识别的 assets/game/ 或 assets/x-game/；RPA 2.0/3.0、旧式 RPA 4.0 脚本归档提取；密封 RPA 4.0 可读取脚本清单与加密状态，但无游戏密钥时不解密。', limitations: 'Android 构建通过 Chaquopy 集成 Python 3.10 与 rpycdec，支持尝试从 .rpyc 生成翻译模板；不同 Ren’Py 版本/加密脚本/特殊字节码仍需样本验证；密封 RPA 4.0 只读取文件表并列出加密脚本，不解密成员数据，缺少密钥时会阻止重建；处理统计为 0 时也会阻止重建；复杂动态 Python 不保证完整提取；APK 重签后证书不同通常不能覆盖原版；16 KB ELF 筛查不等于真机兼容验证。'),
      const _EngineCard(icon: Icons.videogame_asset_outlined, name: 'Unity（XUnity.AutoTranslator）', detail: '导入和写回 XUnity.AutoTranslator 文本缓存，支持 TXT 与受限 ZIP 缓存。', formats: 'BepInEx/Translation、AutoTranslator/Translation、Plugins/Translation、UnityInjector/Config/Translation、自定义 Files.Directory 中的 TXT/ZIP。', limitations: '需要游戏已安装并运行 XUnity 生成缓存；ZIP 与单文件有大小上限；不解析 Mono/IL2CPP 程序集、AssetBundle 或 Unity 原生序列化资源，也不通用重建 APK。'),
      const _EngineCard(icon: Icons.grid_view_outlined, name: 'Godot Engine（PO / CSV / 场景文本）', detail: '支持标准本地化表，并可处理部分场景/资源文本属性。', formats: 'PO、CSV；.tscn/.tres 中 text、placeholder_text、tooltip_text、title、dialog_text、hint_text 属性。', limitations: 'PCK、.translation/.mo 二进制、GDScript 和未列出的属性不处理；不直接重建 APK。'),
      const _EngineCard(icon: Icons.dashboard_outlined, name: 'Visionaire Studio（CSV / PO 本地化）', detail: '通过官方文本交换表提取和写回本地化内容。', formats: '项目根目录或浅层导出目录中的 CSV、PO。', limitations: '需先从编辑器导出文本交换文件；专有二进制项目资源不解析、不重建。'),
      const _EngineCard(icon: Icons.menu_book_outlined, name: 'TyranoScript（KAG 场景脚本）', detail: '提取对白并保护方括号标签、参数和控制指令。', formats: 'data/scenario/**/*.ks。', limitations: '嵌入式 JavaScript、宏表达式、加密或打包资源不处理；特殊插件标签需实机验证。'),
      const _EngineCard(icon: Icons.code_outlined, name: '吉里吉里 Kirikiri（KAG / TJS）', detail: '提取 KAG 脚本对白并保留标签结构。', formats: '.ks 脚本；startup.tjs 用于项目识别。', limitations: '不解析完整 TJS 程序；XP3 归档、加密脚本、自定义宏和插件语法尚不支持。'),
      const _EngineCard(icon: Icons.text_fields_outlined, name: 'SakiEngine（SKS 文本脚本）', detail: '支持对白、旁白、菜单选项及多语言片段的定位更新。', formats: 'GameScript/**/*.sks；排除 configs 配置脚本。', limitations: '仅覆盖已识别 SKS 语法；SakiPack 归档、复杂嵌套表达式和其他版本变体仍需样本验证。'),
      const _EngineCard(icon: Icons.folder_zip_outlined, name: 'WOLF RPG Editor（项目数据 + .wolf 解包）', detail: '导入时自动解包 .wolf；松散 TXT、CommonEvent、数据库、.mps 地图对白均可提取写回。', formats: 'UTF-8 / Shift-JIS / CP932；旧版与 3.5+ LZ4 CommonEvent、数据库（含 0xc4 压缩）与 .mps 地图事件（101/102 对白选项）；写回前备份并在写回后重新解析校验。', limitations: '.wolf 只解包不改写（重建封包不在计划内）；103 注释/122 字符串变量/150 图片/140 音效路径只读跳过，避免破坏资源引用；WOLF 控制码在翻译时受占位保护。'),
      const _EngineCard(icon: Icons.file_present_outlined, name: 'RPG Maker XP / VX / VX Ace', detail: '目前仅识别为待适配目标，不视为完整支持。', formats: 'XP .rxdata、VX .rvdata、VX Ace .rvdata2（待实现）。', limitations: 'Ruby Marshal 二进制数据库尚无完整解码/写回；加密归档未支持。请勿直接修改这些文件。'),
      const SizedBox(height: 10),
      const Card(child: ListTile(leading: Icon(Icons.info_outline), title: Text('兼容性说明'), subtitle: Text('这里列出的是已接入的适配器及其文件级支持范围，不代表支持该引擎制作的所有游戏。导入后仍会按实际文件结构识别；未支持的二进制资源不会被当作文本强行修改。'))),
      const Card(child: ListTile(leading: Icon(Icons.shield_outlined), title: Text('安全写回'), subtitle: Text('支持的写回流程会校验原文、先准备备份，再替换文件。建议先备份整个游戏目录。'))),
    ]))),
  ]);
}

class _EngineCard extends StatelessWidget {
  const _EngineCard({
    required this.icon,
    required this.name,
    required this.detail,
    required this.formats,
    required this.limitations,
  });

  final IconData icon;
  final String name;
  final String detail;
  final String formats;
  final String limitations;

  @override
  Widget build(BuildContext context) => Card(
    clipBehavior: Clip.antiAlias,
    child: ExpansionTile(
      leading: CircleAvatar(child: Icon(icon)),
      title: Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(detail),
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(height: 8),
        Text('支持格式', style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: 4),
        Text(formats),
        const SizedBox(height: 10),
        Text('当前限制', style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: 4),
        Text(limitations, style: Theme.of(context).textTheme.bodySmall),
      ],
    ),
  );
}

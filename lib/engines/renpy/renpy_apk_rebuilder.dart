import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;

import 'elf_16kb_alignment_checker.dart';

/// Rebuilds a Ren'Py APK ZIP with generated translation scripts.
///
/// This deliberately produces an *unsigned* APK. Android will not install it
/// until a separate signing step has completed and the resulting signature has
/// been verified. The input APK is never modified.
class RenpyApkRebuilder {
  static const int maxApkBytes = 2 * 1024 * 1024 * 1024;
  static const int maxTranslationFiles = 20000;
  static const int maxTranslationBytes = 256 * 1024 * 1024;

  Future<RenpyApkRebuildResult> rebuild({
    required File sourceApk,
    required Directory workspace,
    required String assetRoot,
    required File outputApk,
    void Function(int completed, int total, String path)? onProgress,
  }) async {
    if (!await sourceApk.exists()) {
      throw FileSystemException('原始 APK 不存在', sourceApk.path);
    }
    final sourceLength = await sourceApk.length();
    if (sourceLength < 22 || sourceLength > maxApkBytes) {
      throw FormatException('APK 文件大小无效或超过 2 GB 安全上限。');
    }
    if (assetRoot != 'assets/game/' && assetRoot != 'assets/x-game/') {
      throw FormatException('不支持的 Ren’Py 资源根目录：$assetRoot');
    }
    if (!await workspace.exists()) {
      throw FileSystemException('Ren’Py 工作目录不存在', workspace.path);
    }

    final gameRoot = Directory(p.join(workspace.path, 'game')).existsSync()
        ? Directory(p.join(workspace.path, 'game'))
        : workspace;
    final translations = Directory(p.join(gameRoot.path, 'tl', 'chinese'));
    if (!await translations.exists()) {
      throw StateError('没有找到 tl/chinese 翻译目录。请先提取并完成翻译。');
    }

    final translationFiles = <File>[];
    final translationArchivePaths = <String>{};
    final compiledTranslationArchivePaths = <String>{};
    final gameRelative = p.relative(gameRoot.path, from: workspace.path).replaceAll('\\\\', '/');
    final languageBootstrapPath = '${assetRoot}${gameRelative.isEmpty ? '' : '$gameRelative/'}zzzz_game_translator_language.rpy';
    final languageBootstrapCompiledPath = '${languageBootstrapPath.substring(0, languageBootstrapPath.length - 4)}.rpyc';
    var translationBytes = 0;
    await for (final entity in translations.list(recursive: true, followLinks: false)) {
      if (entity is! File || !(entity.path.toLowerCase().endsWith('.rpy') || entity.path.toLowerCase().endsWith('.rpym'))) continue;
      final relative = p.relative(entity.path, from: workspace.path).replaceAll('\\\\', '/');
      if (relative.startsWith('../') || p.isAbsolute(relative)) {
        throw FormatException('翻译文件路径越界：$relative');
      }
      final archivePath = '$assetRoot$relative';
      _validateArchivePath(archivePath);
      if (!translationArchivePaths.add(archivePath)) {
        throw FormatException('翻译目录中存在重复 APK 路径：$archivePath');
      }
      final length = await entity.length();
      translationBytes += length;
      if (translationFiles.length >= maxTranslationFiles ||
          translationBytes > maxTranslationBytes) {
        throw const FormatException('翻译文件数量或总大小超过安全上限。');
      }
      translationFiles.add(entity);
      // Ren'Py prefers an existing compiled translation (.rpyc/.rpymc)
      // over a newly-added source script in some archive/timestamp layouts.
      // Remove only the exact compiled counterpart under tl/chinese so the
      // game recompiles the translated .rpy/.rpym on first launch.
      if (archivePath.toLowerCase().endsWith('.rpym')) {
        compiledTranslationArchivePaths.add('${archivePath.substring(0, archivePath.length - 5)}.rpymc');
      } else if (archivePath.toLowerCase().endsWith('.rpy')) {
        compiledTranslationArchivePaths.add('${archivePath.substring(0, archivePath.length - 4)}.rpyc');
      }
    }
    if (translationFiles.isEmpty) {
      throw StateError('tl/chinese 中没有可写入 APK 的 .rpy 翻译文件。');
    }

    await outputApk.parent.create(recursive: true);
    if (await outputApk.exists()) await outputApk.delete();

    final input = InputFileStream(sourceApk.path);
    final output = OutputFileStream(outputApk.path);
    Archive? archive;
    var added = 0;
    var removedSignatures = 0;
    var removedCompiledTranslations = 0;
    final nativeReports = <String>[];
    var nativeLibCount = 0;
    var nativeLibCompatible = 0;
    try {
      archive = ZipDecoder().decodeStream(input);
      final originalFiles = archive.files.toList(growable: false);
      final elfChecker = Elf16KbAlignmentChecker();
      for (final entry in originalFiles) {
        final entryName = entry.name.replaceAll('\\\\', '/');
        if (entryName.startsWith('lib/') && entryName.toLowerCase().endsWith('.so')) {
          nativeLibCount++;
          final report = elfChecker.inspect(entry.content as List<int>);
          if (report.compatible16Kb) nativeLibCompatible++;
          nativeReports.add('$entryName：${report.reason}');
        }
        if ((entry.rawContent is ZipFile) &&
            ((entry.rawContent as ZipFile).flags & 0x1) != 0) {
          throw FormatException('APK 包含加密 ZIP 条目，无法安全重建：${entry.name}');
        }
        final normalizedEntryName = entryName.replaceAll('\\\\', '/');
        if (_isSignatureEntry(entry.name)) {
          archive.removeFile(entry);
          removedSignatures++;
        } else if (translationArchivePaths.contains(normalizedEntryName)) {
          // Replace an existing source translation instead of appending a duplicate.
          archive.removeFile(entry);
        } else if (normalizedEntryName == languageBootstrapPath ||
            normalizedEntryName == languageBootstrapCompiledPath) {
          archive.removeFile(entry);
        } else if (compiledTranslationArchivePaths.contains(normalizedEntryName)) {
          // Drop stale compiled translation bytecode so Ren'Py cannot keep
          // loading an older .rpyc/.rpymc instead of the newly-added source.
          archive.removeFile(entry);
          removedCompiledTranslations++;
        }
      }

      // Select the generated language at startup. config.language intentionally
      // overrides a stale saved preference so the rebuilt APK actually opens in
      // the language whose translation files were embedded.
      // Run after the game's normal init blocks so a late game default cannot reset the selected language.\n      final languageBootstrap = utf8.encode('init 999 python:\\n    config.language = "chinese"\\n');
      archive.addFile(ArchiveFile(languageBootstrapPath, languageBootstrap.length, languageBootstrap));

      // Materialize each bounded translation file before adding it. Stream-backed
      // ArchiveFile entries are not reliably readable through content after a
      // second ZIP decode, which also made validation and CRC checks ambiguous.
      for (var i = 0; i < translationFiles.length; i++) {
        final file = translationFiles[i];
        final relative = p.relative(file.path, from: workspace.path).replaceAll('\\\\', '/');
        final archivePath = '$assetRoot$relative';
        _validateArchivePath(archivePath);
        final bytes = await file.readAsBytes();
        archive.addFile(ArchiveFile(archivePath, bytes.length, bytes));
        added++;
        onProgress?.call(i + 1, translationFiles.length, relative);
      }

      ZipEncoder().encodeStream(archive, output, autoClose: false);
      await output.close();
      final outputLength = await outputApk.length();
      if (outputLength < 22) throw const FormatException('重建后的 APK ZIP 文件不完整。');
      return RenpyApkRebuildResult(
        outputApk: outputApk,
        originalBytes: sourceLength,
        rebuiltBytes: outputLength,
        translationsAdded: added,
        languageBootstrapAdded: true,
        signaturesRemoved: removedSignatures,
        compiledTranslationsRemoved: removedCompiledTranslations,
        installable: false,
        nativeLibraryCount: nativeLibCount,
        nativeLibrary16KbCompatible: nativeLibCount > 0 && nativeLibCount == nativeLibCompatible,
        nativeLibraryReports: nativeReports,
        note: '已生成未签名 APK。还需执行 ZIP 对齐、APK 签名和签名验证，当前文件不能直接安装。\\nAPK 内原生库：$nativeLibCount 个；通过 16 KB ELF 对齐筛查：$nativeLibCompatible 个。该筛查不能替代 Android 官方工具和真机验证。',
      );
    } catch (_) {
      try {
        await output.close();
      } catch (_) {}
      if (await outputApk.exists()) await outputApk.delete();
      rethrow;
    } finally {
      if (archive != null) await archive.clear();
      await input.close();
    }
  }

  bool _isSignatureEntry(String name) {
    final normalized = name.replaceAll('\\\\', '/');
    if (!normalized.toUpperCase().startsWith('META-INF/')) return false;
    final leaf = normalized.substring('META-INF/'.length);
    if (leaf.contains('/')) return false;
    final upper = leaf.toUpperCase();
    return upper == 'MANIFEST.MF' ||
        upper.startsWith('SIG-') ||
        upper.endsWith('.SF') ||
        upper.endsWith('.RSA') ||
        upper.endsWith('.DSA') ||
        upper.endsWith('.EC');
  }

  void _validateArchivePath(String path) {
    final normalized = path.replaceAll('\\\\', '/');
    if (normalized.isEmpty ||
        normalized.startsWith('/') ||
        normalized.split('/').contains('..') ||
        normalized.contains('\\\\')) {
      throw FormatException('拒绝写入不安全的 APK 路径：$path');
    }
  }
}

class RenpyApkRebuildResult {
  const RenpyApkRebuildResult({
    required this.outputApk,
    required this.originalBytes,
    required this.rebuiltBytes,
    required this.translationsAdded,
    required this.languageBootstrapAdded,
    required this.signaturesRemoved,
    required this.compiledTranslationsRemoved,
    required this.installable,
    required this.note,
    required this.nativeLibraryCount,
    required this.nativeLibrary16KbCompatible,
    required this.nativeLibraryReports,
  });

  final File outputApk;
  final int originalBytes;
  final int rebuiltBytes;
  final int translationsAdded;
  final bool languageBootstrapAdded;
  final int signaturesRemoved;
  final int compiledTranslationsRemoved;

  /// Always false until ZIP alignment, signing and verification are completed.
  final bool installable;
  final String note;
  final int nativeLibraryCount;
  final bool nativeLibrary16KbCompatible;
  final List<String> nativeLibraryReports;
}

import 'dart:io';

import 'package:archive/archive.dart';
import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;

import 'elf_16kb_alignment_checker.dart';

/// Rebuilds a Ren'Py APK ZIP by replacing its compiled scripts with the
/// translated copies produced in the workspace.
///
/// Ren'Py Android loads only compiled `.rpyc`/`.rpymc` from the APK, and every
/// APK entry is transparently looked up with an `x-` prefix on each path
/// component. Writing new source `.rpy` files into the APK would never take
/// effect, so instead the translation bridge bakes the translated text into
/// slot 2 of the *existing* compiled scripts in place, and this rebuilder
/// copies those scripts back over the exact same APK entries. Paths match
/// one-for-one because the extractor keeps the original `x-` file names.
///
/// This deliberately produces an *unsigned* APK. Android will not install it
/// until a separate signing step has completed and the resulting signature has
/// been verified. The input APK is never modified.
class RenpyApkRebuilder {
  static const int maxApkBytes = 2 * 1024 * 1024 * 1024;
  static const int maxScriptFiles = 20000;
  static const int maxScriptBytes = 256 * 1024 * 1024;

  Future<RenpyApkRebuildResult> rebuild({
    required File sourceApk,
    required Directory workspace,
    required String assetRoot,
    required File outputApk,
    void Function(int completed, int total, String path)? onProgress,
    List<int>? cjkFontBytes,
    List<int>? cjkBoldFontBytes,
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

    // Collect every compiled script in the workspace. These are the exact
    // files extracted from the APK (including their `x-` name prefix) after
    // the Python bridge baked translations into slot 2. A file that was not
    // translated still appears here, but its bytes equal the APK original and
    // the replace step below skips it, so untouched scripts stay byte-identical.
    final replacementBytes = <String, List<int>>{};
    var scriptBytes = 0;
    await for (final entity in workspace.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final lower = entity.path.toLowerCase();
      if (!lower.endsWith('.rpyc') && !lower.endsWith('.rpymc')) continue;
      final relative = p.relative(entity.path, from: workspace.path).replaceAll(r'\', '/');
      if (relative.startsWith('../') || p.isAbsolute(relative)) {
        throw FormatException('编译脚本路径越界：$relative');
      }
      final archivePath = '$assetRoot$relative';
      _validateArchivePath(archivePath);
      if (replacementBytes.containsKey(archivePath)) {
        throw FormatException('编译脚本对应重复的 APK 路径：$archivePath');
      }
      final length = await entity.length();
      scriptBytes += length;
      if (replacementBytes.length >= maxScriptFiles || scriptBytes > maxScriptBytes) {
        throw const FormatException('编译脚本数量或总大小超过安全上限。');
      }
      replacementBytes[archivePath] = await entity.readAsBytes();
    }
    if (replacementBytes.isEmpty) {
      throw StateError('工作区没有可用于覆盖的 .rpyc/.rpymc 编译脚本。请先提取 APK 并完成翻译。');
    }

    await outputApk.parent.create(recursive: true);
    if (await outputApk.exists()) await outputApk.delete();

    final input = InputFileStream(sourceApk.path);
    final output = OutputFileStream(outputApk.path);
    Archive? archive;
    var rewritten = 0;
    var removedSignatures = 0;
    var fontsReplaced = 0;
    final nativeReports = <String>[];
    var nativeLibCount = 0;
    var nativeLibCompatible = 0;
    try {
      archive = ZipDecoder().decodeStream(input);
      final originalFiles = archive.files.toList(growable: false);
      final elfChecker = Elf16KbAlignmentChecker();
      for (final entry in originalFiles) {
        final entryName = entry.name.replaceAll(r'\', '/');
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
        if (_isSignatureEntry(entry.name)) {
          archive.removeFile(entry);
          removedSignatures++;
          continue;
        }
        final replacement = replacementBytes[entryName];
        if (replacement != null) {
          final original = entry.content as List<int>;
          if (!_sameBytes(original, replacement)) {
            archive.removeFile(entry);
            archive.addFile(ArchiveFile(entryName, replacement.length, replacement));
            rewritten++;
            onProgress?.call(rewritten, replacementBytes.length, entryName);
          }
          continue;
        }
        // Ren'Py renders CJK text through the bundled DejaVuSans.ttf family
        // (gui.text_font / config.font_replacement_map point at it). Replacing
        // the two TTF entries with a CJK-capable subset keeps every script
        // reference identical and stops Chinese from showing up as tofu boxes.
        final font = _fontReplacementFor(entryName, cjkFontBytes, cjkBoldFontBytes);
        if (font != null) {
          final original = entry.content as List<int>;
          if (!_sameBytes(original, font)) {
            archive.removeFile(entry);
            archive.addFile(ArchiveFile(entryName, font.length, font));
            fontsReplaced++;
          }
        }
      }
      if (rewritten == 0) {
        throw StateError('没有检测到任何被译文改写的编译脚本；不会生成无变化的 APK。请先完成翻译并烘焙。');
      }

      ZipEncoder().encodeStream(archive, output, autoClose: false);
      await output.close();
      final outputLength = await outputApk.length();
      if (outputLength < 22) throw const FormatException('重建后的 APK ZIP 文件不完整。');
      return RenpyApkRebuildResult(
        outputApk: outputApk,
        originalBytes: sourceLength,
        rebuiltBytes: outputLength,
        translationsAdded: rewritten,
        languageBootstrapAdded: false,
        cjkFontsReplaced: fontsReplaced,
        signaturesRemoved: removedSignatures,
        compiledTranslationsRemoved: 0,
        installable: false,
        nativeLibraryCount: nativeLibCount,
        nativeLibrary16KbCompatible: nativeLibCount > 0 && nativeLibCount == nativeLibCompatible,
        nativeLibraryReports: nativeReports,
        note: '已生成未签名 APK。译文已直接烘焙进原有 .rpyc 的 slot 2，游戏加载编译脚本时即为中文，无需语言切换。'
            '${fontsReplaced > 0 ? '已替换 $fontsReplaced 个字体为内置中文字体，中文不再显示为方框。' : '未注入中文字体，中文可能仍显示为方框。'}'
            '还需执行 ZIP 对齐、APK 签名和签名验证，当前文件不能直接安装。\n'
            'APK 内原生库：$nativeLibCount 个；通过 16 KB ELF 对齐筛查：$nativeLibCompatible 个。该筛查不能替代 Android 官方工具和真机验证。',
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

  static List<int>? _fontReplacementFor(
    String entryName,
    List<int>? cjkFontBytes,
    List<int>? cjkBoldFontBytes,
  ) {
    if (cjkFontBytes == null) return null;
    final lower = entryName.toLowerCase();
    if (!lower.endsWith('.ttf') && !lower.endsWith('.otf')) return null;
    if (lower.endsWith('x-dejavusans.ttf')) return cjkFontBytes;
    if (lower.endsWith('x-dejavusans-bold.ttf')) return cjkBoldFontBytes ?? cjkFontBytes;
    return null;
  }

  static bool _sameBytes(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  bool _isSignatureEntry(String name) {
    final normalized = name.replaceAll(r'\', '/');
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
    final normalized = path.replaceAll(r'\', '/');
    if (normalized.isEmpty ||
        normalized.startsWith('/') ||
        normalized.split('/').contains('..') ||
        normalized.contains(r'\')) {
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
    this.cjkFontsReplaced = 0,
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
  final int cjkFontsReplaced;
  final int signaturesRemoved;
  final int compiledTranslationsRemoved;

  /// Always false until ZIP alignment, signing and verification are completed.
  final bool installable;
  final String note;
  final int nativeLibraryCount;
  final bool nativeLibrary16KbCompatible;
  final List<String> nativeLibraryReports;
}

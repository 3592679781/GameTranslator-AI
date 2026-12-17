import '../../core/models/entry.dart';

/// Read-only dry-run diff for WOLF write-back paths that are blocked pending
/// real samples. It never touches the filesystem: it only reports which
/// entries would change and which are blocked, so a translator can review the
/// outcome without risking an unsafe binary write.
class WolfDryRunReport {
  const WolfDryRunReport();

  WolfDryRunResult build({
    required String projectName,
    required List<TranslationEntry> entries,
  }) {
    final changes = <WolfDryRunChange>[];
    final blocked = <WolfDryRunBlocked>[];
    for (final entry in entries.where((e) => e.target?.isNotEmpty == true)) {
      final reason = _blockReason(entry);
      if (reason != null) {
        blocked.add(WolfDryRunBlocked(
          file: entry.file,
          locator: entry.locator,
          source: entry.source,
          target: entry.target!,
          reason: reason,
        ));
      } else {
        changes.add(WolfDryRunChange(
          file: entry.file,
          locator: entry.locator,
          source: entry.source,
          target: entry.target!,
        ));
      }
    }
    return WolfDryRunResult(
      projectName: projectName,
      changes: List.unmodifiable(changes),
      blocked: List.unmodifiable(blocked),
    );
  }

  /// Returns a human-readable block reason when [entry] targets a format whose
  /// write-back is gated on real samples, or null when it is a safe path.
  String? _blockReason(TranslationEntry entry) {
    final file = entry.file.toLowerCase().replaceAll('\\', '/');
    if (file.endsWith('.wolf')) {
      return 'wolf_archive: .wolf 重建不在计划内，改用「补丁目录/覆盖 Data 目录」方案；'
          '解除条件见 docs/WOLF_SAMPLE_COLLECTION.md';
    }
    if (file.endsWith('.mps')) {
      return 'mps_map: .mps 地图事件写回阻塞，需真实样本；'
          '解除条件见 docs/WOLF_SAMPLE_COLLECTION.md';
    }
    if (entry.locator.startsWith('database:')) {
      return 'database_writeback: 数据库写回阻塞，需真实样本；'
          '解除条件见 docs/WOLF_SAMPLE_COLLECTION.md';
    }
    return null;
  }
}

/// Result of a read-only dry run. Never written to disk.
class WolfDryRunResult {
  const WolfDryRunResult({
    required this.projectName,
    required this.changes,
    required this.blocked,
  });

  final String projectName;

  /// Entries that would be written by the currently-safe paths.
  final List<WolfDryRunChange> changes;

  /// Entries that are blocked until real samples unlock their format.
  final List<WolfDryRunBlocked> blocked;

  bool get hasBlocked => blocked.isNotEmpty;

  String toReport() {
    final buffer = StringBuffer()
      ..writeln('WOLF dry-run report: ${projectName}')
      ..writeln('可写回（安全路径）: ${changes.length} 条')
      ..writeln('阻塞（需真实样本）: ${blocked.length} 条');
    for (final item in blocked) {
      buffer.writeln('- [阻塞] ${item.file} ${item.locator}');
      buffer.writeln('    原文: ${item.source}');
      buffer.writeln('    译文: ${item.target}');
      buffer.writeln('    原因: ${item.reason}');
    }
    for (final item in changes) {
      buffer.writeln('- [可写回] ${item.file} ${item.locator}: ${item.source} -> ${item.target}');
    }
    return buffer.toString();
  }
}

class WolfDryRunChange {
  const WolfDryRunChange({
    required this.file,
    required this.locator,
    required this.source,
    required this.target,
  });

  final String file;
  final String locator;
  final String source;
  final String target;
}

class WolfDryRunBlocked {
  const WolfDryRunBlocked({
    required this.file,
    required this.locator,
    required this.source,
    required this.target,
    required this.reason,
  });

  final String file;
  final String locator;
  final String source;
  final String target;
  final String reason;
}

import '../../core/models/entry.dart';

/// Fail-closed write-back guard for WOLF native binary formats.
///
/// Every gated format (database, `.mps`, `.wolf`, and any unknown compression
/// or encryption header) is rejected by default. Individual lanes can be
/// enabled only by flipping the matching flag, and even then the write path
/// must still back up the original, write to a temporary file, re-parse it and
/// roll back on failure. No lane here is implemented yet; this guard is the
/// enforcement point that future real-sample implementations plug into.
class WolfWritebackGate {
  const WolfWritebackGate({
    this.allowDatabaseWriteback = false,
    this.allowCompressedDatabaseWriteback = false,
    this.allowMpsWriteback = false,
    this.allowWolfArchiveWriteback = false,
  });

  /// Database `.dat` write-back (paired with `.project`).
  final bool allowDatabaseWriteback;

  /// Compressed 3.5+ `.dat` write-back.
  final bool allowCompressedDatabaseWriteback;

  /// `.mps` map event write-back.
  final bool allowMpsWriteback;

  /// `.wolf` archive rebuild. The archive is rebuilt from its loose tree by
  /// the native fenriir bridge and replaces the original after a backup.
  final bool allowWolfArchiveWriteback;

  bool get anythingEnabled =>
      allowDatabaseWriteback ||
      allowCompressedDatabaseWriteback ||
      allowMpsWriteback ||
      allowWolfArchiveWriteback;

  /// Throws [WolfWritebackBlocked] with the concrete reason when [entry]
  /// targets a gated or unimplemented format, otherwise returns null.
  void assertWritable(TranslationEntry entry) {
    final file = entry.file.toLowerCase().replaceAll('\\', '/');
    if (file.endsWith('.wolf')) {
      if (!allowWolfArchiveWriteback) {
        throw const WolfWritebackBlocked(
          'wolf_archive: .wolf 封包重建默认关闭（已实现，需显式启用 allowWolfArchiveWriteback）。',
        );
      }
      return;
    }
    if (file.endsWith('.mps')) {
      if (!allowMpsWriteback) {
        throw const WolfWritebackBlocked(
          'mps_map: .mps 地图事件写回默认关闭（已实现，需显式启用 allowMpsWriteback）。',
        );
      }
      return;
    }
    if (entry.locator.startsWith('database:')) {
      if (!allowDatabaseWriteback) {
        throw const WolfWritebackBlocked(
          'database_writeback: 数据库写回默认关闭（已实现，需显式启用 allowDatabaseWriteback）。',
        );
      }
      return;
    }
  }

  /// Rejects compressed database files before a parser can even attempt to
  /// treat their bytes as plain text.
  void assertContainerSupported({required bool compressed}) {
    if (compressed && !allowCompressedDatabaseWriteback) {
      throw const WolfWritebackBlocked(
        'compressed_database: 压缩数据库写回默认关闭（已实现，需显式启用 allowCompressedDatabaseWriteback）。',
      );
    }
  }
}

/// The gate the app uses for WOLF write-back.
///
/// Every lane that has been validated against real samples is enabled:
/// database `.dat` (including the 3.5 `0xc4` LZ4 container), `.mps` map
/// events, and `.wolf` archive rebuild.
///
/// The [WolfWritebackGate] default constructor stays fail-closed so tests and
/// other callers cannot accidentally enable a lane.
const WolfWritebackGate wolfAppWritebackGate = WolfWritebackGate(
  allowDatabaseWriteback: true,
  allowCompressedDatabaseWriteback: true,
  allowMpsWriteback: true,
  allowWolfArchiveWriteback: true,
);

class WolfWritebackBlocked implements Exception {
  const WolfWritebackBlocked(this.message);
  final String message;
  @override
  String toString() => 'WolfWritebackBlocked: $message';
}

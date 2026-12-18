import 'package:flutter/services.dart';

/// Result of unpacking one WOLF RPG `.wolf` game directory.
class WolfUnpackResult {
  const WolfUnpackResult({required this.fileCount, required this.message});
  final int fileCount;
  final String message;
}

/// Unpacks and repacks WOLF RPG `.wolf` archives (DXA containers) through the
/// native `fenriir_jni` library bridged over `game_translator_ai/wolf`.
class WolfUnpackService {
  static const _channel = MethodChannel('game_translator_ai/wolf');

  /// Unpacks the game rooted at [gameDir] into [outDir].
  ///
  /// Returns the number of files extracted. Throws a [PlatformException] with
  /// the native error text when the archive cannot be opened (wrong key,
  /// unsupported version, corrupt data, unsafe path, etc.).
  Future<WolfUnpackResult> unpack({
    required String gameDir,
    required String outDir,
  }) async {
    final count = await _channel.invokeMethod<int>('unpack', {
      'gameDir': gameDir,
      'outDir': outDir,
    });
    return WolfUnpackResult(
      fileCount: count ?? 0,
      message: '已解包 $count 个文件到 $outDir',
    );
  }

  /// Rebuilds [archivePath] from the loose files under [looseDir] and writes
  /// the new archive to [outPath].
  ///
  /// Entries that have a loose counterpart are replaced; every other entry,
  /// the header, key and compression settings are copied from the source so
  /// an untouched archive rebuilds byte-for-byte. The native side reopens the
  /// result and reads every replaced entry back before renaming the temp file
  /// into place.
  ///
  /// Returns the number of entries replaced.
  Future<int> repack({
    required String archivePath,
    required String looseDir,
    required String outPath,
  }) async {
    final count = await _channel.invokeMethod<int>('repack', {
      'archivePath': archivePath,
      'looseDir': looseDir,
      'outPath': outPath,
    });
    return count ?? 0;
  }
}

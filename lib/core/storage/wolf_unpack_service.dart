import 'package:flutter/services.dart';

/// Result of unpacking one WOLF RPG `.wolf` game directory.
class WolfUnpackResult {
  const WolfUnpackResult({required this.fileCount, required this.message});
  final int fileCount;
  final String message;
}

/// Unpacks WOLF RPG `.wolf` archives (DXA containers) into a plain `Data/`
/// directory via the native `fenriir_jni` library bridged through
/// `game_translator_ai/wolf`.
///
/// The app never rebuilds or re-encrypts `.wolf` archives: it extracts them
/// once and then works on the loose `Data/` directory, which the existing WOLF
/// adapter already handles end to end.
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
}

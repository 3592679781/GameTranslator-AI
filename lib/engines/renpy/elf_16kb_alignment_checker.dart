import 'dart:typed_data';

class ElfLoadAlignmentReport {
  const ElfLoadAlignmentReport({
    required this.isElf,
    required this.loadSegmentCount,
    required this.minimumAlignment,
    required this.compatible16Kb,
    required this.reason,
  });

  final bool isElf;
  final int loadSegmentCount;
  final int minimumAlignment;
  final bool compatible16Kb;
  final String reason;
}

/// Checks ELF PT_LOAD alignment. This is a screening check, not a substitute
/// for Android's bundletool/apk analyzer or testing on a 16 KB page-size device.
class Elf16KbAlignmentChecker {
  static const int requiredAlignment = 16384;

  ElfLoadAlignmentReport inspect(List<int> bytes) {
    if (bytes.length < 52 ||
        bytes[0] != 0x7f ||
        bytes[1] != 0x45 ||
        bytes[2] != 0x4c ||
        bytes[3] != 0x46) {
      return const ElfLoadAlignmentReport(
        isElf: false,
        loadSegmentCount: 0,
        minimumAlignment: 0,
        compatible16Kb: false,
        reason: '不是有效 ELF 文件或文件头不完整',
      );
    }
    final elfClass = bytes[4];
    final dataEncoding = bytes[5];
    if ((elfClass != 1 && elfClass != 2) ||
        (dataEncoding != 1 && dataEncoding != 2)) {
      return const ElfLoadAlignmentReport(
        isElf: false,
        loadSegmentCount: 0,
        minimumAlignment: 0,
        compatible16Kb: false,
        reason: '不支持的 ELF 位数或字节序',
      );
    }
    final data = ByteData.sublistView(Uint8List.fromList(bytes));
    final little = dataEncoding == 1;
    int u16(int offset) => data.getUint16(offset, little ? Endian.little : Endian.big);
    int u32(int offset) => data.getUint32(offset, little ? Endian.little : Endian.big);
    int u64(int offset) => data.getUint64(offset, little ? Endian.little : Endian.big);
    final is64 = elfClass == 2;
    final headerSize = is64 ? 64 : 52;
    if (bytes.length < headerSize) {
      return const ElfLoadAlignmentReport(
        isElf: false,
        loadSegmentCount: 0,
        minimumAlignment: 0,
        compatible16Kb: false,
        reason: 'ELF header truncated',
      );
    }
    final phoff = is64 ? u64(32) : u32(28);
    final phentsize = u16(is64 ? 54 : 42);
    final phnum = u16(is64 ? 56 : 44);
    final minimumEntrySize = is64 ? 56 : 32;
    if (phentsize < minimumEntrySize ||
        phoff > bytes.length ||
        phnum > 4096 ||
        phoff + phentsize * phnum > bytes.length) {
      return const ElfLoadAlignmentReport(
        isElf: true,
        loadSegmentCount: 0,
        minimumAlignment: 0,
        compatible16Kb: false,
        reason: 'ELF program header table 越界或格式异常',
      );
    }
    var loadCount = 0;
    var minimum = 0x7fffffff;
    for (var i = 0; i < phnum; i++) {
      final offset = phoff + i * phentsize;
      if (u32(offset) != 1) continue; // PT_LOAD
      loadCount++;
      final fileOffset = is64 ? u64(offset + 8) : u32(offset + 4);
      final virtualAddress = is64 ? u64(offset + 16) : u32(offset + 8);
      final alignment = is64 ? u64(offset + 48) : u32(offset + 28);
      if (alignment < minimum) minimum = alignment;
      if (alignment < requiredAlignment ||
          (alignment & (alignment - 1)) != 0 ||
          (virtualAddress % requiredAlignment) != (fileOffset % requiredAlignment)) {
        return ElfLoadAlignmentReport(
          isElf: true,
          loadSegmentCount: loadCount,
          minimumAlignment: alignment,
          compatible16Kb: false,
          reason: '存在 PT_LOAD 段低于 16 KB 对齐要求或地址偏移不匹配',
        );
      }
    }
    if (loadCount == 0) {
      return const ElfLoadAlignmentReport(
        isElf: true,
        loadSegmentCount: 0,
        minimumAlignment: 0,
        compatible16Kb: false,
        reason: '未找到 PT_LOAD 段',
      );
    }
    return ElfLoadAlignmentReport(
      isElf: true,
      loadSegmentCount: loadCount,
      minimumAlignment: minimum,
      compatible16Kb: true,
      reason: '所有检查到的 PT_LOAD 段均满足 16 KB 对齐筛查',
    );
  }
}

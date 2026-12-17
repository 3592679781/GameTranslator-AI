# WOLF RPG 最小样本生成清单

本文件说明如何为 WOLF RPG Editor 尚未实现的四项功能——数据库写回、压缩数据库、`.mps` 地图事件、`.wolf` 归档重建——准备**真实、可再分发**的样本。这些样本用于解除 `ENGINE_ADAPTER_MATRIX.md` 与 `WOLFRPG_FORMAT_RESEARCH.md` 里标记的「阻塞：需真实样本」状态。

> 铁律：不用手写字节伪造样本，不凭记忆写格式字段。样本必须由 WOLF RPG Editor（或其官方打包器）实际生成。所有不确定的格式细节统一写进 `WOLFRPG_FORMAT_RESEARCH.md` 并标注「待样本验证」。

## 1. 需要生成什么

用 **WOLF RPG Editor**（`http://www.silversecond.com/WolfRPGEditor/`，编辑器本体 freeware）新建一个最小工程，逐步扩到覆盖以下四类文件。每一步都导出**原始工程目录**（编辑前）和**编辑器打包产物**（打包后）两套。

| 目标 | 需要的最小文件 | 覆盖点 | 关键变量 |
|---|---|---|---|
| 数据库写回 | `Data/BasicData/*.project` + 同名 `.dat`（至少一个自定义数据库类型） | 类型/字段/记录三元组、字符串字段定位写回、整数字段不误改 | 字段类型 0/1、空字符串、含 NUL 结尾、UTF-8 vs Shift-JIS |
| 压缩数据库 | 编辑器 3.5+ 版本导出的 `*.dat`（`0xc4` 版本头） | LZ4 压缩容器、解压→改→重压缩→校验 | 压缩块边界、长度字段、footer 标记 |
| `.mps` 地图事件 | `Data/MapData/*.mps`，地图上放 1–2 个事件页，含 101/401 对白、102 选项 | 事件命令流解析、字符串跨度定位 | 地图版本头、层数、LZ4 压缩层、路线扩展字节 |
| `.wolf` 归档 | 编辑器「ゲームデータの暗号化/圧縮」生成的 `.wolf`（含 `BasicData/`、`MapData/`、`Data.wolf` 或分块 `.wolf`） | 归档容器、索引、加密/非加密、分块 | 是否加密、`.wolfx`/`.wolf` 分块、头部校验 |

## 2. 命名与目录约定

真实样本统一放到仓库外的私有目录（**不入 git**）：

```
$WOLF_SAMPLES_ROOT/
  v2_2x/           # 旧版 UTF-8 未压缩
  v3_3x/           # 旧版 + 压缩标记
  v3_5x/           # 3.5+ LZ4 容器
  packed/          # .wolf 归档产物
```

单个样本目录命名：

```
<版本>-<编码>-<功能>-<序号>/
  例: v3_5x-utf8-commonevent-001/
  例: v3_5x-sjis-database-001/
  例: v3_5x-utf8-mps-001/
  例: packed-encrypted-wolf-001/
```

每个样本目录必须带一份 `SOURCE.txt`（见下）和编辑前的原始文件、打包后的产物。

## 3. 来源与再分发许可

每个样本目录放一个 `SOURCE.txt`，字段固定：

```text
tool: WOLF RPG Editor
tool_version: <编辑器版本号，如 3.735>
os: <Windows 版本，如 Windows 11 x64>
locale: <生成时的系统区域/ANSI 代码页，如 ja-JP / cp932>
date: <YYYY-MM-DD>
generator: <谁生成>
project: <工程名>
license: <再分发许可，见下>
notes: <任何非默认设置，如字体、系统区域、是否加密>
```

**许可要求**：WOLF RPG Editor 本体是 freeware，但**用它生成的内容是否可再分发取决于游戏作者的授权**。样本必须是：
- 你自己用编辑器新建的、不包含任何第三方素材的工程，或
- 获得原作者明确书面授权可再分发的工程片段。

禁止把商业游戏的 `Data/` 目录原样塞进样本。样本里不得包含受版权保护的图片、音乐、字体或文本。

## 4. 如何接入测试（skip-if-missing）

真实样本不放仓库，测试运行时从环境变量读目录：

```dart
// 约定：WOLF_SAMPLES_ROOT 指向样本根目录，缺则跳过。
final root = Platform.environment['WOLF_SAMPLES_ROOT'];
if (root == null || root.isEmpty) {
  markTestSkipped('未设置 WOLF_SAMPLES_ROOT，跳过真实样本测试。');
  return;
}
```

见 `test/wolf_real_samples_test.dart` 的骨架。合成 fixture 只保留给「格式拒绝/边界」类测试，不允许伪装成「兼容通过」。

## 5. 解除「阻塞」的条件

- **数据库写回**：拿到 `*.project` + 同名 `.dat` 真实样本，dry-run 差异报告与实际写入对拍通过，且用 WOLF RPG Editor 重新打开工程无误。
- **压缩数据库**：拿到 3.5+ `0xc4` 版本样本，解压/重压缩/再解析 round-trip 通过。
- **`.mps` 地图事件**：拿到真实 `.mps`（含对白与选项），命令流定位与写回对拍通过。
- **`.wolf` 归档**：拿到官方打包产物（含是否加密两套），容器解析/索引/覆盖 `Data/` 目录方案通过。`.wolf` 重建仍不在计划内，先做「补丁目录/覆盖 Data 目录」路径。

## 6. 参考实现对拍（先确认许可证）

以下项目只作**格式规格与对拍对象**，用于核对解析出的字段值和偏移。除非许可证允许，否则**不直接复制代码**：

| 项目 | 语言 | 许可证 | 用途 |
|---|---|---|---|
| [WolfTL](https://github.com/Sinflower/WolfTL) | C++ | MIT | CommonEvent/数据库/地图提取与 patch |
| [UberWolf](https://github.com/Sinflower/UberWolf) | C# | MIT | Wolf RPG 解密/解包（含 Pro） |
| [wolf-rpg-formats](https://github.com/djytw/wolf-rpg-formats) | Kaitai | MIT | 格式结构参考（本仓库已引用） |
| [Wolf Trans (wolftrans)](https://github.com/elizagamedev/wolftrans) | Ruby | MPL-2.0 | 翻译补丁文件格式参考 |

- **MIT**：可参考、可对照，可重实现；若整段搬运需保留原版权与许可声明（见 `THIRD_PARTY_NOTICES.md`）。
- **MPL-2.0**：文件级 copyleft。直接复制其源文件需保留 MPL 声明并把改动文件按 MPL 发布；本仓库当前只作行为对拍，不复制。
- **Wolf Trans 补丁格式**（`BEGIN STRING` / `CONTEXT MPS:...`）仅作概念参考，不在本仓库实现。

> 许可证细节以各仓库 `LICENSE` 文件为准，本表只是抓取摘要，不构成法律意见。确认后再决定是否引用或对照。

# 游戏引擎支持格式与当前限制

本表区分“已实现并可提取/写回”“仅支持文本交换文件”和“尚未实现”。引擎被识别不代表 APK/归档包可直接重建。所有二进制格式必须经过对应解析器，禁止按普通文本盲目覆盖。

## 当前适配状态

| 引擎/格式 | 当前可识别与支持内容 | 提取/写回能力 | 当前限制 |
|---|---|---|---|
| RPG Maker MV / MZ | `data/*.json`、`www/data/*.json`；地图、公共事件、队伍、角色、职业、物品、武器、防具、技能、状态、敌人、系统等常见 JSON | 已实现 JSON 文本提取、定位写回和备份；对白连续块、选项和部分名称字段 | 不处理加密/压缩的 `.rpgmvp/.rpgmvo/.rpgmvm` 资源；不直接重建 APK；插件自定义字段可能未覆盖 |
| RPG Maker XP / VX / VX Ace | 当前没有完整的对应二进制数据库适配器 | 尚不支持 `.rxdata/.rvdata/.rvdata2` 的完整提取和写回 | 这些文件是 Ruby Marshal 数据，不能当 JSON/文本处理；加密归档也未支持 |
| Ren’Py（目录项目） | `.rpy` 翻译脚本；含 `old/new` 字符串和可识别对白块 | 已实现定位提取、占位符保护和脚本写回 | 不等于完整 Ren’Py AST 解析；动态拼接、复杂 Python 表达式、部分多行/特殊语法可能漏提；建议先备份 |
| Ren’Py（APK） | 支持识别/提取 APK 工作副本；离线 `.rpyc` 反编译桥接 | 重建器可将工作目录中的 `tl/chinese/*.rpy` 加入 APK ZIP，并移除旧签名文件；签名由独立签名器完成 | 仅覆盖已识别的 `assets/game/` 或 `assets/x-game/` 资源根；加密 ZIP 条目不支持；重建 APK 必须重新签名；签名证书与原版不同可能无法覆盖安装；16 KB ELF 检查不能代替真机验证 |
| TyranoScript | `data/scenario/**/*.ks` | 已实现对白行提取、KAG 标签占位保护和按行写回 | 不解析/改写嵌入式 JavaScript、宏表达式；加密或打包资源不支持 |
| Kirikiri / KAG | `.ks` 脚本及 `startup.tjs` 等项目标记 | 已实现 KAG 文本行提取、标签保护和写回 | XP3 归档、加密脚本、复杂脚本块尚未支持；不会解包受保护归档 |
| SakiEngine | `GameScript/**/*.sks`，排除配置脚本 | 已实现对白/旁白/菜单文本提取，并按语言片段更新或追加目标语言 | 仅覆盖已识别 SKS 语法；复杂嵌套表达式、资源包和 SakiPack 归档不支持 |
| WOLF RPG Editor | `Data/BasicData/Game.dat` 等项目标记、松散 UTF-8/Shift-JIS TXT、CommonEvent、旧版未压缩与 3.5+ `0xc4` LZ4 压缩数据库、`.mps` 地图事件 | 松散 TXT、旧版与 3.5+ LZ4 CommonEvent、数据库（UTF-8/Shift-JIS，含压缩）与 `.mps` 地图对白/选项（101/102）均有写回 | `.wolf` 归档重建仍**阻塞：需真实样本**；解除条件见 `docs/WOLF_SAMPLE_COLLECTION.md`。 |
| Godot | `project.godot`、PO/CSV 交换文件；部分 `.tscn/.tres` 文本属性（text、placeholder_text、tooltip_text、title、dialog_text、hint_text） | PO/CSV 结构化读写；指定场景/资源属性可定位写回 | 不处理 PCK、`.translation/.mo` 二进制和 GDScript；未覆盖的属性不会提取；不直接重建 APK |
| Visionaire Studio | 项目中的 PO/CSV 语言交换文件 | 已实现 PO/CSV 提取与结构化写回 | 需要先从编辑器导出受支持的文本交换文件；不直接解析专有编译数据或重建游戏包 |
| Unity / XUnity | 当前以 XUnity 文本导出/可识别文本资源为适配方向 | 请以实际导入后识别到的文件类型和提取结果为准 | 尚不能宣称通用 Unity APK/AssetBundle 重建；IL2CPP、AssetBundle、加密资源和运行时动态文本需要单独适配 |

## 安全与兼容约束

- 原始 APK/游戏文件不应被直接覆盖；重建输出应另存并保留原件。
- APK 重建、ZIP 对齐、签名、签名验证是不同步骤；只有全部成功才能称为可安装 APK。
- Android APK 重新签名后，签名证书通常与原游戏不一致；可能需要卸载原版后安装，卸载前先备份存档。
- 识别成功不等于提取完整；提取成功也不等于写回/重建成功。
- 任何写回必须验证定位符仍匹配原文，并保留备份；解析不确定时应拒绝写回，而不是破坏文件。
- 对于不支持的压缩/加密二进制资源，应明确提示用户先导出官方 PO/CSV/TXT，而不是伪装成已支持。

## 回归测试要求

每个适配器都应覆盖：对白、旁白、选项、多行文本、转义引号、非 ASCII 字符、引擎标签/占位符、重复文本、注释、CRLF/LF、畸形输入、原文变化后的拒绝写回、备份，以及提取 -> 写回 -> 再提取的往返测试。

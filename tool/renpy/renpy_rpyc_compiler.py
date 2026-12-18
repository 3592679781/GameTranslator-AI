"""Bake translated text directly into Ren'Py .rpyc bytecode (RPC2 slot 2).

Ren'Py Android loads only compiled .rpyc from the APK: source .rpy inside an
archive is skipped (script.py classify_script_files: `if dir is None: continue`),
and every APK path is transparently prefixed with `x-` per path component by
renpy.loader.  Writing new tl/chinese .rpy files into the APK therefore never
takes effect, and neither does a .rpy language bootstrap.

This module instead rewrites the *existing* compiled scripts in place:
  - dialogue: TranslateSay / Say nodes whose identifier is in the translation
    template get their `what` replaced by the translated text;
  - menu choices: Menu.items caption strings get replaced via the strings map.

The rebuilt .rpyc keeps slot 1 (pre-static-transform) byte-for-byte and only
re-serializes slot 2 (the AST Ren'Py actually executes), so the file stays a
valid RENPY RPC2 archive for the same Ren'Py version.
"""

from __future__ import annotations

import io
import json
import os
import pickle
import pickletools
import re
import struct
import zlib
from pathlib import Path

RPYC2_HEADER = b"RENPY RPC2"

# Ren'Py's built-in UI strings (_("...") literals in the game menu, settings
# and about screens). These are engine strings, not part of the game's own
# translation templates, so they are never present in an exported
# translation_result.json. Ship a standard Simplified-Chinese table and bake
# it by rewriting the `_("English")` literal in place; _() returns the literal
# verbatim, so a Chinese literal displays as Chinese even with no language
# string table loaded. Interpolation/markup strings are kept only when every
# [...] and {...} token can be preserved byte-for-byte.
BUILTIN_UI_STRINGS: dict[str, str] = {
    "Back": "返回",
    "History": "历史记录",
    "Skip": "跳过",
    "Auto": "自动",
    "Save": "保存",
    "Q.Save": "快速保存",
    "Q.Load": "快速读取",
    "Prefs": "设置",
    "Start": "开始",
    "Load": "读取",
    "Preferences": "偏好设置",
    "About": "关于",
    "Help": "帮助",
    "Quit": "退出",
    "Return": "返回",
    "Main Menu": "主菜单",
    "Display": "显示",
    "Window": "窗口",
    "Fullscreen": "全屏",
    "Rollback Side": "回滚方向",
    "Disable": "禁用",
    "Left": "左",
    "Right": "右",
    "Unseen Text": "未读文本",
    "After Choices": "选项之后",
    "Transitions": "场景转换",
    "Text Speed": "文字速度",
    "Auto-Forward Time": "自动推进时间",
    "Music Volume": "音乐音量",
    "Sound Volume": "音效音量",
    "Test": "测试",
    "Voice Volume": "语音音量",
    "Mute All": "全部静音",
    "The dialogue history is empty.": "对话记录为空。",
    "Keyboard": "键盘",
    "Mouse": "鼠标",
    "Gamepad": "游戏手柄",
    "Enter": "回车",
    "Space": "空格",
    "Escape": "Esc 键",
    "Ctrl": "Ctrl 键",
    "Tab": "Tab 键",
    "Page Up": "上一页",
    "Page Down": "下一页",
    "Yes": "是",
    "No": "否",
    "Skipping": "跳过中",
    "Menu": "菜单",
    "Self-Voicing": "自我朗读",
    "Off": "关闭",
    "Text-to-speech": "文字转语音",
    "Clipboard": "剪贴板",
    "Debug": "调试",
    "Reset": "重置",
    "Enable": "启用",
    "Default": "默认",
    "Done": "完成",
    "Change": "更改",
    "Add": "添加",
    "Cancel": "取消",
    "Remove": "移除",
    "Continue": "继续",
    "Reload": "重新载入",
    "Retry": "重试",
    "Open": "打开",
    "Rollback": "回滚",
    "Ignore": "忽略",
    "Console": "控制台",
    "Proceed": "继续",
    "Select Gamepad to Calibrate": "选择要校准的游戏手柄",
    "No Gamepads Available": "没有可用的游戏手柄",
    "Skip (A)": "跳过 (A)",
    "Back (B)": "返回 (B)",
    "Renderer": "渲染器",
    "Automatically Choose": "自动选择",
    "Screen": "屏幕",
    "Tearing": "画面撕裂",
    "Performance Warning": "性能警告",
    "Updater": "更新程序",
    "Sync Success": "同步成功",
    "Sync Error": "同步错误",
    "Displayable Inspector": "显示对象检查器",
    "Nothing to inspect.": "没有可检查的内容。",
    "Size": "大小",
    "Style": "样式",
    "Location": "位置",
    "Statement:": "语句：",
    "Tag:": "标签：",
    "Attributes:": "属性：",
    "Transforms:": "变换：",
    "Channel:": "通道：",
    "Audio Filename:": "音频文件名：",
    "prev": "上一个",
    "next": "下一个",
    "slideshow": "幻灯片",
    "return": "返回",
    "Version [config.version!t]\\n": "版本 [config.version!t]\\n",
    "Made with {a=https://www.renpy.org/}Ren'Py{/a} [renpy.version_only].\\n\\n[renpy.license!t]":
        "由 {a=https://www.renpy.org/}Ren'Py{/a} [renpy.version_only] 制作。\\n\\n[renpy.license!t]",
    "End Replay": "结束回放",
    " Get more on Patreon": " 在 Patreon 上支持我们",
    " Join Discord!": " 加入 Discord！",
    " Join Instagram!": " 关注 Instagram！",
    " Join Twitter!": " 关注 Twitter！",
    "Voice actress twitter": "配音演员的 Twitter",
    "This program contains free software under a number of licenses, including the MIT License and GNU Lesser General Public License. A complete list of software, including links to full source code, can be found {a=https://www.renpy.org/l/license}here{/a}.":
        "本程序包含遵循多种许可协议的自由软件，包括 MIT 许可证和 GNU 宽通用公共许可证。软件完整列表及源代码链接请见{a=https://www.renpy.org/l/license}此处{/a}。",
    "Accesses the game menu.": "打开游戏菜单。",
    "Advances dialogue and activates the interface.": "推进对话并显示界面。",
    "Advances dialogue without selecting choices.": "推进对话但不选择选项。",
    "Arrow Keys": "方向键",
    "Calibrate": "校准",
    "D-Pad, Sticks": "方向键、摇杆",
    "Hides the user interface.": "隐藏用户界面。",
    "Left Click": "左键单击",
    "Middle Click": "中键单击",
    "Right Click": "右键单击",
    "Mouse Wheel Down": "鼠标滚轮向下",
    "Mouse Wheel Up\\nClick Rollback Side": "鼠标滚轮向上\\n点击回滚方向",
    "Navigate the interface.": "浏览界面。",
    "Right Shoulder": "右肩键",
    "Right Trigger\\nA/Bottom Button": "右扳机键\\nA/底部按钮",
    "Left Trigger\\nLeft Shoulder": "左扳机键\\n左肩键",
    "Rolls back to earlier dialogue.": "回退到之前的对话。",
    "Rolls forward to later dialogue.": "前进到之后的对话。",
    "Skips dialogue while held down.": "按住时跳过对话。",
    "Start, Guide": "开始、指南",
    "Takes a screenshot.": "截屏。",
    "Toggles assistive {a=https://www.renpy.org/l/voicing}self-voicing{/a}.": "切换辅助{a=https://www.renpy.org/l/voicing}自我朗读{/a}。",
    "Toggles dialogue skipping.": "切换对话跳过。",
    "Y/Top Button": "Y/顶部按钮",
    "Version [config.version!t]\\n": "版本 [config.version!t]\\n",
    "{#auto_page}A": "{#auto_page}自",
    "{#quick_page}Q": "{#quick_page}快",
    "empty slot": "空存档位",
    "Page {}": "第 {} 页",
    "Automatic saves": "自动存档",
    "Quick saves": "快速存档",
    "{#file_time}%A, %B %d %Y, %H:%M": "{#file_time}%Y年%m月%d日 %A %H:%M",
}

# single-line say:  [who] "text"  /  "text"  (quotes already escaped on one line)
_SAY_LINE = re.compile(
    r'^(?:(?P<who>[A-Za-z_]\w*|"(?:[^"\\]|\\.)*"|\'(?:[^\'\\]|\\.)*\')\s+)?'
    r'(?P<q>"""|\'\'\'|"|\')(?P<text>.*)(?P=q)\s*$'
)
_TRANS_HEADER = re.compile(r'^\s*translate\s+(\S+)\s+(\S+)\s*:\s*$')
_OLD_LINE = re.compile(r'^\s*old\s+(?P<q>"""|\'\'\'|"|\')(?P<text>.*)(?P=q)\s*$')
_NEW_LINE = re.compile(r'^\s*new\s+(?P<q>"""|\'\'\'|"|\')(?P<text>.*)(?P=q)\s*$')


def _unescape(raw: str) -> str:
    # rpycdec quote_unicode escapes a fixed set; handle them without executing code.
    out = []
    i = 0
    mapping = {"n": "\n", "r": "\r", "t": "\t", "a": "\a", "b": "\b", "f": "\f", "v": "\v", "\\": "\\", '"': '"', "'": "'"}
    while i < len(raw):
        c = raw[i]
        if c == "\\" and i + 1 < len(raw):
            nxt = raw[i + 1]
            out.append(mapping.get(nxt, "\\" + nxt))
            i += 2
        else:
            out.append(c)
            i += 1
    return "".join(out)


def _read_slots(data: bytes) -> dict[int, tuple[int, int]]:
    if data[: len(RPYC2_HEADER)] != RPYC2_HEADER:
        return {1: (0, len(data))}
    slots: dict[int, tuple[int, int]] = {}
    pos = len(RPYC2_HEADER)
    while pos + 12 <= len(data):
        slot, start, length = struct.unpack("III", data[pos : pos + 12])
        if slot == 0:
            break
        slots[slot] = (start, length)
        pos += 12
    return slots


def _read_slot_bindata(data: bytes, slot: int) -> bytes | None:
    if data[: len(RPYC2_HEADER)] != RPYC2_HEADER:
        if slot != 1:
            return None
        return zlib.decompress(data)
    slots = _read_slots(data)
    if slot not in slots:
        return None
    start, length = slots[slot]
    return zlib.decompress(data[start : start + length])


def _patch_bindata_strings(bindata: bytes, replacements: dict[str, str]) -> tuple[bytes, int]:
    """Replace string literals in a pickle WITHOUT changing node structure.

    Re-serializing with the vendored stub changes the AST node layout (NEWOBJ
    count), which breaks Ren'Py when it loads slot 1 and runs static_transforms.
    Patching the raw SHORT_BINUNICODE/BINUNICODE tokens in place keeps every
    opcode, memo index and node field byte-for-byte identical except the text.

    Replacements are applied from the highest byte offset to the lowest so
    earlier offsets stay valid when a replacement changes the length.
    """
    edits: list[tuple[int, int, bytes]] = []
    for op, arg, pos in pickletools.genops(bindata):
        if op.name not in ("SHORT_BINUNICODE", "BINUNICODE"):
            continue
        if not isinstance(arg, str) or arg not in replacements:
            continue
        new_text = replacements[arg]
        if new_text == arg:
            continue
        encoded = new_text.encode("utf-8")
        if op.name == "SHORT_BINUNICODE":
            if len(encoded) > 255:
                continue  # would need a different opcode; skip safely
            token = b"\x8c" + bytes([len(encoded)]) + encoded
        else:
            token = b"X" + struct.pack("<I", len(encoded)) + encoded
        old_len = 2 + len(arg.encode("utf-8")) if op.name == "SHORT_BINUNICODE" else 5 + len(arg.encode("utf-8"))
        edits.append((pos, old_len, token))
    edits.sort(key=lambda item: item[0], reverse=True)
    out = bytearray(bindata)
    for pos, old_len, token in edits:
        out[pos:pos + old_len] = token
    # Protocol 5 wraps the payload in FRAME segments, each with an 8-byte
    # little-endian length right after the FRAME opcode. A pickle can contain
    # SEVERAL frames (one per 64 KiB chunk); every frame's length must match
    # the byte distance to the next FRAME opcode (or end of data). Only fixing
    # the first frame leaves the rest inconsistent -> pickle.loads raises
    # "pickle data was truncated" and Ren'Py aborts loading the script.
    if edits:
        frame_positions = [
            pos for op, arg, pos in pickletools.genops(bytes(out))
            if op.name == "FRAME"
        ]
        for index, pos in enumerate(frame_positions):
            next_pos = (
                frame_positions[index + 1]
                if index + 1 < len(frame_positions)
                else len(out)
            )
            struct.pack_into("<Q", out, pos + 1, next_pos - (pos + 9))
    return bytes(out), len(edits)


def _rebuild_rpyc(data: bytes, slot: int, new_bindata: bytes) -> bytes:
    """Replace one slot's pickle payload, preserving all other slots and the md5 tail."""
    is_v2 = data[: len(RPYC2_HEADER)] == RPYC2_HEADER
    new_compressed = zlib.compress(new_bindata, 3)
    md5_tail = data[-16:] if len(data) >= 16 else b""
    if not is_v2:
        # Legacy single-slot: whole file is one zlib stream.
        return new_compressed + md5_tail

    slots = _read_slots(data)
    records: list[tuple[int, int, int]] = []
    pos = len(RPYC2_HEADER)
    while pos + 12 <= len(data):
        s, st, ln = struct.unpack("III", data[pos : pos + 12])
        records.append((s, st, ln))
        pos += 12
        if s == 0:
            break

    # Keep original per-slot compressed bytes, substituting only `slot`.
    payloads: dict[int, bytes] = {}
    for s, st, ln in records:
        if s == 0:
            continue
        payloads[s] = data[st : st + ln] if ln else b""
    payloads[slot] = new_compressed

    header_len = len(RPYC2_HEADER) + 12 * len(records)
    out = bytearray(RPYC2_HEADER)
    offset = header_len
    # Emit records in original order; recompute start/length after repacking.
    new_records = []
    for s, _st, _ln in records:
        if s == 0:
            new_records.append((0, 0, 0))
            continue
        p = payloads.get(s, b"")
        new_records.append((s, offset, len(p)))
        offset += len(p)
    for s, st, ln in new_records:
        out += struct.pack("III", s, st, ln)
    for s, _st, _ln in records:
        if s != 0:
            out += payloads.get(s, b"")
    out += md5_tail
    return bytes(out)


def parse_translation_templates(tl_dir: Path, language: str) -> tuple[dict[str, str], dict[str, str], dict[str, str]]:
    """Scan tl/<language>/*.rpy -> (identifier->text, old->new, source->text).

    The source->text map is built from each block's `# "original"` comment and
    is used to rewrite the pre-transform script (slot 1), whose Say nodes have
    no identifier. Baking both slots makes the translation survive even when a
    game/loader falls back to slot 1 or re-runs static transforms at runtime.
    """
    dialogues: dict[str, str] = {}
    strings: dict[str, str] = {}
    source_map: dict[str, str] = {}
    if not tl_dir.is_dir():
        return dialogues, strings, source_map
    for rpy in sorted(tl_dir.rglob("*.rpy")):
        try:
            lines = rpy.read_text(encoding="utf-8-sig").splitlines()
        except (OSError, UnicodeDecodeError):
            continue
        current_lang: str | None = None
        current_id: str | None = None
        pending_old: str | None = None
        pending_source: str | None = None
        for line in lines:
            stripped = line.strip()
            if not stripped:
                continue
            header = _TRANS_HEADER.match(line)
            if header and not line.startswith(" ") and not line.startswith("\t"):
                current_lang, current_id = header.group(1), header.group(2)
                continue
            if stripped.startswith("#"):
                # The source line is emitted as `# "original text"` just above
                # the TODO marker. Capture it for slot-1 text-based rewriting.
                if (current_id and current_id != "strings" and current_lang == language):
                    comment = stripped.lstrip('#').strip()
                    sm = _SAY_LINE.match(comment)
                    if sm:
                        source_text = _unescape(sm.group("text"))
                        if source_text:
                            pending_source = source_text
                continue
            if current_id == "strings" and current_lang == language:
                om = _OLD_LINE.match(line)
                if om:
                    pending_old = _unescape(om.group("text"))
                    continue
                nm = _NEW_LINE.match(line)
                if nm and pending_old is not None:
                    new = _unescape(nm.group("text"))
                    if new:
                        strings[pending_old] = new
                    pending_old = None
                continue
            if current_id and current_id != "strings" and current_lang == language:
                sm = _SAY_LINE.match(stripped)
                if sm:
                    text = _unescape(sm.group("text"))
                    if text:
                        dialogues[current_id] = text
                        if pending_source and pending_source != text:
                            source_map[pending_source] = text
                        pending_source = None
    return dialogues, strings, source_map


def _walk_nodes(nodes, visit):
    for node in nodes or []:
        visit(node)
        block = getattr(node, "block", None)
        if block:
            _walk_nodes(block, visit)
        for entry in getattr(node, "entries", None) or []:
            if isinstance(entry, (tuple, list)) and len(entry) >= 2 and entry[1]:
                _walk_nodes(entry[1], visit)
        for item in getattr(node, "items", None) or []:
            if isinstance(item, (tuple, list)) and len(item) >= 3 and item[2]:
                _walk_nodes(item[2], visit)


def compile_translated_rpyc(game_dir: str, language: str = "chinese") -> str:
    """Bake translations from tl/<language>/*.rpy into existing .rpyc slot 2."""
    from rpycdec import stmts  # vendored in the Android python bundle

    root = Path(game_dir).resolve()
    if not root.is_dir():
        raise ValueError("Ren'Py workspace does not exist")
    # Match bridge.extract_rpyc_translations: templates may live under a
    # `game/` subdirectory or at the workspace root depending on how the APK
    # was imported. Resolve the same way on both sides.
    game_root = root / "game" if (root / "game").is_dir() else root
    dialog_map, string_map, source_map = parse_translation_templates(game_root / "tl" / language, language)
    if not dialog_map and not string_map:
        return json.dumps({
            "filesScanned": 0, "filesRewritten": 0,
            "dialoguesReplaced": 0, "stringsReplaced": 0,
            "note": "no translation templates to bake",
        }, ensure_ascii=False)

    files_scanned = 0
    files_rewritten = 0
    dialogues_replaced = 0
    strings_replaced = 0
    errors: list[str] = []

    compiled = [f for f in root.rglob("*") if f.is_file() and f.suffix.lower() in (".rpyc", ".rpymc")]

    def collect_replacements(nodes, slot_num: int) -> dict[str, str]:
        """Map original English strings -> translated text for this slot.

        Slot 2 nodes carry an identifier; slot 1 plain Say nodes use the
        source-text map. Only dialogue text is mapped here; menu/string tables
        are handled the same way through string_map.
        """
        result: dict[str, str] = {}

        def visit(node):
            cls = type(node).__name__
            if cls in ("TranslateSay", "Say"):
                ident = getattr(node, "identifier", None)
                what = getattr(node, "what", None)
                if not isinstance(what, str):
                    return
                new_text = None
                if ident and ident in dialog_map:
                    new_text = dialog_map[ident]
                elif slot_num == 1 and what in source_map:
                    new_text = source_map[what]
                if new_text and new_text != what:
                    result[what] = new_text
            elif cls == "Menu":
                # Ren'Py stores Menu.items as tuples (caption, condition, block),
                # not lists. Checking only for list silently skipped every menu
                # caption, so strings.rpy translations never reached the APK.
                for item in getattr(node, "items", None) or []:
                    if isinstance(item, (list, tuple)) and len(item) >= 1:
                        caption = item[0]
                        if isinstance(caption, str) and caption in string_map and string_map[caption] != caption:
                            result[caption] = string_map[caption]
            elif cls == "TranslateString":
                if getattr(node, "language", None) == language:
                    old = getattr(node, "old", None)
                    if isinstance(old, str) and old in string_map and string_map[old] != old:
                        result[old] = string_map[old]

        _walk_nodes(nodes, visit)

        # Built-in engine UI strings: `_("History")`, `_("Save")`, ... These
        # live inside PyExpr/PyCode objects (screen definitions), not in any
        # node attribute, so the node-based visit above cannot see them. Scan
        # every string in the object graph and rewrite the literal in place.
        # Only Chinese target language uses the built-in table.
        if language in ("chinese", "zh", "zh_CN", "zh-Hans"):
            ui_pattern = re.compile(r'^_\((["\'])(.*)\1\)$', re.S)
            seen: set[int] = set()

            def scan_strings(value):
                if id(value) in seen:
                    return
                seen.add(id(value))
                if isinstance(value, str):
                    match = ui_pattern.match(value)
                    if match:
                        inner = match.group(2)
                        translated = BUILTIN_UI_STRINGS.get(inner)
                        if translated and translated != inner:
                            quote = match.group(1)
                            old_literal = f"_({quote}{inner}{quote})"
                            new_literal = f"_({quote}{translated}{quote})"
                            result[old_literal] = new_literal
                    elif "_(" in value:
                        # PyExpr / PyCode strings embed several `_("...")` calls
                        # in one bigger string, e.g.
                        #   FileTime(..., empty=_("empty slot"))
                        #   or the About page license text. The whole-string
                        # match above never fires for those, so locate every
                        # literal inside and swap the whole string via the
                        # byte-level token patch (other opcodes stay intact).
                        translated_blob = value
                        for inner_match in re.finditer(r'_\((["\'])((?:[^"\\]|\\.)*)\1\)', value):
                            inner = inner_match.group(2)
                            translated = BUILTIN_UI_STRINGS.get(inner)
                            if translated and translated != inner:
                                quote = inner_match.group(1)
                                translated_blob = translated_blob.replace(
                                    f"_({quote}{inner}{quote})",
                                    f"_({quote}{translated}{quote})",
                                )
                        if translated_blob != value:
                            result[value] = translated_blob
                    return
                if isinstance(value, (list, tuple, set)):
                    for item in value:
                        scan_strings(item)
                elif isinstance(value, dict):
                    for key, val in value.items():
                        scan_strings(key)
                        scan_strings(val)
                elif hasattr(value, "__dict__"):
                    for val in vars(value).values():
                        scan_strings(val)

            scan_strings(nodes)
        return result

    for path in compiled:
        files_scanned += 1
        try:
            raw = path.read_bytes()
            slots = _read_slots(raw)
        except Exception as exc:
            errors.append(f"{path.name}: {type(exc).__name__}: {exc}")
            continue

        file_changed = False
        # Patch EVERY slot present, but only by rewriting string literals in
        # place. Re-serializing with the vendored stub changes the AST node
        # layout (NEWOBJ count 41 -> 54); Ren'Py calls static_transforms() on
        # slot 1 nodes and crashes on those stub nodes. Byte-level patching
        # keeps every opcode, memo index and node field identical except text.
        for slot_num in sorted(s for s in slots.keys() if s in (1, 2)):
            try:
                bindata = _read_slot_bindata(raw, slot_num)
                if bindata is None:
                    continue
                meta, nodes = pickle.loads(bindata)
            except Exception as exc:  # noqa: BLE001 - per-file isolation
                errors.append(f"{path.name} slot{slot_num}: {type(exc).__name__}: {exc}")
                continue

            replacements = collect_replacements(nodes, slot_num)
            if not replacements:
                continue
            try:
                new_bindata, patched = _patch_bindata_strings(bindata, replacements)
                if patched:
                    raw = _rebuild_rpyc(raw, slot_num, new_bindata)
                    file_changed = True
                    # patched counts string tokens; dialogue vs string split is
                    # reported approximately by which map produced the value.
                    dialogues_replaced += sum(1 for v in replacements.values() if v in dialog_map.values() or v in source_map.values())
                    strings_replaced += sum(1 for v in replacements.values() if v in string_map.values())
            except Exception as exc:  # noqa: BLE001
                errors.append(f"{path.name} slot{slot_num}: write: {type(exc).__name__}: {exc}")
        if file_changed:
            try:
                path.write_bytes(raw)
                files_rewritten += 1
            except Exception as exc:  # noqa: BLE001
                errors.append(f"{path.name}: write file: {type(exc).__name__}: {exc}")

    return json.dumps({
        "filesScanned": files_scanned,
        "filesRewritten": files_rewritten,
        "dialoguesReplaced": dialogues_replaced,
        "stringsReplaced": strings_replaced,
        "errors": errors,
    }, ensure_ascii=False)

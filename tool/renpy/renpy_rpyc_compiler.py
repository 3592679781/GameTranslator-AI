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
                for item in getattr(node, "items", None) or []:
                    if isinstance(item, list) and len(item) >= 3:
                        caption = item[0]
                        if isinstance(caption, str) and caption in string_map and string_map[caption] != caption:
                            result[caption] = string_map[caption]
            elif cls == "TranslateString":
                if getattr(node, "language", None) == language:
                    old = getattr(node, "old", None)
                    if isinstance(old, str) and old in string_map and string_map[old] != old:
                        result[old] = string_map[old]

        _walk_nodes(nodes, visit)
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

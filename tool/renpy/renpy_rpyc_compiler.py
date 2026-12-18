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


def parse_translation_templates(tl_dir: Path, language: str) -> tuple[dict[str, str], dict[str, str]]:
    """Scan tl/<language>/*.rpy -> (identifier->text, old->new)."""
    dialogues: dict[str, str] = {}
    strings: dict[str, str] = {}
    if not tl_dir.is_dir():
        return dialogues, strings
    for rpy in sorted(tl_dir.rglob("*.rpy")):
        try:
            lines = rpy.read_text(encoding="utf-8-sig").splitlines()
        except (OSError, UnicodeDecodeError):
            continue
        current_lang: str | None = None
        current_id: str | None = None
        pending_old: str | None = None
        for line in lines:
            stripped = line.strip()
            if not stripped:
                continue
            header = _TRANS_HEADER.match(line)
            if header and not line.startswith(" ") and not line.startswith("\t"):
                current_lang, current_id = header.group(1), header.group(2)
                continue
            if stripped.startswith("#"):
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
    return dialogues, strings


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
    dialog_map, string_map = parse_translation_templates(root / "tl" / language, language)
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

    for path in compiled:
        files_scanned += 1
        try:
            raw = path.read_bytes()
            slots = _read_slots(raw)
            slot = 2 if 2 in slots else 1
            bindata = _read_slot_bindata(raw, slot)
            if bindata is None:
                continue
            meta, nodes = pickle.loads(bindata)
        except Exception as exc:  # noqa: BLE001 - per-file isolation, reported in result
            errors.append(f"{path.name}: {type(exc).__name__}: {exc}")
            continue

        changed = [0, 0]

        def visit(node):
            cls = type(node).__name__
            if cls in ("TranslateSay", "Say"):
                ident = getattr(node, "identifier", None)
                if ident and ident in dialog_map:
                    new_text = dialog_map[ident]
                    if getattr(node, "what", None) != new_text:
                        node.what = new_text
                        changed[0] += 1
            elif cls == "Menu":
                items = getattr(node, "items", None) or []
                for item in items:
                    if isinstance(item, list) and len(item) >= 3:
                        caption = item[0]
                        if isinstance(caption, str) and caption in string_map:
                            new_text = string_map[caption]
                            if caption != new_text:
                                item[0] = new_text
                                changed[1] += 1
            elif cls == "TranslateString":
                if getattr(node, "language", None) == language:
                    old = getattr(node, "old", None)
                    if old in string_map and getattr(node, "new", None) != string_map[old]:
                        node.new = string_map[old]
                        changed[1] += 1

        _walk_nodes(nodes, visit)
        if changed[0] or changed[1]:
            try:
                new_bindata = pickle.dumps((meta, nodes), 5)
                path.write_bytes(_rebuild_rpyc(raw, slot, new_bindata))
                files_rewritten += 1
                dialogues_replaced += changed[0]
                strings_replaced += changed[1]
            except Exception as exc:  # noqa: BLE001
                errors.append(f"{path.name}: write: {type(exc).__name__}: {exc}")

    return json.dumps({
        "filesScanned": files_scanned,
        "filesRewritten": files_rewritten,
        "dialoguesReplaced": dialogues_replaced,
        "stringsReplaced": strings_replaced,
        "errors": errors,
    }, ensure_ascii=False)

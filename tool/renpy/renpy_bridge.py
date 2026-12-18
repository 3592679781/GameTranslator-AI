"""Offline bridge to the MIT-licensed rpycdec translation extractor."""

from __future__ import annotations

import json
import logging
from pathlib import Path


def extract_rpyc_translations(game_dir: str, language: str = "chinese") -> str:
    """Extract dialogue and menu/string templates from compiled Ren'Py scripts."""
    root = Path(game_dir).resolve()
    if not root.is_dir():
        raise ValueError("Ren'Py workspace does not exist")

    from rpycdec.translate import extract_translations

    game_root = root / "game" if (root / "game").is_dir() else root

    logger = logging.getLogger("rpycdec")
    previous_level = logger.level
    messages: list[str] = []

    class CaptureWarnings(logging.Handler):
        def emit(self, record: logging.LogRecord) -> None:
            if record.levelno >= logging.WARNING:
                messages.append(record.getMessage())

    handler = CaptureWarnings()
    logger.addHandler(handler)
    logger.setLevel(logging.INFO)
    try:
        stats = extract_translations(
            str(game_root), str(game_root), language,
            include_dialogues=True, include_strings=True,
            empty_translation=True, keep_stale=True,
        )
    finally:
        logger.removeHandler(handler)
        logger.setLevel(previous_level)

    result = {
        "filesProcessed": int(stats.get("files_processed", 0)),
        "dialoguesFound": int(stats.get("dialogues_found", 0)),
        "stringsFound": int(stats.get("strings_found", 0)),
        "dialoguesWritten": int(stats.get("dialogues_written", 0)),
        "stringsWritten": int(stats.get("strings_written", 0)),
        "translationDirectory": str(stats.get("tl_dir", game_root / "tl" / language)),
        "warnings": messages,
    }
    return json.dumps(result, ensure_ascii=False)



def inspect_rpa_archives(archive_paths: list[str]) -> str:
    """Inspect Ren'Py RPA-4.0 script metadata without reading member payloads."""
    script_suffixes = (".rpy", ".rpym", ".rpyc", ".rpymc")
    reports: list[dict] = []
    walk_rpa = None
    for raw_path in archive_paths:
        archive = Path(raw_path)
        report = {
            "path": str(archive),
            "format": None,
            "scriptCount": 0,
            "sealedCount": 0,
            "scriptNames": [],
        }
        try:
            if not archive.is_file():
                report["error"] = "archive does not exist"
                reports.append(report)
                continue
            with archive.open("rb") as stream:
                if stream.read(8) != b"RPA-4.0 ":
                    reports.append(report)
                    continue
                report["format"] = "RPA-4.0"
                if walk_rpa is None:
                    from rpycdec.rpa import walk_rpa as rpa_walker
                    walk_rpa = rpa_walker
                entries: list[dict] = []

                def collect(entry, _read) -> None:
                    if len(entries) >= 100000:
                        raise ValueError("RPA script entry count exceeds 100000")
                    entries.append({
                        "name": entry.name,
                        "size": int(entry.size),
                        "sealed": bool(entry.sealed),
                    })

                stream.seek(0)
                walk_rpa(stream, collect, suffixes=script_suffixes)
            report["scriptCount"] = len(entries)
            report["sealedCount"] = sum(1 for entry in entries if entry["sealed"])
            report["scriptNames"] = [entry["name"] for entry in entries[:100]]
            if len(entries) > 100:
                report["scriptNamesTruncated"] = True
        except Exception as error:
            report["error"] = f"{type(error).__name__}: {error}"
        reports.append(report)
    return json.dumps(reports, ensure_ascii=False)


def bake_translations(game_dir: str, language: str = "chinese") -> str:
    """Bake tl/<language> translations into the AST of existing .rpyc files.

    Returns a JSON stats string. The game directory's compiled scripts are
    modified in place; the source .rpy templates and other files are untouched.
    """
    try:
        from renpy_rpyc_compiler import compile_translated_rpyc

        return compile_translated_rpyc(game_dir, language)
    except Exception as error:
        return json.dumps({
            "filesScanned": 0,
            "filesRewritten": 0,
            "dialoguesReplaced": 0,
            "stringsReplaced": 0,
            "errors": [f"{type(error).__name__}: {error}"],
        }, ensure_ascii=False)

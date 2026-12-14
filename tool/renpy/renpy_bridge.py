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

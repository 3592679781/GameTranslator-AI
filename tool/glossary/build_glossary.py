#!/usr/bin/env python3
"""Validate the canonical game glossary CSV and generate its JSON/TXT companions."""
from __future__ import annotations

import argparse
import csv
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
GLOSSARY_DIR = ROOT / "assets" / "glossary"
CSV_PATH = GLOSSARY_DIR / "game-glossary.csv"
JSON_PATH = GLOSSARY_DIR / "game-glossary.json"
TXT_PATH = GLOSSARY_DIR / "game-glossary.txt"

PLACEHOLDER = re.compile(
    r"\\[A-Za-z]+(?:\[[^\]]*\])?|%(?:\d+\$)?[sdif]|<br\s*/?>|\{[^{}]*\}|\[(?:r|l|p)\]",
    re.IGNORECASE,
)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--write', action='store_true', help='write synchronized JSON and TXT files')
    parser.parse_args()
    with CSV_PATH.open("r", encoding="utf-8-sig", newline="") as stream:
        reader = csv.DictReader(stream)
        required = {"lang", "source", "target", "category", "note"}
        if not required.issubset(set(reader.fieldnames or [])):
            raise SystemExit("glossary CSV header must contain lang,source,target,category,note")
        rows = list(reader)

    if not rows:
        raise SystemExit("glossary CSV is empty")

    seen: set[tuple[str, str]] = set()
    normalized: list[dict[str, object]] = []
    text_lines: list[str] = []
    for line_number, row in enumerate(rows, start=2):
        lang = (row.get("lang") or "").strip()
        source = (row.get("source") or "").strip()
        target = (row.get("target") or "").strip()
        category = (row.get("category") or "").strip()
        note = row.get("note") or ""
        if not lang or not source or not target or not category:
            raise SystemExit(f"empty required field at CSV line {line_number}")
        key = (lang, source)
        if key in seen:
            raise SystemExit(f"duplicate lang+source key at CSV line {line_number}: {key}")
        seen.add(key)

        protect = lang == "protect" or category == "protect"
        if protect and source != target:
            raise SystemExit(f"protected term must remain unchanged at CSV line {line_number}: {source}")
        if PLACEHOLDER.findall(source) != PLACEHOLDER.findall(target):
            raise SystemExit(f"placeholder mismatch at CSV line {line_number}: {source}")

        normalized.append({
            "lang": lang,
            "source": source,
            "target": target,
            "category": category,
            "note": note,
            "protect": protect,
        })
        if not protect:
            text_lines.append(f"{source}={target}")

    JSON_PATH.write_text(json.dumps(normalized, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    TXT_PATH.write_text("\n".join(text_lines) + "\n", encoding="utf-8")
    print(f"Glossary OK: {len(normalized)} terms, {len(text_lines)} prompt terms, "
          f"{sum(1 for term in normalized if term['protect'])} protected tokens.")


if __name__ == "__main__":
    main()

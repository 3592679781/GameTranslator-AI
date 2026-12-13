# Extended engine adapter matrix

This document defines the implementation contract for the next engine-expansion milestone. Detection, extraction, and safe write-back are separate capabilities; a detected game must never be reported as fully translatable unless an adapter can actually extract entries.

## Engine families and planned handlers

| Engine | Detection evidence | First supported text path | Write-back policy | Known limits |
|---|---|---|---|---|
| RPG Maker XP | Game.ini, RGSS/RGSS2-era Data and Scripts layout, Game.exe | External UTF-8 text exports and supported loose script files | Backup + validated text replacement | Data/*.rxdata is Ruby Marshal binary; XP commonly uses RGSS1 and needs a Marshal decoder before database extraction |
| RPG Maker VX | Game.ini, RGSS2 marker, Data/*.rvdata | External UTF-8 text exports and supported loose script files | Backup + validated text replacement | .rvdata is Ruby Marshal binary; do not treat as plain text |
| RPG Maker VX Ace | Game.ini, RGSS3 marker, Data/*.rvdata2 | External UTF-8 text exports and supported loose script files | Backup + validated text replacement | .rvdata2 is Ruby Marshal binary; encrypted/compressed game archives need a separate path |
| Godot | project.godot, .godot/project binary metadata, common scene/resource files | UTF-8 translation CSV and gettext PO; then selected .tscn/.tres text resources | CSV/PO structured rewrite first; scene/resource edits only with token-preserving parser | .translation/.mo compiled resources and PCK archives are not plain text |
| Visionaire Studio | Exported .po/.csv plus documented project markers where present | Official PO/CSV text export/import workflow | Preserve msgid/IDs and update msgstr or selected CSV locale column | Compiled game data is not to be rewritten by guessing its binary structure |
| TyranoScript | data/scenario and .ks scripts, Tyrano project markers | Scenario dialogue with tags preserved as protected tokens | Replace only extracted text spans; preserve tags/macros/comments | Embedded JS, expressions, macros and encrypted/packed projects need separate handling |
| Kirikiri/KAG | startup.tjs, .ks scenario files, KAG tags | KAG dialogue text while preserving [tag] and @tag commands | Replace only text spans; preserve tags and line endings | XP3 archives and encrypted scripts need separate handling |
| SakiEngine / SakiEngine2 | Project folders with .sks scripts; SakiEngine2 also documents .rpy compatibility | SKS dialogue, narration, labels and menu choices; Ren'Py-compatible .rpy where present | Token/locator-based script-span replacement; preserve directives, language fragments and indentation | Must parse SKS grammar and inline language fragments; SakiPack archives and compiled/prebuilt assets need separate handling |\n| WOLF RPG Editor | `Data/BasicData/Game.dat` or related BasicData markers; `.wolf` archives are recorded without copying the archive | First-stage support: loose UTF-8 `.txt` resources under `Data/`; native `.dat/.project/.mps` candidates are imported only for diagnostics | Exact line locator, stale-source check, CRLF/LF and UTF-8 BOM preservation, per-file backup; refuses unsupported binary/archive write-back | Native `.dat` / `.mps` command structures, Shift-JIS/CP932 text and `.wolf` archive contents are not yet parsed or rewritten; see `WOLFRPG_FORMAT_RESEARCH.md` |

## Adapter rules

1. Each adapter implements EngineAdapter and owns its own detection, extraction, locator validation, and write-back.
2. A locator must identify a stable file and exact text span/record. Before write-back, re-parse and verify the original source at that locator.
3. Back up every changed source file before replacing it. Write to a temporary file, validate the result, then atomically replace where the platform permits.
4. Preserve UTF-8 BOM state, original line endings, comments, whitespace, script tags, escape sequences, placeholders, and unknown fields.
5. If the game is detected but its text format is unsupported, return an actionable detected-but-unavailable status rather than an empty successful result.
6. Never unpack, decrypt, patch, or rewrite proprietary binary formats based only on filename or engine detection.
7. Import scanning must include candidate extensions without indiscriminately copying large assets, archives, executables, or save data.

## Implementation sequence

- E1: engine registry and accurate project signatures; separate detected/partially supported/fully supported UI states.
- E2: Godot CSV + PO and Visionaire PO + CSV adapters with round-trip tests.
- E3: TyranoScript + Kirikiri/KAG token-preserving scenario adapters with fixture-based tests.
- E4: RPG Maker XP/VX/VX Ace Marshal reader/writer research and a tested binary-safe implementation; otherwise support export/import sidecar workflows only.
- E5: SakiEngine format identification from user-provided sample fixtures; do not claim support before a parser and round-trip tests exist.
- E6: Android SAF large-project scan progress, cancellation, bounded memory use, backup/rollback tests, and real-device validation.\n- E7: WOLF RPG binary parser: start with `CommonEvent.dat` and database records using a reviewed parser/format reference, then `.mps` map events; add version fixtures and round-trip tests before enabling native write-back. `.wolf` decryption/archive support remains separate.

## Acceptance tests

Every format adapter must include fixtures covering dialogue, multiline strings, escaped quotes, embedded engine tags, non-ASCII text, duplicate strings, comments, CRLF/LF line endings, malformed input, changed-source locator rejection, backup creation, and extract -> apply -> re-extract round trips.
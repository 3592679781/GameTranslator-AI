# Delivery roadmap

| Area | Implemented in repository | Remaining acceptance |
|---|---|---|
| M1 Foundation | Flutter shell, unified models, LLM client, placeholder guard, SQLite schema and GitHub Actions | Device installation and API-provider compatibility |
| M2 Android storage | SAF directory picker, persisted grants, selective import, app-private workspace, backup-before-writeback | Test real game folders on Android, including scoped-storage edge cases |
| M3 Translation engine | Secure API settings, batch translation, placeholder protection, retry/backoff, batch persistence and continue-from-saved-results | Android foreground-service continuity and long-running task verification |
| M4 RPG Maker MV/MZ | JSON extraction for maps/events, database/system files, MapInfos, Tilesets and Animations; dialogue, scrolling text, choices and selected actor text; guarded locator-based write-back | Representative MV/MZ game tests; XP/VX/VX Ace RGSS Marshal support |
| M5 Ren'Py | `.rpy` official old/new pair parsing, skips Python translation blocks, single/triple quotes, escaped and multiline strings, stale-source checks, all-file staging, CRLF/LF and trailing-newline preservation | RPA archive workflow, compiled `.rpyc` support and in-game validation |
| M6 Unity XUnity | Translation-cache import, escaped key/value parsing, guarded replacement and standalone language-folder export; Unity marker detection | Substitution/preprocessor workflows, native Unity asset formats and in-game AutoTranslator validation |
| E1 Godot / Visionaire | CSV and PO extraction/write-back, multiline PO strings, staged validation and newline preservation | Godot scene/resource and compiled catalog support; real-project tests |
| E2 TyranoScript / Kirikiri KAG | Token-preserving script extraction/write-back and duplicate-locator checks | Broader tag/plugin dialect fixtures and real-game tests |
| E3 SakiEngine | SKS quoted-string extraction/write-back, same-line right-to-left replacements and stale-source checks | More engine-version fixtures and real-game tests |
| E4 WOLF RPG | Loose UTF-8 TXT; legacy uncompressed UTF-8 CommonEvent command-101 extraction/write-back; WOLF 3.5+ LZ4 CommonEvent extraction-only; bounded route parsing | Compressed write-back, CP932, MPS, archive handling, real-game fixtures and adapter integration |
| E5 WOLF database research | Separate draft PR adds bounded read-only modern UTF-8 `.project` metadata and legacy uncompressed UTF-8 paired `.dat` readers | Connect parsers to extraction only after real fixtures and field-type validation; later design safe write-back |
| E6 Unity Localization | Not implemented | Tables, shared tables and localized asset workflows |
| E7 RPG Maker legacy | Not implemented | XP/VX/VX Ace Marshal reader/writer or a safe sidecar workflow |
| M7 Polish | Persistent glossary, manual proofreading, import/export, cooperative pause/resume/cancel, foreground notification/progress and task history | Release signing/versioning and full device QA |

No milestone may write to a game directory without creating a backup first. Synthetic fixtures validate code paths, not universal game compatibility. A passing cloud build is not a substitute for testing actual games on Android.

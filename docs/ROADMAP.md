# Delivery roadmap

| Milestone | Implemented in repository | Remaining acceptance |
|---|---|---|
| M1 Foundation | Flutter shell, unified models, LLM client, placeholder guard, SQLite schema and GitHub Actions | Device installation and API-provider compatibility |
| M2 Android storage | SAF directory picker, persisted grants, selective import, app-private workspace, backup-before-writeback | Test real game folders on Android, including scoped-storage edge cases |
| M3 Translation engine | Secure API settings, batch translation, placeholder protection, retry/backoff, batch persistence and continue-from-saved-results | Android foreground-service continuity and long-running task verification |
| M4 RPG Maker | MV/MZ JSON extraction expanded to maps, database/system files, MapInfos, Tilesets and Animations; event dialogue/scroll text, choices and actor text; locator-based writeback | Test representative MV/MZ games; add XP/VX/VX Ace RGSS Marshal support or safe sidecar workflow |
| M5 Ren'Py | Official old/new pair parsing, escaped strings, trailing comments and guarded line-based replacement | Triple-quoted/block parsing, RPA archive workflow and in-game validation |
| M6 XUnity | Translation cache import, escaped key/value parsing, safe line replacement and standalone language-folder export | Substitution/preprocessor workflows and in-game AutoTranslator validation |
| M7 Polish | Persistent glossary CRUD, glossary injection, manual proofreading, JSON/CSV clipboard import/export, cooperative pause/resume/cancel, Android foreground-service notification with progress updates | Release signing/versioning and full device QA |\n| E1-E7 Engine expansion | Godot/Visionaire CSV+PO; TyranoScript/Kirikiri KAG token-preserving scripts; SakiEngine SKS first adapter; WOLF RPG detection and loose UTF-8 TXT extraction/write-back; legacy uncompressed CommonEvent.dat command-101 extraction and safe write-back for UTF-8 v2/v3.3-era files, with bounded movement-route skipping, backup and re-parse verification; native-file inventory and .wolf detection | RPG Maker XP/VX/VX Ace Marshal reader/writer; WOLF v3.5+ LZ4/new route-extension support, Shift-JIS/CP932 decoding, real-game CommonEvent fixtures, database/MPS parsing and .wolf archive workflow, database/`.mps` parsing and safe `.wolf` archive unpack/rebuild workflow; Unity Localization table support; adapter round-trip tests and Android SAF device QA |

No milestone may write to a game directory without creating a backup first. A passing cloud build is not a substitute for testing against actual games on Android.

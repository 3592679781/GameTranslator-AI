# Milestone delivery status — 2026-12-13

## M1 — Foundation
Flutter application shell, unified translation model, LLM client, placeholder guard, SQLite schema and GitHub Actions pipeline are committed.

## M2 — Android storage
SAF directory-tree import, persisted URI grants, app-private workspace and backup-first write-back are committed. Project import reports scanning, file-copy/read and engine-detection stages, with a determinate file counter during the copy stage. Device-level URI permission persistence and real game-folder tests remain.

## M3 — Translation workflow
API settings, batch translation, placeholder protection, retry/backoff, batch persistence and continue-from-saved-results are committed. Pause/resume/cancel works cooperatively between batches; completed batches are saved before the next checkpoint.

## M4 — RPG Maker MV/MZ
Extraction covers map/event JSON, database/system JSON, MapInfos, Tilesets and Animations; event commands include dialogue (401), scrolling text (405), choices (102), and actor name/nickname/profile commands (320/324/325). Write-back validates locators, creates a one-time backup, writes a temporary JSON file and validates it before atomic replacement. Representative MV/MZ games and plugin-specific schemas still require device testing.

## M5 — Ren'Py
Official old/new translation string pairs support single-quoted and triple-quoted strings, escaped characters, trailing comments and multiline text. Write-back revalidates the new-string locator, preserves trailing comments, creates a one-time backup and uses a temporary file before replacement. This does not yet parse arbitrary dialogue ASTs or RPA archives.

## M6 — XUnity.AutoTranslator
Imports translation cache text files, handles escaped equals in keys and values, validates line locators, preserves keys during replacement, and exports a standalone language-folder text file. Substitution/preprocessor semantics are intentionally excluded from ordinary cache import.

## M7 — Polish
Persistent glossary add/edit/delete, glossary injection into AI requests, manual proofreading, clipboard-based JSON/CSV import/export, cooperative pause/resume/stop, and Android foreground-service notification/progress updates, built-in language presets, automatic source-language detection, custom language entry, project import progress reporting, persistent translation task history, free-model presets, and categorized built-in game terminology are committed. The glossary seeds common game, visual novel, RPG Maker, engine, and 18+ adult-game terms on first open; terms remain editable and category-aware on import/export. Task events include start, saved batches, pause/resume, stop, success and failure; if the app is force-stopped before a terminal event is stored, the last non-terminal event is used to warn that the task may have been interrupted. Previously saved batches remain available for continue-from-saved-results. The foreground service keeps the Android process in foreground while the translation loop runs in the UI isolate; completed batches remain persisted in SQLite. Force-stopping the app still terminates work, and Android may impose foreground-service time limits.

## Verification and release
Earlier M4-M6 commits passed Flutter analysis, unit tests, release APK build and artifact upload. The combined UI and task-history changes require the latest GitHub Actions run to pass Flutter analysis, unit tests, release APK build and artifact upload before the updated APK is considered deliverable. The release APK is not considered delivered until the latest commit's artifact is uploaded.

The app version has been bumped to 0.2.0+2. Full real-device QA is still required for SAF, RPG Maker MV/MZ, Ren'Py and XUnity import/write-back, notification permission, screen-off operation, battery optimization behavior, and restore from backups.


Latest update: project removal now clears the selected app workspace, extracted entries, and task logs while preserving the original game directory. Translation provider choices now include Google Cloud Translation Basic (first 500k chars/month free) and Microsoft Translator Azure F0 (2M chars/month free), in addition to AI model providers. These machine-translation providers do not consume the custom glossary/context prompt; AI providers remain the glossary-aware option. Credentials are user-supplied and stored via secure storage.


Unity detection update: the project importer recognizes `UnityCrashHandler64.exe` as a Unity-game marker. This does not treat the crash handler as the Unity runtime or imply that Unity asset bundles are parsed. Text extraction and write-back remain supported through XUnity.AutoTranslator cache files under BepInEx/Translation. Failed recognition now displays a stopped failure progress state and allows a fresh folder selection.


Unity compatibility increment: XUnity text cache discovery supports `BepInEx/Translation`, `BepInEx/config/Translation`, `AutoTranslator/Translation`, and root `Translation` layouts. Unity identification accepts `UnityCrashHandler64.exe`, `UnityPlayer.dll`, or `GameAssembly.dll` markers. The app explicitly reports when a Unity game is identified but no XUnity cache is present; native AssetBundle/Mono/IL2CPP resource parsing remains a future milestone, not a claimed current feature.

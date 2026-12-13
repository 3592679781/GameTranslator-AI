# GameTranslator AI

Android-first local game translation app built with Flutter. It extracts game text, sends batches to configurable translation providers, protects placeholders and writes translations back with source checks and backups.

## Supported game engines

The table describes the implementation on the current development branch. “Supported” means the listed file types and workflows only; it does not mean every game made with that engine has been tested.

| Engine / format | Current coverage | Important limits |
|---|---|---|
| **RPG Maker MV / MZ** | JSON maps, events, database/system data, MapInfos, Tilesets and Animations; dialogue, scrolling text, choices and selected actor text; guarded JSON write-back | Plugin-specific data schemas need testing. Encrypted/packed projects are not covered. |
| **Ren'Py** | `.rpy` translation files using official `old` / `new` pairs; single- and triple-quoted strings, escapes and multiline text; guarded replacement of the translated `new` text | Not an arbitrary Python/Ren'Py AST parser. `.rpa` archives and compiled `.rpyc` files are not supported. |
| **Unity + XUnity.AutoTranslator** | Imports and updates XUnity text cache files in common Translation folder layouts; recognizes Unity markers such as `UnityPlayer.dll`, `GameAssembly.dll` and `UnityCrashHandler64.exe` | Unity marker detection is not native asset parsing. A text cache is required. Mono/IL2CPP assemblies, AssetBundles and serialized assets are not parsed. |
| **Godot / Visionaire** | CSV and PO localization extraction and guarded write-back; multiline PO strings and newline preservation | Godot `.tscn` / `.tres` scenes and compiled `.translation` / `.mo` catalogs are not covered. |
| **TyranoScript / Kirikiri (KAG)** | Token-preserving script dialogue extraction and write-back with duplicate-locator and staging checks | Not every custom tag/plugin dialect has been validated against real games. |
| **SakiEngine** | `.sks` quoted-string extraction and guarded write-back, including multiple strings on one line | Engine-version variants and real-game fixtures still need validation. |
| **WOLF RPG Editor** | Loose UTF-8 `.txt`; legacy uncompressed UTF-8 `CommonEvent.dat` command-101 extraction and guarded write-back; WOLF 3.5+ LZ4 CommonEvent extraction is read-only | No compressed write-back, CP932/Shift-JIS, `.mps` maps or `.wolf` archive editing. A separate draft PR contains bounded read-only database `.project` / legacy `.dat` parsers; these are not yet connected to app extraction. |

### Compatibility status

- **Implemented adapters:** RPG Maker MV/MZ, Ren'Py, XUnity text cache, Godot/Visionaire CSV+PO, TyranoScript/Kirikiri KAG, SakiEngine SKS and the limited WOLF workflows above.
- **Not a compatibility claim:** Synthetic unit tests verify parser behavior and safety invariants, but do not prove compatibility with every title, engine version, modded project or Android storage layout.
- **Write-back safety:** Supported adapters validate saved source text/locators and create backups before replacing files. Files the adapter does not understand should be treated as unsupported; the app must not guess-decode binary resources.

## Project status

This repository contains the M1 foundation and partial M2–M7 implementation, plus engine-expansion adapters. It includes a shared engine adapter contract, extract/apply workflows, configurable batch translation, placeholder protection, Drift persistence, Android SAF project import/write-back, secure API settings, glossary support and a GitHub Actions Android APK workflow.

The latest development branch is still under CI validation. A successful Analyze/Test run is not the same as a completed APK build, and a cloud APK build is not the same as real-device or real-game QA. See [Milestone status](docs/MILESTONE_STATUS.md), [Roadmap](docs/ROADMAP.md) and [Android storage notes](docs/ANDROID_STORAGE.md).

## Build APK

Push to `main` or run **Actions → Android APK → Run workflow**. The workflow creates the Android host project, resolves dependencies, runs analysis/tests, builds a release APK and uploads it as an artifact. Download the APK from the successful workflow run's Artifacts section.

## Safety

The app uses source checks, temporary files and backups for supported write-back paths. Android may restrict SAF access to `Android/data` and `Android/obb`. Unsupported binary formats and packed archives must not be edited.


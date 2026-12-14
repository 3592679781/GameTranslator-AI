# GameTranslator AI

Android-first local AI game translation app built with Flutter. The app extracts game text, translates it in batches, protects placeholders and writes translations back with source checks and backups.

## Game engine compatibility

The following matrix summarizes the current implementation work, including the open development pull requests. **Not every item below has been merged into `main` yet.** See the PR links and limitations before treating an engine as production-ready.

| Engine | Implemented file types / features | Current limitations |
|---|---|---|
| **RPG Maker MV / MZ** | JSON maps/events, database/system data, MapInfos, Tilesets, Animations; dialogue, scrolling text, choices and selected actor text; guarded JSON write-back | Plugin-specific schemas need real-game tests. Encrypted/packed projects are not covered. |
| **Ren'Py** | `.rpy` generated `old` / `new` translation pairs; single/triple quotes, escaped and multiline strings; stale-source checks and safe write-back | Not a full Python/Ren'Py AST parser. `.rpa` archives and compiled `.rpyc` files are unsupported. |
| **Unity + XUnity.AutoTranslator** | Imports and updates XUnity text cache files in common Translation folder layouts; recognizes Unity game markers | Unity marker detection is not asset parsing. XUnity text cache is required; Mono/IL2CPP assemblies, AssetBundles and serialized assets are not parsed. |
| **Godot / Visionaire** | CSV and PO localization extraction/write-back; multiline PO strings and staged validation | Godot `.tscn` / `.tres` scenes and compiled `.translation` / `.mo` catalogs are unsupported. |
| **TyranoScript / Kirikiri (KAG)** | Token-preserving script dialogue extraction and write-back | Custom tag/plugin dialects still need broader real-game validation. |
| **SakiEngine** | `.sks` quoted-string extraction and guarded write-back, including multiple strings on one line | Engine-version variants and real-game fixtures still need validation. |
| **WOLF RPG Editor** | Loose UTF-8 `.txt`; legacy uncompressed UTF-8 `CommonEvent.dat` command-101 extraction/write-back; WOLF 3.5+ LZ4 CommonEvent extraction-only | No compressed write-back, CP932/Shift-JIS, `.mps` maps or `.wolf` archive editing. Bounded read-only database `.project` / legacy `.dat` parsers are in a separate draft PR and are not yet connected to extraction. |

### Development pull requests

- [PR #2 — Engine adapters and write-back safety](https://github.com/3592679781/GameTranslator-AI/pull/2)
- [PR #1 — WOLF RPG database format readers](https://github.com/3592679781/GameTranslator-AI/pull/1)

### Compatibility notes

- “Supported” refers only to the listed file formats and workflows, not every game made with that engine.
- Synthetic unit tests verify parser behavior and safety invariants; they do not prove compatibility with every title, engine version, modded project or Android storage layout.
- Unsupported binary formats and packed archives must not be guessed as text or modified.
- Supported write-back paths validate source snapshots, stage output and create backups before replacing files.

## Project status

The project includes a Flutter Android app foundation, shared engine adapter contract, batch translation providers, placeholder protection, Drift persistence, Android SAF import/write-back, secure API settings, glossary support and GitHub Actions APK builds. OpenAI-compatible providers can expose a remote model picker through `GET /models`; use the returned model `id` for requests (the display `name` is not necessarily a valid API model parameter). A DeepSeek preset uses `https://api.deepseek.com` with `deepseek-flash` by default.

See [Milestone status](docs/MILESTONE_STATUS.md), [Roadmap](docs/ROADMAP.md) and [Android storage notes](docs/ANDROID_STORAGE.md). A successful cloud build is not a substitute for real-device and real-game QA.

## Build APK

Push to `main` or run **Actions → Android APK → Run workflow**. The workflow generates the Android host project, resolves dependencies, runs analysis/tests, builds a release APK and uploads it as an artifact. Download the APK from a successful workflow run's Artifacts section.

## Safety

The app uses source checks, temporary files and backups for supported write-back paths. Android may restrict SAF access to `Android/data` and `Android/obb`.


### 多套翻译接口配置

设置页支持保存多套命名配置（例如“Gemini 免费”“自建中转”），可随时切换、更新或删除。每套配置独立保存服务商、Base URL、模型 ID、区域和 API Key；密钥与配置数据一并存放在 Android Keystore 保护的安全存储中。首次升级会把旧版单套接口设置自动迁移为“默认配置”，不会要求重新输入原有 API Key。

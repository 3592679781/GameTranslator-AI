# GameTranslator AI

Android-first local AI game translation app built with Flutter. The app extracts game text, translates it in batches, protects placeholders and writes translations back with source checks and backups.

## Game engine compatibility

The following matrix summarizes the current implementation work, including the open development pull requests. **Not every item below has been merged into `main` yet.** See the PR links and limitations before treating an engine as production-ready.

| Engine | Implemented file types / features | Current limitations |
|---|---|---|
| **RPG Maker（MV / MZ）** | JSON maps/events, database/system data, MapInfos, Tilesets, Animations; dialogue, scrolling text, choices and selected actor text; guarded JSON write-back | Plugin-specific schemas need real-game tests. Encrypted/packed projects are not covered. |
| **Ren’Py（视觉小说引擎）** | `.rpy` generated `old` / `new` translation pairs; single/triple quotes, escaped and multiline strings; stale-source checks and safe write-back; Android APK read-only ZIP central-directory inspection for `assets/game/` and `assets/x-game/`, inventorying `.rpy` / `.rpyc` / `.rpa` | APK workflow now also extracts `.rpy`, `.rpyc`, and `.rpa` entries from common `assets/game/` / `assets/x-game/` roots into an app-private workspace, with ZIP CRC checks, path traversal rejection, compression-ratio checks, and 128 MB per-file / 512 MB total expansion limits. The extracted `.rpyc` files are not decompiled, `.rpa` RPA-2.0 / RPA-3.0 archives are parsed with a restricted non-executing Pickle reader; `.rpy` / `.rpyc` entries are extracted into per-archive folders and the Ren'Py adapter scans nested `tl/` directories. The extracted APK workspace can be opened as a Ren'Py translation project and its `.rpy` translation pairs can enter the existing translation workflow. Direct APK write-back is blocked until rebuild/signing is implemented. RPA-1.0, RPA-3.2/4.0, Pickle protocols above 5, and `.rpyc` decompilation remain unsupported. APK rebuilding, signing and installation are not implemented. Not a full Python/Ren'Py AST parser. |
| **Unity（XUnity 翻译缓存）** | Imports and updates XUnity text cache files in common Translation folder layouts; recognizes Unity game markers | Unity marker detection is not asset parsing. XUnity text cache is required; Mono/IL2CPP assemblies, AssetBundles and serialized assets are not parsed. |
| **Godot / Visionaire Studio** | CSV and PO localization extraction/write-back; multiline PO strings and staged validation | Godot `.tscn` / `.tres` scenes and compiled `.translation` / `.mo` catalogs are unsupported. |
| **TyranoScript / Kirikiri（KAG）** | Token-preserving script dialogue extraction and write-back | Custom tag/plugin dialects still need broader real-game validation. |
| **SakiEngine（SKS）** | `.sks` quoted-string extraction and guarded write-back, including multiple strings on one line | Engine-version variants and real-game fixtures still need validation. |
| **WOLF RPG Editor** | Loose UTF-8 and Shift-JIS/CP932 `.txt`; legacy uncompressed and WOLF 3.5+ LZ4 `CommonEvent.dat` command-101 extraction/write-back; paired database `.project` + legacy uncompressed `.dat` text-field extraction (read-only, UTF-8 or Shift-JIS) | **Blocked — needs real samples:** database write-back, compressed database files, `.mps` map events and `.wolf` archive editing. See `docs/WOLFRPG_FORMAT_RESEARCH.md` and `docs/WOLF_SAMPLE_COLLECTION.md` for the exact unblock criteria and sample checklist. The parsers are bounded and fail closed on unknown layouts. |

### Development pull requests

- [PR #2 — Engine adapters and write-back safety](https://github.com/3592679781/GameTranslator-AI/pull/2)
- [PR #1 — WOLF RPG database format readers](https://github.com/3592679781/GameTranslator-AI/pull/1) (parser implementation has been brought into `main`; the draft PR remains open for review/history)

### Compatibility notes

- “Supported” refers only to the listed file formats and workflows, not every game made with that engine.
- Synthetic unit tests verify parser behavior and safety invariants; they do not prove compatibility with every title, engine version, modded project or Android storage layout.
- Unsupported binary formats and packed archives must not be guessed as text or modified.
- Supported write-back paths validate source snapshots, stage output and create backups before replacing files.

## Project status

The project includes a Flutter Android app foundation, shared engine adapter contract, batch translation providers, placeholder protection, Drift persistence, Android SAF import/write-back, secure API settings, glossary support and GitHub Actions APK builds. OpenAI-compatible providers can expose a remote model picker through `GET /models`; use the returned model `id` for requests (the display `name` is not necessarily a valid API model parameter). A DeepSeek preset uses `https://api.deepseek.com` with `deepseek-flash` by default.

See [Milestone status](docs/MILESTONE_STATUS.md), [Roadmap](docs/ROADMAP.md) and [Android storage notes](docs/ANDROID_STORAGE.md). A successful cloud build is not a substitute for real-device and real-game QA.

## Build APK

Before the first signed release, add these four repository Actions secrets under **Settings → Secrets and variables → Actions**:

- `ANDROID_KEYSTORE_BASE64`: Base64-encoded contents of your private release keystore (`.jks`).
- `ANDROID_KEYSTORE_PASSWORD`: keystore password.
- `ANDROID_KEY_ALIAS`: key alias.
- `ANDROID_KEY_PASSWORD`: key password.

Keep the keystore and passwords private; never commit them to the repository. Back up the keystore securely: future APK updates must use the same signing key. Push to `main` or run **Actions → Android APK → Run workflow**. The workflow generates the Android host project, resolves dependencies, runs analysis/tests, builds a release APK, signs it with the configured key, and runs `apksigner verify`. A missing secret, signing error, or verification failure fails the workflow. Pull requests do not receive repository secrets and therefore upload an explicitly labelled unsigned validation APK only. Download the **GameTranslator-AI-Android-APK-Signed** artifact from a successful main-branch or manual workflow run.

## Safety

The app uses source checks, temporary files and backups for supported write-back paths. Android may restrict SAF access to `Android/data` and `Android/obb`.



### 免费翻译接口

快速配置覆盖 Google Gemini API、OpenRouter、Groq、SambaNova Cloud，以及 Google Cloud Translation 和 Microsoft Translator 的免费额度方案。Groq 与 SambaNova 使用 OpenAI 兼容接口，可直接拉取模型列表；OpenRouter 的 `:free` 模型会标记为免费路由。模型列表中的免费提示只用于筛选参考，不代表账号必然有剩余额度，也不承诺永久免费。

SambaNova Free Tier 官方标注为每分钟 20 次、每日 20 次、每日 200,000 tokens，且模型为预览用途；Groq 的实际免费限制以账号 Limits 页面为准。DeepSeek API 属于按量计费，不会标成免费。Cloudflare Workers AI 等非标准 OpenAI 接口暂不放入一键预设，待独立请求适配器完成后再加入。

### 多套翻译接口配置

设置页支持保存多套命名配置（例如“Gemini 免费”“自建中转”），可随时切换、更新或删除。每套配置独立保存服务商、Base URL、模型 ID、区域和 API Key；密钥与配置数据一并存放在 Android Keystore 保护的安全存储中。首次升级会把旧版单套接口设置自动迁移为“默认配置”，不会要求重新输入原有 API Key。

## Ren'Py Android APK inspection

The Projects page includes a separate **Ren'Py Android APK** picker. It uses Android SAF to select an APK and scans only the ZIP central directory; it does not inflate or alter APK entries. The first pass reports common `assets/game/` and `assets/x-game/` layouts and counts `.rpy`, `.rpyc`, and `.rpa` files. ZIP64 and split archives are explicitly rejected. After APK extraction, the Projects page can unpack RPA-2.0 / RPA-3.0 archives and extract `.rpy` / `.rpyc` entries. The index parser accepts a restricted set of Pickle data opcodes and never executes pickle globals or reducers. The normal Ren'Py adapter now searches nested `tl/` folders created by archive extraction. RPA-1.0, RPA-3.2/4.0, Pickle protocols above 5, `.rpyc` decompilation, APK translation write-back, APK rebuild/signing, and installation remain future work. Keep the original APK and game saves before any future rebuild workflow.

# GameTranslator AI

Android-first local AI game translation app built with Flutter. It targets RPG Maker MV/MZ, Ren'Py and Unity XUnity.AutoTranslator.

## Current source status

This repository contains the M1 foundation and partial M2/M3 implementation. It includes a shared engine adapter contract, first-pass extract/apply adapters, OpenAI-compatible batch translation, placeholder protection, Drift persistence, Android SAF project import/write-back, secure API settings, and a GitHub Actions Android APK workflow.

**Important:** the source has not yet been verified with Flutter analyze/test or a real Android build/device. Engine adapters are first-pass and have documented limitations. See `docs/MILESTONE_STATUS.md` and `docs/ROADMAP.md`.

## Build APK

Push to `main` or run **Actions → Android APK → Run workflow**. The workflow creates the Android host project, resolves dependencies, runs analysis/tests, builds a release APK, and uploads it as an artifact.

## Safety

Before writing translated text back to a game folder, the app creates backups. Android may restrict SAF access to `Android/data` and `Android/obb`.

See `docs/ANDROID_STORAGE.md` for storage behavior and `README` engine coverage notes in the project documentation.
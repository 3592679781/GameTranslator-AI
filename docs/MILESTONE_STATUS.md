# Milestone delivery status — 2026-12-13

## M1 — Foundation
Committed Flutter application structure, shared translation model, LLM client, placeholder guard, SQLite schema and CI workflow.

## M2 — Android storage
Committed SAF directory-tree import, persisted URI grants, selective copy into app-private storage, and backup-first write-back. Real-device verification remains outstanding.

## M3 — Translation workflow
Committed secure API settings, connection test, batch translation, placeholder protection, retry/backoff and batch persistence. A cooperative pause/resume/cancel controller is now available between batches. Foreground-service continuity remains outstanding.

## M4 — RPG Maker
Expanded supported JSON files to include MapInfos, Tilesets and Animations in addition to maps, common events, troops, actors, classes, items, weapons, armors, skills, states, enemies and System. Event extraction covers 401 dialogue, 405 scrolling text, 102 choices and actor name/nickname/profile commands. Locator-based write-back remains backup-first. Cloud analysis and tests passed on commit 2ab34d8215635b7acb1c5af8c13441abed2ad977; additional later commits are being verified.

## M5 — Ren'Py
Improved official old/new translation-pair parsing, trailing-comment tolerance, block-boundary reset and guarded replacement when the target line has changed. Triple-quoted strings and RPA archives are not yet implemented.

## M6 — XUnity
Added escaped equals handling, validation of line locators, cache import and standalone translation export to BepInEx/Translation/<language>/Text. Substitution and preprocessor file semantics remain future work.

## M7 — Polish
Added persistent glossary CRUD, automatic glossary injection into translation prompts, manual translation proofreading with persistence, and cooperative pause/resume controls. Background foreground-service operation, CSV/JSON glossary import/export, task logs, release signing and full device QA remain.

## Verification
The M4-M6 commit above passed Flutter analysis and unit tests in GitHub Actions; its release APK build was still running at the time of this update. A later M7 build is queued for verification. The previously delivered APK is an earlier baseline and does not contain these later milestone changes until a new artifact is successfully built and uploaded.

Real-device testing is still required for RPG Maker MV/MZ, Ren'Py and XUnity game compatibility, SAF permission persistence, write-back/restore, long-running translation and Android background restrictions.

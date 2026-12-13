# Delivery roadmap

| Milestone | Deliverable | Acceptance |
|---|---|---|
| M1 Foundation | Flutter shell, unified models, first-pass adapters, LLM client, placeholder guard, SQLite schema, CI | Source project and CI workflow are present; unit tests cover token protection |
| M2 Android storage | SAF directory picker, persistent grants, selective import, app-private workspace, two-phase backup-before-writeback | Real-device test required, especially game folders and Android/data restrictions |
| M3 Translation engine | Secure settings, API test, batch orchestration, placeholder guard, retry/backoff, Drift persistence | Foreground service, pause/resume, glossary persistence and real API test remain |
| M4 RPG Maker | Robust MV/MZ extraction and locator-based writeback, backup/restore, 401 line grouping | Test at least one MV and one MZ game |
| M5 Ren'Py | Official tl import/export and safer parser; later RPA support | Game switches to generated language and displays translated strings |
| M6 XUnity | Cache import, substitutions support, export and directory detection | XUnity game loads exported translations |
| M7 Polish | Editor, filters, CSV/JSON glossary, logs, localization, release hardening | Full acceptance checklist passes |

No milestone may write to a game directory without creating a backup first.

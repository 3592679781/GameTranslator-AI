# Dependency review (checked 2026-12-13)

- `flutter_riverpod`: 3.5.0; current package listing shows active maintenance and broad Flutter platform support.
- `drift`: 2.35.4 selected (2.36.0 was published two days before this check); stable current 2.x line.
- `dio`: 5.x compatible OpenAI-style HTTP client line.
- `saf`: 2.1.2; current changelog includes persistent directory grants, recursive walk, read/write, rename/copy and Android SAF implementation.
- `flutter_secure_storage`: 11.2.0; current release uses RSA-OAEP + AES-GCM on Android. Version 11 raised Android minSdk to 24, so the cloud build explicitly sets minSdk 24.
- `shadcn_ui`: 0.61.2; active Flutter port, Android supported, requires Dart 3.11+, project minimum set to Dart 3.12.
- `flutter_foreground_task`: 11.0.3; current release supports Android, requires Flutter 3.44 / Dart 3.12 and Android minSdk 21.
- `sqlite3_flutter_libs` is intentionally omitted: Drift 2.32+ uses sqlite3 3.x build hooks and documents that no extra Flutter SQLite library package is required.

Package versions and SDK requirements can change. GitHub Actions uses Flutter stable so dependency resolution/build output is the final compatibility check.

# Android storage implementation

The project uses `saf` 2.1.2, an actively maintained Android SAF plugin. Its current API provides `pickDirectory()` with persistable permission, `persistedPermissions()`, `walk()`, `readFileBytes()`, `child()`, `mkdirp()` and `writeFileBytes()`.

## Current workflow

1. User selects the game root using Android's `ACTION_OPEN_DOCUMENT_TREE` flow.
2. SAF persists the granted URI permission.
3. The app walks the selected tree and copies only likely engine text/data files into its private application documents directory. It does not copy game assets wholesale.
4. Engine adapters run against the local workspace, so the existing parser code does not mistake a `content://` URI for a filesystem path.
5. On explicit write-back, the adapter updates the private workspace. The app resolves the matching SAF document, reads its original bytes, writes timestamped `.bak` copies for every changed file, and only then replaces the original documents.
6. The project root URI and local workspace metadata are saved in SharedPreferences; the SAF grant itself is retained by Android.

## Important Android restriction

Android's Storage Access Framework may prevent selecting or granting access to `Android/data` and `Android/obb`. Behavior also varies by Android version, file provider and OEM. This cannot be solved by an ordinary Flutter permission request. If the system picker refuses the target, use a permitted folder as an intermediate workspace. Do not promise direct write-back into a protected directory without a device-specific test or another legitimate access route.

## Still required on device

- Test folder selection and grant restoration on Android 16/17 and the target OnePlus device.
- Verify whether the chosen game location is visible and writable.
- Test nested folder creation and backup behavior with a small disposable sample game before using a real game.
- Test failure during the second phase of a multi-file write and confirm every original backup is present.

# Local Translation Engine Integration Status

## Current status

The app currently performs translation through configured remote providers (OpenAI-compatible APIs, Gemini-compatible APIs, Google Cloud Translation, and Microsoft Translator). Batch concurrency, per-key semaphores, retry/backoff, HTTP 429 adaptation, text normalization, glossary-first lookup, translation-memory lookup, and duplicate reuse are orchestration features. They are not local model inference.

No Sugoi model weights, local inference runtime, tokenizer, or offline model package is currently bundled. The app must not label remote API concurrency as an offline/local engine.

## Proposed adapter boundary

A local engine should implement the same batch contract as the remote client:

- Input: ordered list of protected source strings plus source/target language and glossary hints.
- Output: exactly one translated string per input, preserving order.
- Cancellation: cooperative cancellation between batches.
- Capabilities: supported language pairs, maximum input tokens/characters, model memory estimate, device/ABI support, and whether model files are installed.
- Lifecycle: model discovery, download/import, checksum verification, storage location, load/unload, and low-memory recovery.

The translation pipeline should continue to own extraction, normalization, glossary precedence, cache lookup, deduplication, batch scheduling, result validation, and persistence. A local adapter should only perform inference for cache misses.

## Android constraints to validate before shipping

1. ARM64 runtime compatibility with the app's Android NDK/ABI configuration.
2. Model download size, checksum, resumable download, and free-storage preflight.
3. Peak RAM during model load and inference; unload the model when idle.
4. Thermal throttling and battery consumption during long sessions.
5. Supported language pairs and quality evaluation on game dialogue, UI, names, tags, and adult-game terminology.
6. Offline behavior with airplane mode enabled; no hidden network fallback.
7. License and redistribution rights for runtime code and model weights.

## Acceptance criteria

A local engine is only considered integrated after a model can be installed on-device, loaded without network access, translate a test corpus offline, preserve protected placeholders, pass the same output-count/order checks as remote providers, and survive a long-running Android translation test without an out-of-memory crash.

Until then, the UI should identify it as planned/not installed rather than offering a misleading selectable engine.

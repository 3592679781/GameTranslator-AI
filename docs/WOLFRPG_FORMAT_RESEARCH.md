# WOLF RPG Editor format research

Status: a bounded read-only `CommonEvent.dat` parser has been added for the documented uncompressed v2/v3 layout. It currently extracts strings only from known command 101 (Show Message / Show Text) records. It rejects route-bearing commands, unsupported UTF-8 variants, compressed/newer formats, and all native write-back. The app adapter still translates loose UTF-8 `.txt` resources only; this parser is an isolated milestone pending real-game fixtures and UI/write-back integration.

## File families

Typical loose project layout:

- `Data/BasicData/Game.dat`: project/runtime metadata.
- `Data/BasicData/CommonEvent.dat`: reusable common-event command streams.
- `Data/BasicData/*.project` paired with `*.dat`: database schema and values.
- `Data/MapData/*.mps`: map layers and map event/page command streams.
- `Data.wolf` or other `.wolf` files: optional DXArchive containers, sometimes encrypted/protected.

The format is binary, not a text file with an extension. A scanner must never decode these files as UTF-8 or replace byte sequences heuristically.

## Binary structure observations

The community-maintained Kaitai schemas describe little-endian fields and versioned WOLF structures:

- Common-event records use a versioned file header, a record count, event records, and a footer. Event records include a title/name, command count, command records, memo/description and additional metadata.
- Database `.dat` files pair with `.project` schema files. Project metadata defines type names, field names and data names; the binary database stores typed values. A field-position value distinguishes integer and string slots (the WolfTL implementation uses 1000 and 2000 as the respective index bases).
- Map `.mps` files contain a version, map dimensions, tileset reference, layer data and event/page command streams. Later map versions add a layer-count field and may use LZ4-compressed payloads.
- Event commands are length-prefixed records. The command identifier selects a parameter layout; optional string arrays follow the parameter block. Only selected command types expose player-facing dialogue/choice/comment strings.

These are reverse-engineered community formats and version differences matter. Do not assume one header or command layout covers every WOLF/WOLF Pro release.

## Safe implementation sequence

1. **Inventory and version probe** — identify known signatures/version bytes, file sizes and encryption/compression markers. Report unknown variants rather than guessing.
2. **Read-only CommonEvent parser** — implemented as `wolf_common_event_parser.dart` for the community-documented v2/v3 layout. It enforces file, record, command, string and array limits; validates separators and record/footer markers; and extracts only command 101 message strings. Route-bearing commands are explicitly rejected until the route grammar is implemented. Add fixtures from real projects before enabling adapter integration.
3. **Read-only database parser** — pair each `.dat` with its matching `.project`; validate type/field/data counts and only expose string-valued fields intended for display.
4. **Read-only map parser** — parse `.mps` event/page command streams. Tile payloads are not translation text and should be skipped with strict length bounds.
5. **Round-trip writer** — only after fixtures exist for supported engine versions. Preserve unknown bytes/fields, rebuild length prefixes, verify command counts and re-parse output before offering write-back.
6. **Archive support** — handle `.wolf`/DXArchive separately. Do not silently treat loose files as authoritative if the game runtime prefers a packed archive.

## Safety invariants

- Enforce file-size, record-count, string-length, recursion and decompressed-size limits before allocation.
- Verify every read stays within the input buffer; reject truncated records and trailing unexpected bytes.
- Keep unknown command IDs and parameter blocks byte-for-byte unchanged.
- Protect in-text control codes such as color, variable substitution and font commands; validate that translation does not remove or reorder them.
- Back up original files before any write. Write to a temporary file, re-parse it, then replace atomically where possible.
- Never modify `.wolf` archives or native `.dat/.mps` files until the corresponding parser and round-trip tests pass.

## Reference implementations and licensing

- [WolfTL](https://github.com/Sinflower/WolfTL) — MIT-licensed C++ translation extractor/patcher; its parser covers common events, databases, maps and multiple encryption/compression generations. Its README describes JSON dump/patch workflows.
- [wolf-rpg-formats](https://github.com/djytw/wolf-rpg-formats) — MIT-licensed Kaitai Struct schemas for common events, database files, event commands, Game.dat and MPS maps. The parser layout is independently ported from the schema; no upstream implementation source is embedded.
- [wolfrpg-map-parser](https://github.com/Mapaler/wolfrpg-map-parser) — Rust map parser reference.

If source code is ported or incorporated, retain the applicable MIT copyright and license notices. The current Dart adapter does not copy or embed these implementations.

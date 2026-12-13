# WOLF RPG Editor format research

Status: a bounded `CommonEvent.dat` parser handles the legacy uncompressed layout and can extract command 101 strings for legacy and WOLF 3.5+ LZ4-wrapped files. The 3.5+ wrapper is decoded as a bounded raw LZ4 block after the preserved 12-byte prefix; the newer route-extension byte count is validated and skipped. Legacy uncompressed command-101 strings support guarded write-back with stale-source checks, backups and re-parse verification. Compressed-file write-back remains disabled until recompression and real-game round-trip fixtures are available. UTF-8 only; Shift-JIS/CP932, compressed database write-back, MPS and `.wolf` archives remain unsupported. Bounded read-only parsers for modern UTF-8 database `.project` metadata and legacy uncompressed `.dat` values are implemented, but they are not yet connected to adapter extraction or write-back. It reads a variable-length field-metadata block (one leading byte per property plus an opaque tail), a string table, nested string arrays, nested integer arrays and a final integer array; it is not yet connected to database `.dat` value extraction.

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

These are reverse-engineered community formats and version differences matter. The `wolf-rpg-formats` schema README targets v2.2x/v3.0x/v3.3x; it is not a specification for v3.5+. Official release notes describe a different LZ4 container for CommonEvent/database files in v3.5+, and added route-extension bytes. Do not assume one header or command layout covers every WOLF/WOLF Pro release.

## Safe implementation sequence

1. **Inventory and version probe** — identify known signatures/version bytes, file sizes and encryption/compression markers. Report unknown variants rather than guessing.
2. **CommonEvent parser** — implemented as `wolf_common_event_parser.dart`. It enforces file, record, command, string, array and route-step limits; extracts command 101 message strings; handles legacy movement routes; and decodes the documented v3.5+ 12-byte-prefix + size fields + raw LZ4 block wrapper with a strict 64 MiB expanded-size cap. The v3.5+ route-extension length is restricted to 0–2 bytes. Synthetic fixtures exist; real-game fixtures are still required.
3. **Read-only database parser** — bounded parsers now read modern UTF-8 `.project` metadata and pair it with legacy uncompressed UTF-8 `.dat` records. The `.dat` reader validates the header/version, type markers, field index map, record counts and string terminators; it identifies candidate text fields from schema type metadata. These parsers are not yet connected to adapter extraction or write-back. CP932 and compressed v3.5+ database files remain unsupported.
4. **Read-only map parser** — parse `.mps` event/page command streams. Tile payloads are not translation text and should be skipped with strict length bounds.
5. **Round-trip writer** — a restricted CommonEvent command-101 writer is implemented for the legacy uncompressed layout only. It preserves all bytes outside selected string spans, rebuilds length prefixes, writes from highest offset downward, creates a backup and re-parses the temporary output. Compressed v3.5+ files are extraction-only until safe recompression and real-game round-trip fixtures are added.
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
- [wolf-rpg-formats](https://github.com/djytw/wolf-rpg-formats) — MIT-licensed Kaitai Struct schemas for common events, database files, event commands, Game.dat and MPS maps. The Dart parser follows the documented field layout; no generated Kaitai code is embedded. See `THIRD_PARTY_NOTICES.md` for the MIT notice.
- [wolfrpg-map-parser](https://github.com/Mapaler/wolfrpg-map-parser) — Rust map parser reference.

If source code is ported or incorporated, retain the applicable MIT copyright and license notices. The current Dart adapter does not copy or embed these implementations.

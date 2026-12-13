# Binary engine research and safe implementation boundaries

This document records the implementation boundary for RPG Maker XP/VX/VX Ace and Unity binary assets. It is deliberately conservative: a format being recognizable does not mean it is safe to rewrite.

## RPG Maker XP / VX / VX Ace

| Product | Native data extension | Runtime family | Current application status |
|---|---|---|---|
| RPG Maker XP | `.rxdata` | RGSS / Ruby Marshal | Not decoded or written |
| RPG Maker VX | `.rvdata` | RGSS2 / Ruby Marshal | Not decoded or written |
| RPG Maker VX Ace | `.rvdata2` | RGSS3 / Ruby Marshal | Not decoded or written |

### Marshal stream facts

- A Ruby Marshal stream starts with a two-byte format version. The common format is 4.8 (`04 08`).
- Values are tagged records. Important records include nil/true/false, packed integers, strings, arrays, hashes, symbols, symbol links, object links, floats, instance variables and Ruby objects.
- Symbols and object references use separate lookup tables. A reader that ignores links can silently corrupt repeated values or fail on real game data.
- Ruby objects may use custom `marshal_dump/marshal_load` or `_dump/_load` hooks. A generic decoder must not execute these hooks.
- Ruby Marshal is not a safe general-purpose input format. Never run Ruby `Marshal.load` on untrusted game files in the app process.

### Safe implementation sequence

1. Read-only header/version validator and bounded stream reader.
2. Primitive allow-list: nil, booleans, integers, strings, arrays, hashes, symbols, symbol links and object links.
3. Preserve unknown class/object records as opaque nodes; never instantiate arbitrary Ruby classes.
4. Build XP, VX and VX Ace fixture files from known RGSS data and compare decoded structures against Ruby-generated reference dumps.
5. Add RPG-specific schema traversal for Map, CommonEvents, System, Actors, Items and other known records.
6. Write only to a cloned in-app workspace. Preserve unknown records byte-for-byte where possible; otherwise refuse write-back.
7. Validate the rebuilt stream with a compatible Ruby/RGSS runtime before enabling original-folder replacement.

### Non-negotiable write-back safeguards

- Verify the stream version and full input consumption.
- Reject unsupported user-defined records, unknown encodings, invalid links, excessive nesting, oversized lengths and trailing bytes.
- Keep original bytes and create a complete backup before any write.
- Re-read and validate the rebuilt file; compare all non-translatable fields.
- Do not mix XP, VX and VX Ace serializers. Their data schemas and RGSS generations differ.

## Unity roadmap

### 1. Text/localization files
- Existing: XUnity.AutoTranslator text files.
- Next: Unity Localization String Tables exported as CSV/JSON/Google Sheets-compatible tables, preserving table and entry identifiers.
- Import only recognized localization assets. Never rewrite arbitrary JSON in a Unity game folder.

### 2. Mono assemblies
- Identify managed assemblies under `*_Data/Managed/`.
- Initial phase should be read-only metadata inspection and string inventory.
- Actual patching requires method/metadata reference preservation and a compatible .NET/Mono assembly writer. Do not hex-replace UTF-8 strings in DLLs.

### 3. IL2CPP
- Identify `GameAssembly` and `global-metadata.dat` as detection markers only.
- Parse metadata version and string tables without executing game code.
- Any binary patch requires version-specific metadata validation, offset bounds checks, exact-length/encoding handling and a backup. Do not claim generic IL2CPP support.

### 4. AssetBundles
- Distinguish loose assets, UnityFS bundles, serialized files and Addressables catalogs.
- Start with read-only container/version detection and asset inventory.
- Rebuild only supported UnityFS and serialized-file versions; preserve compression, alignment, object IDs, type trees and dependencies.
- Never replace an entire bundle based solely on finding readable text.

## Status
This is research and implementation policy, not a claim that native Marshal, Mono patching, IL2CPP patching or AssetBundle rebuilding is already implemented.

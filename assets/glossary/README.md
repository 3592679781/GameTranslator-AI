# Game glossary

The canonical source is `game-glossary.csv`, imported from the supplied terminology pack.
Run `python3 tool/glossary/build_glossary.py --write` to validate it and regenerate
`game-glossary.json` and `game-glossary.txt`.

- CSV columns: `lang,source,target,category,note`.
- JSON adds a boolean `protect` field.
- TXT contains only non-protected `source=target` rows for prompt injection.
- `lang` values: `en`, `ja`, and `protect`.
- Protected control tokens must have identical source and target values.
- Duplicate keys are rejected by `lang + source`.

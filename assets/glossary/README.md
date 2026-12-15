# Game glossary

The canonical source is `game-glossary.csv`, imported from the supplied terminology pack and expanded with game UI, battle, story, character, item, monster, stats, status, world-building, protected-token, genre and adult-game localization terms.

Current built-in glossary: **568 entries**, including **190 adult-game terms**. Adult terms are ordinary localization vocabulary (including consent, refusal and non-consensual-context distinctions); they are not automatically injected into every prompt. Only terms matching the current batch are selected, and protected control tokens are excluded from translation prompts.

Run `python3 tool/glossary/build_glossary.py --write` to validate the CSV and regenerate `game-glossary.json` and `game-glossary.txt`.

- CSV columns: `lang,source,target,category,note`.
- JSON adds a boolean `protect` field.
- TXT contains only non-protected `source=target` rows for prompt injection.
- `lang` values: `en`, `ja`, and `protect`.
- Protected control tokens must have identical source and target values.
- Duplicate keys are rejected by `lang + source`.
- Adult vocabulary is kept in the `adult` category so it can be filtered or expanded independently.

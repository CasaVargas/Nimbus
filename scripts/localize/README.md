# Translation script

Drafts the String Catalogs with Claude and remembers which values are drafts,
so a person's correction is never overwritten. Design:
`docs/superpowers/specs/2026-11-30-localization-design.md`.

Run from `scripts/`:

| Command | Does |
|---|---|
| `python3 -m localize.localize --locale es --dry-run` | Counts the entries a run would send. Writes nothing and needs no key. |
| `python3 -m localize.localize --locale es` | Drafts them. Needs `pip install anthropic` and `ANTHROPIC_API_KEY`. `--batch-size` and `--concurrency` tune the requests. |
| `python3 -m localize.coverage [--require es]` | Counts missing, held, `needs_review` and `translated` per language. With `--require`, exits 1 when a string that isn't held is missing. |
| `python3 -m unittest discover -s tests` | The tests. No network. |

It runs on a maintainer's Mac, never in CI. Only catalog strings, their
comments and the glossary are sent. German is maintained by hand (#210), and
the script refuses it.

## What it writes

- An entry without a value, as `needs_review`.
- An entry whose English changed, if the value is still the recorded draft.
- Never a person's entry. One whose English changed is listed as
  `ENGLISH CHANGED` until a person edits it.
- Never `shouldTranslate: false` or `stale` keys.

## drafts.json

`{catalog: {key: {locale: record}}}`. A record is `{"en": h, "value": h}` for a
draft, `{"en": h, "held": true}` for a held string, and `{"en": h, "seen": h}`
for a person's value and the English it was written for. `h` is the first 16 hex digits of the SHA-256 of the content as sorted-key
JSON. States are not part of it, so marking a draft reviewed does not make it a
person's; changing its text does. A value that matches no `value` hash is a
person's, and the next run notes it as `seen`. A dry run notes nothing. Commit the file with the catalogs.

A held string stays in English until its English changes.

One run at a time works in a checkout; a second one is refused. The lock ends
with its process, so a crash leaves nothing to clean up. An interrupted run
leaves a missing entry at worst: run again.

## Checks

Rejected, never written: a placeholder that is dropped, added or retyped, a
missing plural category, a plural form without the number where English prints
it, a substitution that is missing or used twice, a Shortcut phrase without
`${applicationName}`, a dropped or added percent sign (`％` may stand in for
one), changed `**` or backquoted code, and empty text. Numbered
placeholders may change order.

Written with a warning: text identical to the English, over 1.5 times its
length, or without a glossary term's translation. Terms come from
`docs/localization/glossary-<locale>.md`, a `| English | Translation | Note |`
table that is also part of the prompt.

A refused or cut-off batch is left as it was, with a warning; run again. An API
error stops the run, and the batches before it are saved.

"""Which translations are the script's own drafts (drafts.json).

A value is a draft only while it still matches the hash recorded when the
script wrote it. Anything else is a person's, whatever its state says. A
person's value is recorded too, with the English it was written for.
"""
from __future__ import annotations

import hashlib
import json
from pathlib import Path

from . import project


def digest(content: dict) -> str:
    return hashlib.sha256(json.dumps(content, sort_keys=True).encode("utf-8")).hexdigest()[:16]


class Drafts:
    def __init__(self, path, records: dict):
        self.path = Path(path)
        self.records = records
        # {catalog: {key: {locale: record}}}, a record being {"en": h, "value": h},
        # {"en": h, "held": true} or, for a person's value, {"en": h, "seen": h}.
        # A high-risk draft also keeps its back-translation ("back"), and a held
        # one the text that failed ("draft"), for the report.

    @classmethod
    def load(cls, path) -> Drafts:
        path = Path(path)
        # A file that can't be read is an error: taken as empty, it would turn
        # every draft into a person's value.
        return cls(path, json.loads(path.read_text(encoding="utf-8")) if path.exists() else {})

    def _get(self, cat: str, key: str, locale: str) -> dict:
        return self.records.get(cat, {}).get(key, {}).get(locale, {})

    def _set(self, cat: str, key: str, locale: str, record: dict) -> None:
        self.records.setdefault(cat, {}).setdefault(key, {})[locale] = record

    def is_draft(self, cat: str, key: str, locale: str, content: dict) -> bool:
        return self._get(cat, key, locale).get("value") == digest(content)

    def source_changed(self, cat: str, key: str, locale: str, en_content: dict) -> bool:
        """Whether the English differs from the recorded one. False without a record."""
        record = self._get(cat, key, locale)
        return bool(record) and record["en"] != digest(en_content)

    def is_outdated(self, cat: str, key: str, locale: str, en_content: dict, content: dict | None) -> bool:
        """Whether the value is a draft of another English."""
        return (
            content is not None
            and self.is_draft(cat, key, locale, content)
            and self.source_changed(cat, key, locale, en_content)
        )

    def is_held(self, cat: str, key: str, locale: str, en_content: dict) -> bool:
        """Held for this English; a changed English is a new string."""
        record = self._get(cat, key, locale)
        return record.get("held") is True and record["en"] == digest(en_content)

    def record(self, cat: str, key: str, locale: str, en_content: dict, content: dict, back: dict | None = None) -> None:
        kept = {"back": back} if back else {}
        self._set(cat, key, locale, {"en": digest(en_content), "value": digest(content), **kept})

    def hold(
        self, cat: str, key: str, locale: str, en_content: dict,
        draft: dict | None = None, back: dict | None = None,
    ) -> None:
        kept = {k: v for k, v in (("draft", draft), ("back", back)) if v}
        self._set(cat, key, locale, {"en": digest(en_content), "held": True, **kept})

    def checked(self, cat: str, key: str, locale: str, en_content: dict, content: dict | None) -> tuple:
        """(held draft or None, back-translation or None), while the record is
        about this English and, unless it is held, this value."""
        record = self._get(cat, key, locale)
        if not record or record["en"] != digest(en_content):
            return None, None
        if content is None:
            return (record.get("draft"), record.get("back")) if record.get("held") is True else (None, None)
        return None, record.get("back") if record.get("value") == digest(content) else None

    def see(self, cat: str, key: str, locale: str, en_content: dict, content: dict) -> None:
        """Note a person's value. `source_changed` then says whether its English moved on.

        A value met for the first time, or edited since, counts as written for
        the current English. One that replaced a draft (or a held string) was
        written for the English of that record.
        """
        record = self._get(cat, key, locale)
        seen = digest(content)
        if record.get("seen") == seen:
            return
        en = record["en"] if record and "seen" not in record else digest(en_content)
        self._set(cat, key, locale, {"en": en, "seen": seen})

    def save(self) -> None:
        text = json.dumps(self.records, indent=2, sort_keys=True, ensure_ascii=False)
        project.write_text(self.path, text + "\n")

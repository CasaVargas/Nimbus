"""Which translations are the script's own drafts (drafts.json).

A value is a draft only while it still matches the hash recorded when the
script wrote it. Anything else is a person's, whatever its state says.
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
        self.records = records  # {catalog: {key: {locale: {"en": h, "value": h} | {"en": h, "held": true}}}}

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

    def is_held(self, cat: str, key: str, locale: str, en_content: dict) -> bool:
        """Held for this English; a changed English is a new string."""
        record = self._get(cat, key, locale)
        return record.get("held") is True and record["en"] == digest(en_content)

    def record(self, cat: str, key: str, locale: str, en_content: dict, content: dict) -> None:
        self._set(cat, key, locale, {"en": digest(en_content), "value": digest(content)})

    def hold(self, cat: str, key: str, locale: str, en_content: dict) -> None:
        self._set(cat, key, locale, {"en": digest(en_content), "held": True})

    def save(self) -> None:
        text = json.dumps(self.records, indent=2, sort_keys=True, ensure_ascii=False)
        project.write_text(self.path, text + "\n")

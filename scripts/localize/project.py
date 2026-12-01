"""What Nimbus translates, into which languages, and where the files are.

Spec: docs/superpowers/specs/2026-11-30-localization-design.md
"""
from __future__ import annotations

import os
import tempfile
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]

SOURCE = "en"

# The languages the script writes, in the order they ship. German is not one:
# a contributor maintains it by hand (#210).
LOCALES = ["es", "fr", "ja", "zh-Hans", "pt-BR"]

# Paths relative to the repository root.
CATALOGS = [
    "Nimbus/Nimbus/Resources/Localizable.xcstrings",
    "Nimbus/Nimbus/Resources/AppShortcuts.xcstrings",
    "Nimbus/Nimbus/Resources/InfoPlist.xcstrings",
    "Nimbus/Nimbus/Resources/ServicesMenu.xcstrings",
    "Nimbus/FileProviderExtension/Localizable.xcstrings",
    "Nimbus/ShareExtension/Localizable.xcstrings",
]

# German can be checked, never drafted.
READABLE = LOCALES + ["de"]

DRAFTS = "scripts/localize/drafts.json"

# The CLDR categories a whole number can take in each language. `many` in
# Spanish, French and Portuguese is one million and up.
PLURAL_CATEGORIES = {
    "de": ["one", "other"],
    "es": ["one", "many", "other"],
    "fr": ["one", "many", "other"],
    "ja": ["other"],
    "zh-Hans": ["other"],
    "pt-BR": ["one", "many", "other"],
}


def required_categories(locale: str) -> list[str]:
    return PLURAL_CATEGORIES.get(locale, ["other"])


def check_locales(locales) -> None:
    for locale in locales:
        if locale.replace("_", "-").split("-")[0].lower() == "de":
            raise ValueError("German is maintained by hand (#210)")
        if locale not in LOCALES:
            raise ValueError(f"unknown locale {locale!r}; expected one of {', '.join(LOCALES)}")


def glossary(repo: Path, locale: str) -> str:
    """The text of the language's glossary, or "" if it has none yet."""
    path = Path(repo) / "docs/localization" / f"glossary-{locale}.md"
    return path.read_text(encoding="utf-8") if path.exists() else ""


def glossary_terms(text: str) -> list[tuple[str, str]]:
    """(English, translation) from the `| English | Translation | Note |` table."""
    terms = []
    for line in text.splitlines():
        line = line.strip()
        if not line.startswith("|"):
            continue
        cells = [c.strip() for c in line.strip("|").split("|")]
        if len(cells) < 2 or not cells[0] or not cells[1]:
            continue
        if cells[0] == "English" or set(cells[0]) <= set("-: "):
            continue
        terms.append((cells[0], cells[1]))
    return terms


def write_text(path, text: str) -> None:
    """Replace the file in one step, so an interrupted run can't leave half of it."""
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    handle, temporary = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.")
    try:
        with os.fdopen(handle, "w", encoding="utf-8", newline="") as f:
            f.write(text)
        os.chmod(temporary, path.stat().st_mode & 0o777 if path.exists() else 0o644)
        os.replace(temporary, path)
    except BaseException:
        os.unlink(temporary)
        raise

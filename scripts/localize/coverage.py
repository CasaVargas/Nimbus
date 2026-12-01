"""Count what each language has and lacks.

  cd scripts && python3 -m localize.coverage [--require es]

Exits 0, or 1 when a required language misses a string that isn't held.
"""
from __future__ import annotations

import argparse
import sys
from pathlib import Path

from . import catalog, project
from .drafts import Drafts


def report(repo, extra=()) -> dict:
    """`{locale: {"missing" | "held" | "needs_review" | "translated": [(catalog, key)]}}`
    for the script's languages, `extra`, and any other a catalog has."""
    repo = Path(repo)
    drafts = Drafts.load(repo / project.DRAFTS)
    catalogs = {rel: catalog.load(repo / rel)["strings"] for rel in project.CATALOGS}
    found = {
        locale
        for strings in catalogs.values()
        for entry in strings.values()
        for locale in entry.get("localizations", {})
    } | set(extra)
    locales = project.LOCALES + sorted(found - set(project.LOCALES) - {project.SOURCE})
    out = {}
    for locale in locales:
        counts = out[locale] = {"missing": [], "held": [], "needs_review": [], "translated": []}
        for rel, strings in catalogs.items():
            for key, entry in strings.items():
                if not catalog.translatable(key, entry):
                    continue
                value = catalog.content(entry, locale)
                if value is None and drafts.is_held(rel, key, locale, catalog.english(key, entry)):
                    column = "held"
                elif value is None or not catalog.complete(value, locale):
                    column = "missing"
                elif drafts.is_outdated(rel, key, locale, catalog.english(key, entry), value):
                    column = "missing"  # it translates another text
                else:
                    column = "translated" if catalog.states(entry, locale) == {"translated"} else "needs_review"
                counts[column].append((rel, key))
    return out


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--require", action="append", default=[], metavar="LOCALE", help="repeat for more than one")
    parser.add_argument("--repo", type=Path, default=project.REPO)
    args = parser.parse_args(argv)
    counts = report(args.repo, args.require)
    for locale, columns in counts.items():
        print(f"{locale:8}" + "".join(f" {name}={len(keys):<5}" for name, keys in columns.items()).rstrip())
    failed = False
    for locale in args.require:
        for rel, key in counts[locale]["missing"]:
            failed = True
            print(f"  MISSING [{locale}] {rel} {key!r}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())

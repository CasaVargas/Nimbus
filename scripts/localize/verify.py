"""Check the high-risk strings a language has now. Changes nothing.

  cd scripts && python3 -m localize.verify --locale es   # needs ANTHROPIC_API_KEY

Exits 0, or 1 when a string fails or couldn't be checked.
"""
from __future__ import annotations

import argparse
import sys
from pathlib import Path

from . import catalog, project, risk
from .engine import ClaudeEngine, EngineError


def check_readable(locales) -> None:
    for locale in locales:
        if locale not in project.READABLE:
            raise ValueError(f"unknown locale {locale!r}; expected one of {', '.join(project.READABLE)}")


def run(repo, locale: str, engine, batch_size: int = 40) -> tuple[int, list, list]:
    """(how many values there are, the failures, those that couldn't be checked),
    the last two as [(catalog, key, reason, back-translation)]"""
    check_readable([locale])
    lists = risk.ready(repo)
    total, failures, unchecked = 0, [], []
    for rel in project.CATALOGS:
        items = []
        for key, entry in catalog.load(Path(repo) / rel)["strings"].items():
            value = catalog.content(entry, locale)
            if value is None or not lists.is_high(rel, key) or not catalog.translatable(key, entry):
                continue
            total += 1
            en = catalog.english(key, entry)
            # A shape the check can't send is unchecked below, not rejected here.
            sendable = None not in (catalog.kind(en), catalog.kind(value))
            reason = catalog.validate(en, value, locale) if sendable else None
            if reason:
                failures.append((rel, key, reason, None))
            else:
                items.append({"key": key, "source": en, "translation": value})
        for i in range(0, len(items), batch_size):
            batch = items[i:i + batch_size]
            results = risk.check(engine, locale, batch)
            for item in batch:
                result = results.get(item["key"])
                if result is None or not result.ok:
                    reason, back = (result.reason, result.back_translation) if result else ("no result", None)
                    (failures if result and result.lost else unchecked).append((rel, item["key"], reason, back))
    return total, failures, unchecked


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--locale", action="append", required=True, help="repeat for more than one")
    parser.add_argument("--repo", type=Path, default=project.REPO)
    parser.add_argument("--batch-size", type=int, default=40)
    args = parser.parse_args(argv)
    check_readable(args.locale)
    failed = False
    try:
        engine = ClaudeEngine(repo=args.repo)
        for locale in args.locale:
            total, failures, unchecked = run(args.repo, locale, engine, args.batch_size)
            failed = failed or bool(failures or unchecked)
            print(f"{locale}: {total} high-risk strings, {len(failures)} failed, {len(unchecked)} unchecked")
            for word, rows in (("FAILED", failures), ("UNCHECKED", unchecked)):
                for rel, key, reason, back in rows:
                    print(f"  {word} {rel} [{locale}] {key!r}: {reason}")
                    if back:
                        print(f"    back-translation: {' / '.join(catalog.texts(back))}")
    except (EngineError, OSError, risk.ListsError) as error:
        print(f"stopped: {error}", file=sys.stderr)
        return 1
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())

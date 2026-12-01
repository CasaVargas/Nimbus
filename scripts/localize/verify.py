"""Check the high-risk strings a language has now. Changes nothing.

  cd scripts && python3 -m localize.verify --locale es   # needs ANTHROPIC_API_KEY

Exits 0, or 1 when a string fails or the check couldn't be made.
"""
from __future__ import annotations

import argparse
import sys
from pathlib import Path

from . import catalog, project, risk
from .engine import ClaudeEngine, EngineError


def run(repo, locale: str, engine, batch_size: int = 40) -> tuple[int, list]:
    """(how many were checked, [(catalog, key, reason, back-translation)] of the failures)"""
    project.check_locales([locale])
    lists = risk.ready(repo)
    checked, failures = 0, []
    for rel in project.CATALOGS:
        items = []
        for key, entry in catalog.load(Path(repo) / rel)["strings"].items():
            value = catalog.content(entry, locale)
            if value is None or not lists.is_high(rel, key) or not catalog.translatable(key, entry):
                continue
            checked += 1
            en = catalog.english(key, entry)
            reason = catalog.validate(en, value, locale)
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
                    reason, back = (result.reason, result.back_translation) if result else ("not checked", None)
                    failures.append((rel, item["key"], reason, back))
    return checked, failures


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--locale", action="append", required=True, help="repeat for more than one")
    parser.add_argument("--repo", type=Path, default=project.REPO)
    parser.add_argument("--batch-size", type=int, default=40)
    args = parser.parse_args(argv)
    project.check_locales(args.locale)
    failed = False
    try:
        engine = ClaudeEngine(repo=args.repo)
        for locale in args.locale:
            checked, failures = run(args.repo, locale, engine, args.batch_size)
            failed = failed or bool(failures)
            print(f"{locale}: {checked} high-risk strings checked, {len(failures)} failed")
            for rel, key, reason, back in failures:
                print(f"  FAILED {rel} [{locale}] {key!r}: {reason}")
                if back:
                    print(f"    back-translation: {' / '.join(catalog.texts(back))}")
    except (EngineError, OSError, risk.ListsError) as error:
        print(f"stopped: {error}", file=sys.stderr)
        return 1
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())

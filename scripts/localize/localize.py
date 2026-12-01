"""Draft the missing translations of a language, in every catalog.

  cd scripts
  python3 -m localize.localize --locale es --dry-run   # count, write nothing
  python3 -m localize.localize --locale es             # needs ANTHROPIC_API_KEY

A value a person wrote or edited is never changed. See README.md.
"""
from __future__ import annotations

import argparse
import sys
import threading
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import dataclass, field
from pathlib import Path

from . import catalog, project
from .drafts import Drafts
from .engine import ClaudeEngine, EngineError


@dataclass
class Report:
    translated: int = 0  # entries written
    would_translate: int = 0  # dry run: entries a real run would send
    rejected: list = field(default_factory=list)  # (catalog, locale, key, reason)
    source_changed: list = field(default_factory=list)  # (catalog, locale, key), a person's value
    warnings: list = field(default_factory=list)  # (catalog, locale, key, warning)


def _is_pending(drafts: Drafts, rel: str, key: str, entry: dict, locale: str) -> bool:
    """Whether the script may and should write this entry."""
    if not catalog.translatable(key, entry):
        return False
    en, current = catalog.english(key, entry), catalog.content(entry, locale)
    if current is None:
        return not drafts.is_held(rel, key, locale, en)
    return drafts.is_draft(rel, key, locale, current) and drafts.source_changed(rel, key, locale, en)


def _plan(data: dict, drafts: Drafts, rel: str, locale: str, report: Report) -> list[str]:
    pending = []
    for key, entry in data["strings"].items():
        if not catalog.translatable(key, entry):
            continue
        en, current = catalog.english(key, entry), catalog.content(entry, locale)
        if _is_pending(drafts, rel, key, entry, locale):
            if catalog.kind(en) is None:
                report.warnings.append((rel, locale, key, "English has a shape the script can't write; left missing"))
            else:
                pending.append(key)
        elif (
            current is not None
            and not drafts.is_draft(rel, key, locale, current)
            and drafts.source_changed(rel, key, locale, en)
        ):
            report.source_changed.append((rel, locale, key))
    return pending


def _apply(path: Path, drafts: Drafts, rel: str, locale: str, items: list, answers: dict, terms, report: Report) -> None:
    # The catalog is read again: someone may have edited it while the engine worked.
    data = catalog.load(path)
    written = False
    for item in items:
        key, en = item["key"], item["source"]
        entry = data["strings"].get(key)
        if (
            entry is None
            or not _is_pending(drafts, rel, key, entry, locale)
            or catalog.english(key, entry) != en
        ):
            report.warnings.append((rel, locale, key, "changed during the run; left as it is"))
            continue
        if key not in answers:
            report.warnings.append((rel, locale, key, "no answer; left as it is"))
            continue
        answer = answers[key]
        reason = catalog.validate(en, answer, locale)
        if reason:
            report.rejected.append((rel, locale, key, reason))
            continue
        catalog.write(entry, locale, answer)
        drafts.record(rel, key, locale, en, answer)
        report.translated += 1
        report.warnings += [(rel, locale, key, w) for w in catalog.warnings(en, answer, terms)]
        written = True
    if written:
        # Drafts first: a record without its value only means drafting again,
        # a value without its record would pass for a person's.
        drafts.save()
        catalog.save(path, data)


def run(repo, locales, engine, dry_run: bool = False, batch_size: int = 40, concurrency: int = 4) -> Report:
    """The engine runs on up to `concurrency` threads; catalogs are read and
    written on the calling thread, after every batch."""
    project.check_locales(locales)
    repo = Path(repo)
    report = Report()
    drafts = Drafts.load(repo / project.DRAFTS)
    for locale in locales:
        terms = project.glossary_terms(project.glossary(repo, locale))
        for rel in project.CATALOGS:
            path = repo / rel
            data = catalog.load(path)
            keys = _plan(data, drafts, rel, locale, report)
            if dry_run:
                report.would_translate += len(keys)
                continue
            items = [
                {
                    "key": key,
                    "comment": data["strings"][key].get("comment", ""),
                    "source": catalog.english(key, data["strings"][key]),
                    "categories": project.required_categories(locale),
                }
                for key in keys
            ]
            batches = [items[i:i + batch_size] for i in range(0, len(items), batch_size)]
            _run_batches(path, drafts, rel, locale, batches, engine, terms, report, concurrency)
    return report


def _run_batches(path, drafts, rel, locale, batches, engine, terms, report, concurrency) -> None:
    stop = threading.Event()

    def ask(batch):
        if stop.is_set():
            return None
        try:
            return engine.translate(locale, batch)
        except BaseException:
            stop.set()  # here, not in the loop below: the next batch starts at once
            raise

    error, done, total = None, 0, sum(len(b) for b in batches)
    with ThreadPoolExecutor(max_workers=max(1, concurrency)) as executor:
        futures = {executor.submit(ask, batch): batch for batch in batches}
        try:
            for future in as_completed(futures):
                try:
                    answers = future.result()
                except Exception as caught:  # noqa: BLE001 - raised below, once the paid batches are saved
                    error = error or caught
                    continue
                if answers is None:
                    continue
                _apply(path, drafts, rel, locale, futures[future], answers, terms, report)
                done += len(futures[future])
                print(f"{rel} [{locale}] {done}/{total}", file=sys.stderr)
        finally:
            stop.set()
    if error is not None:
        error.report = report
        raise error


def _print(report: Report) -> None:
    print(
        f"translated {report.translated}, rejected {len(report.rejected)}, "
        f"English changed under a person's value {len(report.source_changed)}, warnings {len(report.warnings)}"
    )
    for rel, locale, key, reason in report.rejected:
        print(f"  REJECTED {rel} [{locale}] {key!r}: {reason}")
    for rel, locale, key in report.source_changed:
        print(f"  ENGLISH CHANGED {rel} [{locale}] {key!r}")
    for rel, locale, key, warning in report.warnings:
        print(f"  WARNING {rel} [{locale}] {key!r}: {warning}")


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--locale", action="append", required=True, help="repeat for more than one")
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--repo", type=Path, default=project.REPO)
    parser.add_argument("--batch-size", type=int, default=40)
    parser.add_argument("--concurrency", type=int, default=4)
    args = parser.parse_args(argv)
    project.check_locales(args.locale)
    if args.dry_run:
        report = run(args.repo, args.locale, None, dry_run=True)
        print(f"{report.would_translate} entries to translate into {', '.join(args.locale)}")
        for rel, locale, key in report.source_changed:
            print(f"  ENGLISH CHANGED {rel} [{locale}] {key!r}")
        return 0
    for locale in args.locale:
        if not project.glossary(args.repo, locale):
            print(f"no docs/localization/glossary-{locale}.md: terms won't be checked", file=sys.stderr)
    try:
        report = run(
            args.repo, args.locale, ClaudeEngine(repo=args.repo),
            batch_size=args.batch_size, concurrency=args.concurrency,
        )
    except EngineError as error:
        if getattr(error, "report", None):
            _print(error.report)
        print(f"stopped: {error}", file=sys.stderr)
        return 1
    _print(report)
    return 0


if __name__ == "__main__":
    sys.exit(main())

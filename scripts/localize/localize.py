"""Draft the missing translations of a language, in every catalog.

  cd scripts
  python3 -m localize.localize --locale es --dry-run   # count, write nothing
  python3 -m localize.localize --locale es             # needs ANTHROPIC_API_KEY

A value a person wrote or edited is never changed. See README.md.
"""
from __future__ import annotations

import argparse
import contextlib
import copy
import fcntl
import os
import sys
import threading
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import dataclass, field
from pathlib import Path

from . import catalog, project
from .drafts import Drafts
from .engine import ClaudeEngine, EngineError


class Busy(Exception):
    """Another run is writing in the same checkout."""


@contextlib.contextmanager
def _only_run(repo: Path):
    """Lock this checkout's scripts/localize. The lock is the kernel's, on the
    directory itself: no file is left behind, and it ends with the process."""
    directory = (repo / project.DRAFTS).parent
    directory.mkdir(parents=True, exist_ok=True)
    handle = os.open(directory, os.O_RDONLY)
    try:
        try:
            fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise Busy("another run is writing in this checkout") from None
        yield
    finally:
        os.close(handle)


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
    """The keys to draft. Notes each person's value in `drafts`, unsaved."""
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
        elif current is not None and not drafts.is_draft(rel, key, locale, current):
            drafts.see(rel, key, locale, en, current)
            if drafts.source_changed(rel, key, locale, en):
                report.source_changed.append((rel, locale, key))
    return pending


def _apply(repo: Path, rel: str, locale: str, items: list, answers: dict, terms, report: Report) -> None:
    # Both files are read again: someone may have edited them while the engine worked.
    path = repo / rel
    data, drafts = catalog.load(path), Drafts.load(repo / project.DRAFTS)
    accepted = []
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
        accepted.append((key, entry, en, answer))
    if not accepted:
        return
    # Wherever this is interrupted, an entry reads as missing or as the old
    # draft with its old record, never as a value that matches no record: that
    # would pass for a person's. So an old draft goes before its record changes,
    # and a new value comes after it.
    old = [entry for _, entry, _, _ in accepted if entry.get("localizations", {}).pop(locale, None)]
    if old:
        catalog.save(path, data)
    for key, entry, en, answer in accepted:
        catalog.write(entry, locale, answer)
        drafts.record(rel, key, locale, en, catalog.content(entry, locale))
    drafts.save()
    catalog.save(path, data)
    report.translated += len(accepted)
    for key, _, en, answer in accepted:
        report.warnings += [(rel, locale, key, w) for w in catalog.warnings(en, answer, terms)]


def run(repo, locales, engine, dry_run: bool = False, batch_size: int = 40, concurrency: int = 4) -> Report:
    """The engine runs on up to `concurrency` threads; files are read and
    written on the calling thread, after every batch. An exception carries the
    report so far as `.report`."""
    project.check_locales(locales)
    repo = Path(repo)
    report = Report()
    try:
        with contextlib.nullcontext() if dry_run else _only_run(repo):
            _run(repo, locales, engine, dry_run, batch_size, concurrency, report)
    except Exception as error:
        error.report = report
        raise
    return report


def _run(repo: Path, locales, engine, dry_run: bool, batch_size: int, concurrency: int, report: Report) -> None:
    for locale in locales:
        terms = project.glossary_terms(project.glossary(repo, locale))
        for rel in project.CATALOGS:
            data, drafts = catalog.load(repo / rel), Drafts.load(repo / project.DRAFTS)
            before = copy.deepcopy(drafts.records)
            keys = _plan(data, drafts, rel, locale, report)
            if dry_run:
                report.would_translate += len(keys)
                continue
            if drafts.records != before:
                drafts.save()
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
            _run_batches(repo, rel, locale, batches, engine, terms, report, concurrency)


def _run_batches(repo, rel, locale, batches, engine, terms, report, concurrency) -> None:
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
                _apply(repo, rel, locale, futures[future], answers, terms, report)
                done += len(futures[future])
                print(f"{rel} [{locale}] {done}/{total}", file=sys.stderr)
        finally:
            stop.set()
    if error is not None:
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
    except Exception as error:  # noqa: BLE001
        if getattr(error, "report", None):
            _print(error.report)
        if not isinstance(error, (Busy, EngineError, OSError)):
            raise
        print(f"stopped: {error}", file=sys.stderr)
        return 1
    _print(report)
    return 0


if __name__ == "__main__":
    sys.exit(main())

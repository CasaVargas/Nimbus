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

from . import catalog, project, risk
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
    held: list = field(default_factory=list)  # (catalog, locale, key, reason), judged to have lost the meaning
    outdated: list = field(default_factory=list)  # (catalog, locale, key), a high-risk draft of older English, removed
    unchecked: list = field(default_factory=list)  # (catalog, locale, key, reason), no verdict: tried again next run
    source_changed: list = field(default_factory=list)  # (catalog, locale, key), a person's value
    warnings: list = field(default_factory=list)  # (catalog, locale, key, warning)


def _is_pending(drafts: Drafts, rel: str, key: str, entry: dict, locale: str) -> bool:
    """Whether the script may and should write this entry."""
    if not catalog.translatable(key, entry):
        return False
    en, current = catalog.english(key, entry), catalog.content(entry, locale)
    if current is None:
        return not drafts.is_held(rel, key, locale, en)
    return drafts.is_outdated(rel, key, locale, en, current)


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


def _remove(entry: dict, locale: str) -> bool:
    localizations = entry.get("localizations", {})
    removed = localizations.pop(locale, None) is not None
    if removed and not localizations:
        del entry["localizations"]
    return removed


def _remove_outdated(repo: Path, rel: str, locale: str, report: Report) -> None:
    """Take out the high-risk drafts of an older English. Before anything is
    sent: no new draft may come, and the old one would say something else."""
    lists, data, drafts = risk.Lists(repo), catalog.load(repo / rel), Drafts.load(repo / project.DRAFTS)
    gone = []
    for key, entry in data["strings"].items():
        if not lists.is_high(rel, key) or not catalog.translatable(key, entry):
            continue
        current = catalog.content(entry, locale)
        if drafts.is_outdated(rel, key, locale, catalog.english(key, entry), current):
            _remove(entry, locale)
            gone.append((rel, locale, key))
    if gone:
        catalog.save(repo / rel, data)
        report.outdated += gone


def _check_risk(engine, locale: str, items: list, answers: dict, high: set) -> dict:
    """The high-risk results of a batch. A draft that will be rejected needs none."""
    drafted = [
        {"key": i["key"], "source": i["source"], "translation": answers[i["key"]]}
        for i in items
        if i["key"] in high and i["key"] in answers and not catalog.validate(i["source"], answers[i["key"]], locale)
    ]
    return risk.check(engine, locale, drafted) if drafted else {}


def _apply(
    repo: Path, rel: str, locale: str, items: list, answers: dict, high: set, results: dict, terms, report: Report
) -> None:
    # Both files are read again: someone may have edited them while the engine worked.
    path = repo / rel
    data, drafts = catalog.load(path), Drafts.load(repo / project.DRAFTS)
    accepted, held, unchecked = [], [], []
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
        result = results.get(key)
        row = (key, entry, en, answer, result)
        if key not in high or (result and result.ok):
            accepted.append(row)
        elif result and result.lost:
            held.append(row)
        else:
            unchecked.append(row)
    # Wherever this is interrupted, an entry reads as missing or as the old
    # draft with its old record, never as a value that matches no record: that
    # would pass for a person's. So an old draft goes before its record changes,
    # and a new value comes after it. A held one gets no new value, an
    # unchecked one no new record either.
    removed = {key for key, entry, *_ in accepted + held + unchecked if _remove(entry, locale)}
    if removed:
        catalog.save(path, data)
    for key, _, _, _, result in unchecked:
        reason = f"{risk.UNCHECKED}: {result.reason if result else 'no result'}"
        if (rel, locale, key) in report.outdated or key in removed:
            reason += "; the old draft was removed, so it reads as missing"
        report.unchecked.append((rel, locale, key, reason))
    if not accepted and not held:
        return
    for key, _, en, answer, result in held:
        drafts.hold(rel, key, locale, en, answer, result.back_translation)
    for key, entry, en, answer, result in accepted:
        catalog.write(entry, locale, answer)
        drafts.record(rel, key, locale, en, catalog.content(entry, locale), result and result.back_translation)
    drafts.save()
    report.held += [(rel, locale, key, result.reason) for key, _, _, _, result in held]
    if accepted:
        catalog.save(path, data)
    report.translated += len(accepted)
    for key, _, en, answer, _ in accepted:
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
    risk.ready(repo)
    if not dry_run:
        for locale in locales:
            for rel in project.CATALOGS:
                _remove_outdated(repo, rel, locale, report)
    for locale in locales:
        try:
            _run_locale(repo, locale, engine, dry_run, batch_size, concurrency, report)
        except Exception:
            # What was saved is reported; the error matters more than the report.
            if not dry_run:
                with contextlib.suppress(Exception):
                    _write_report(repo, locale, report)
            raise
        if not dry_run:
            _write_report(repo, locale, report)


def _write_report(repo: Path, locale: str, report: Report) -> None:
    risk.write_report(repo, locale, {(rel, key) for rel, of, key, _ in report.unchecked if of == locale})


def _run_locale(repo: Path, locale: str, engine, dry_run: bool, batch_size: int, concurrency: int, report: Report) -> None:
    terms = project.glossary_terms(project.glossary(repo, locale))
    for rel in project.CATALOGS:
        # Once more: the English may have changed while the engine worked.
        if not dry_run:
            _remove_outdated(repo, rel, locale, report)
        lists, data, drafts = risk.Lists(repo), catalog.load(repo / rel), Drafts.load(repo / project.DRAFTS)
        lists.check({rel: data["strings"]})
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
        high = {key for key in keys if lists.is_high(rel, key)}
        _run_batches(repo, rel, locale, batches, engine, high, terms, report, concurrency)


def _run_batches(repo, rel, locale, batches, engine, high, terms, report, concurrency) -> None:
    stop = threading.Event()

    def ask(batch):
        if stop.is_set():
            return None
        try:
            answers = engine.translate(locale, batch)
            return answers, _check_risk(engine, locale, batch, answers, high)
        except BaseException:
            stop.set()  # here, not in the loop below: the next batch starts at once
            raise

    error, done, total = None, 0, sum(len(b) for b in batches)
    with ThreadPoolExecutor(max_workers=max(1, concurrency)) as executor:
        futures = {executor.submit(ask, batch): batch for batch in batches}
        try:
            for future in as_completed(futures):
                try:
                    answered = future.result()
                except Exception as caught:  # noqa: BLE001 - raised below, once the paid batches are saved
                    error = error or caught
                    continue
                if answered is None:
                    continue
                _apply(repo, rel, locale, futures[future], answered[0], high, answered[1], terms, report)
                done += len(futures[future])
                print(f"{rel} [{locale}] {done}/{total}", file=sys.stderr)
        finally:
            stop.set()
    if error is not None:
        raise error


def _print(report: Report) -> None:
    print(
        f"translated {report.translated}, rejected {len(report.rejected)}, held {len(report.held)}, "
        f"unchecked {len(report.unchecked)}, "
        f"English changed under a person's value {len(report.source_changed)}, warnings {len(report.warnings)}"
    )
    for rel, locale, key, reason in report.rejected:
        print(f"  REJECTED {rel} [{locale}] {key!r}: {reason}")
    for rel, locale, key, reason in report.held:
        print(f"  HELD {rel} [{locale}] {key!r}: {reason}")
    for rel, locale, key in report.outdated:
        print(f"  OUTDATED {rel} [{locale}] {key!r}: the draft of older English was removed")
    for rel, locale, key, reason in report.unchecked:
        print(f"  UNCHECKED {rel} [{locale}] {key!r}: {reason}")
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
        try:
            report = run(args.repo, args.locale, None, dry_run=True)
        except risk.ListsError as error:
            print(f"stopped: {error}", file=sys.stderr)
            return 1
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
        if not isinstance(error, (Busy, EngineError, OSError, risk.ListsError)):
            raise
        print(f"stopped: {error}", file=sys.stderr)
        return 1
    _print(report)
    return 0


if __name__ == "__main__":
    sys.exit(main())

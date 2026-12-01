"""The gate for strings about deleting, overwriting or encryption passwords.

high_risk.json is `{catalog: [key, …]}`, risk_reviewed.json `{catalog: {key:
hash of the English it was reviewed at}}`. Every key with a risk word in its
English is in one of them; a key without one may be high too.
"""
from __future__ import annotations

import json
import re
from dataclasses import dataclass
from pathlib import Path

from . import catalog, project
from .drafts import Drafts, digest

HIGH = "scripts/localize/high_risk.json"
REVIEWED = "scripts/localize/risk_reviewed.json"

# Stems with their endings, at the start of a word ("asynchronous" is none).
# An underscore separates words here.
_WORDS = re.compile(
    r"(?<![^\W_])(?:delet\w+|remov\w+|eras(?:e|ing|ure)\w*|overwr(?:it|ot)\w+|replac\w+|trash\w*"
    r"|fre(?:e|es|ed|eing)\s+up(?!\w)|sync\w*|password\w*|encrypt\w*)",
    re.IGNORECASE,
)


class ListsError(Exception):
    """A key is unclassified or the lists are wrong. Stops the run."""


def matches(key: str, entry: dict) -> bool:
    """Whether a risk word is in the key or any of its English texts."""
    texts = [key, *catalog.texts(catalog.english(key, entry))]
    # Also without placeholders, which can touch a word ("%lldremoved").
    return any(_WORDS.search(t) or _WORDS.search(catalog.without_placeholders(t)) for t in texts)


# --- the lists ---------------------------------------------------------------


def _once(pairs):
    out = dict(pairs)
    if len(out) != len(pairs):  # the last would win, dropping the other's keys
        raise ValueError("an entry is listed twice")
    return out


def _read(repo: Path, path: str, kind: type) -> dict:
    # An unreadable list is an error: taken as empty, it would open the gate.
    try:
        data = json.loads((repo / path).read_text(encoding="utf-8"), object_pairs_hook=_once)
    except (OSError, ValueError) as error:
        raise ListsError(f"{path}: {error}") from None
    if not isinstance(data, dict) or not all(
        isinstance(keys, kind) and all(isinstance(k, str) for k in (keys.values() if kind is dict else keys))
        for keys in data.values()
    ):
        raise ListsError(f"{path}: expected {{catalog: {'{key: hash}' if kind is dict else '[key, …]'}}}")
    return data


class Lists:
    def __init__(self, repo):
        repo = Path(repo)
        self.high = {rel: set(keys) for rel, keys in _read(repo, HIGH, list).items()}
        self.reviewed = _read(repo, REVIEWED, dict)

    def is_high(self, rel: str, key: str) -> bool:
        return key in self.high.get(rel, ())

    def unclassified(self, rel: str, strings: dict) -> list[str]:
        listed = self.high.get(rel, set()) | set(self.reviewed.get(rel, {}))
        return [
            key
            for key, entry in strings.items()
            if key not in listed and catalog.translatable(key, entry) and matches(key, entry)
        ]

    def check(self, catalogs: dict[str, dict]) -> None:
        """Raise unless every matching key is in one list and every listed key exists."""
        problems = []
        for path, lists in ((HIGH, self.high), (REVIEWED, self.reviewed)):
            problems += [f"{path}: unknown catalog {rel}" for rel in sorted(set(lists) - set(project.CATALOGS))]
            for rel, strings in catalogs.items():
                gone = sorted(set(lists.get(rel, ())) - set(strings))
                problems += [f"{path}: not in the catalog: {rel} {key!r}" for key in gone]
        for rel, strings in catalogs.items():
            both = sorted(self.high.get(rel, set()) & set(self.reviewed.get(rel, {})))
            problems += [f"in both lists: {rel} {key!r}" for key in both]
            hashes = {key: digest(catalog.english(key, entry)) for key, entry in strings.items()}
            problems += [
                f"English changed since the review, reclassify it ({hashes[key]}): {rel} {key!r}"
                for key, reviewed in sorted(self.reviewed.get(rel, {}).items())
                if key in hashes and hashes[key] != reviewed
            ]
            problems += [
                f"in neither {HIGH} nor {REVIEWED} ({hashes[key]}): {rel} {key!r}"
                for key in self.unclassified(rel, strings)
            ]
        if problems:
            raise ListsError("high-risk strings:\n  " + "\n  ".join(problems))


def _catalogs(repo) -> dict[str, dict]:
    return {rel: catalog.load(Path(repo) / rel)["strings"] for rel in project.CATALOGS}


def ready(repo) -> Lists:
    """The lists, checked against every catalog."""
    lists = Lists(repo)
    lists.check(_catalogs(repo))
    return lists


def unclassified(repo) -> list[str]:
    lists = Lists(repo)
    return [f"{rel} {key!r}" for rel, strings in _catalogs(repo).items() for key in lists.unclassified(rel, strings)]


def is_high(key: str, rel: str | None = None, repo=project.REPO) -> bool:
    """Whether the key is high-risk in this catalog, or in any."""
    lists = Lists(repo)
    return any(lists.is_high(r, key) for r in ([rel] if rel else lists.high))


UNCHECKED = "unchecked, will be retried"

# --- the check ---------------------------------------------------------------


@dataclass(frozen=True)
class RiskResult:
    ok: bool
    back_translation: dict | None  # None when there was no usable one
    reason: str = ""
    lost: bool = False  # judged, and the meaning didn't survive; else not ok is unchecked


_SUBSTITUTION = re.compile(r"%#@(\w+)@")


def _renamed(value: dict, names: dict) -> dict:
    """A content with its substitutions renamed."""
    if "substitutions" not in value:
        return value
    sentence = _SUBSTITUTION.sub(lambda m: f"%#@{names.get(m[1], m[1])}@", value["stringUnit"]["value"])
    return {
        **value,
        "stringUnit": {"value": sentence},
        "substitutions": {names.get(n, n): s for n, s in value["substitutions"].items()},
    }


def _same_shape(a, b) -> bool:
    """Whether `b` has text everywhere `a` has, and nothing else."""
    if isinstance(a, dict):
        return isinstance(b, dict) and a.keys() == b.keys() and all(_same_shape(a[k], b[k]) for k in a)
    if isinstance(a, list):
        return isinstance(b, list) and len(a) == len(b) and all(map(_same_shape, a, b))
    if isinstance(a, str):
        return isinstance(b, str) and bool(b.strip())
    return a == b


def _answers(answers) -> dict:
    return answers if isinstance(answers, dict) else {}


def check(engine, locale: str, items: list[dict]) -> dict[str, RiskResult]:
    """Translate back without the source, then judge what came back.

    items: {"key", "source": content, "translation": content}. Only a clear yes
    passes, only a clear no is a lost meaning, and the rest is unchecked. An
    engine error is raised.
    """
    results, sent = {}, {}
    for n, item in enumerate(items):
        if catalog.kind(item["source"]) is None or catalog.kind(item["translation"]) is None:
            results[item["key"]] = RiskResult(False, None, "a shape that can't be checked")
            continue
        # The key is often the English, and substitutions have English names.
        names = {name: f"s{i}" for i, name in enumerate(sorted(item["translation"].get("substitutions", {})), 1)}
        sent[str(n)] = item, names, _renamed(item["translation"], names)

    backs = {}
    if sent:
        asked = [{"key": n, "translation": hidden} for n, (_, _, hidden) in sent.items()]
        answered = _answers(engine.back_translate(locale, asked))
        for n, (item, names, hidden) in sent.items():
            if _same_shape(hidden, answered.get(n)):
                backs[n] = _renamed(answered[n], {v: k for k, v in names.items()})
            else:
                results[item["key"]] = RiskResult(False, None, "no usable back-translation")
    if backs:
        asked = [{"key": n, "source": sent[n][0]["source"], "back_translation": back} for n, back in backs.items()]
        verdicts = _answers(engine.judge(asked))
        for n, back in backs.items():
            verdict = verdicts.get(n)
            reason = "" if verdict is True else "the meaning changed" if verdict is False else "no usable verdict"
            results[sent[n][0]["key"]] = RiskResult(verdict is True, back, reason, lost=verdict is False)
    return results


# --- the report --------------------------------------------------------------

# "@" too: in a pull request's text it would mention someone.
_ESCAPES = str.maketrans(
    {c: "\\" + c for c in "\\`*_[]|~#$"} | {"&": "&amp;", "<": "&lt;", ">": "&gt;", "@": "&#64;"}
)


def _cell(text: str) -> str:
    return "<br>".join(line.strip().translate(_ESCAPES) for line in text.splitlines())


def _text(value: dict) -> str:
    """Every text of a content, one per line."""
    lines = [f"{c}: {t}" for c, t in catalog.forms(value).items()]
    if "stringUnit" in value:
        lines.append(value["stringUnit"].get("value") or "")
    for name, node in value.get("substitutions", {}).items():
        lines += [f"{name}, {c}: {t}" for c, t in catalog.forms(node).items()]
    return "\n".join(lines or catalog.texts(value))


def _row(rel: str, key: str, entry: dict, locale: str, drafts: Drafts, unchecked: bool) -> str:
    en, value = catalog.english(key, entry), catalog.content(entry, locale)
    held = value is None and drafts.is_held(rel, key, locale, en)
    draft, back = drafts.checked(rel, key, locale, en, value)
    shown = value or draft
    cells = [
        _text(en),
        _text(shown) if shown else "(missing)",
        _text(back) if back else "(not checked)" if shown else "",
        "held" if held else UNCHECKED if unchecked and not shown else "",
    ]
    return "| " + " | ".join(map(_cell, cells)) + " |"


def write_report(repo, locale: str, unchecked=frozenset()) -> None:
    """docs/localization/high-risk-<locale>.md, from the catalogs and drafts.json.
    `unchecked` is the (catalog, key)s this run had no verdict for.

    Nothing is written while no key is high-risk."""
    repo = Path(repo)
    lists, drafts, sections = Lists(repo), Drafts.load(repo / project.DRAFTS), []
    for rel, strings in _catalogs(repo).items():
        keys = [k for k in sorted(strings) if lists.is_high(rel, k) and catalog.translatable(k, strings[k])]
        if keys:
            rows = [_row(rel, k, strings[k], locale, drafts, (rel, k) in unchecked) for k in keys]
            head = ["| English | Translation | Back-translation | Held |", "|---|---|---|---|"]
            sections.append("\n".join([f"## {rel}", "", *head, *rows]))
    if not sections:
        return
    title = (
        f"# High-risk strings: {locale}\n\n"
        "Written by `python3 -m localize.localize`. A held string stays in English; its row shows the draft that "
        "failed.\n\"unchecked, will be retried\" had no answer from the check: nothing is written, an outdated draft is "
        "removed, and the next run tries again.\n\"(not checked)\" is a person's value, or a draft from before its key was high-risk: run "
        f"`python3 -m localize.verify --locale {locale}`."
    )
    text = "\n\n".join([title, *sections]) + "\n"
    path = repo / "docs/localization" / f"high-risk-{locale}.md"
    if not path.exists() or path.read_text(encoding="utf-8") != text:
        project.write_text(path, text)

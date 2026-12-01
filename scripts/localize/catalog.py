"""Read, validate and write Xcode String Catalogs (.xcstrings).

A translation is passed around as its *content*: the catalog's own structure
for one language without the states. A plain string is
`{"stringUnit": {"value": "…"}}`.
"""
from __future__ import annotations

import json
import re
from collections import Counter
from pathlib import Path

from . import project

NEEDS_REVIEW = "needs_review"


# --- files -------------------------------------------------------------------


def load(path) -> dict:
    return json.loads(Path(path).read_text(encoding="utf-8"))


def _render(value, level: int) -> str:
    """One JSON value the way Xcode writes it: " : ", two spaces, and an empty
    container as an opening bracket, a blank line and a closing bracket."""
    if isinstance(value, dict):
        items = [f"{json.dumps(k, ensure_ascii=False)} : {_render(v, level + 1)}" for k, v in value.items()]
        brackets = "{}"
    elif isinstance(value, list):
        items = [_render(v, level + 1) for v in value]
        brackets = "[]"
    else:
        return json.dumps(value, ensure_ascii=False)
    pad = "  " * level
    if not items:
        return f"{brackets[0]}\n\n{pad}{brackets[1]}"
    body = ",\n".join(f"{pad}  {item}" for item in items)
    return f"{brackets[0]}\n{body}\n{pad}{brackets[1]}"


def save(path, data: dict) -> None:
    """Keys keep the order they were loaded in. Xcode writes no final newline;
    a hand-made catalog that has one keeps it."""
    path = Path(path)
    newline = "\n" if path.exists() and path.read_bytes().endswith(b"\n") else ""
    project.write_text(path, _render(data, 0) + newline)


# --- entries -----------------------------------------------------------------


def translatable(key: str, entry: dict) -> bool:
    return key != "" and entry.get("shouldTranslate") is not False and entry.get("extractionState") != "stale"


def _map_units(node, change):
    """A copy of a localization with `change` applied to each stringUnit and stringSet."""
    if isinstance(node, dict):
        return {
            k: change(v) if k in ("stringUnit", "stringSet") and isinstance(v, dict) else _map_units(v, change)
            for k, v in node.items()
        }
    return node


def _units(node):
    if isinstance(node, dict):
        for k, v in node.items():
            if k in ("stringUnit", "stringSet") and isinstance(v, dict):
                yield v
            else:
                yield from _units(v)


def _filled(unit: dict) -> bool:
    return bool(unit.get("value")) or any(unit.get("values") or [])


def content(entry: dict, locale: str) -> dict | None:
    """The locale's values without their states, or None when it has no text."""
    localization = entry.get("localizations", {}).get(locale)
    if not localization or not any(_filled(u) for u in _units(localization)):
        return None
    return _map_units(localization, lambda unit: {k: v for k, v in unit.items() if k != "state"})


def english(key: str, entry: dict) -> dict:
    """The English content: the explicit one, else the key itself."""
    return content(entry, project.SOURCE) or {"stringUnit": {"value": key}}


def states(entry: dict, locale: str) -> set:
    return {u.get("state") for u in _units(entry.get("localizations", {}).get(locale, {}))}


def kind(value: dict) -> str | None:
    """plain, plural, substitutions or phrases; None for a shape the script can't write."""
    keys = set(value)
    if keys == {"stringUnit"}:
        return "plain"
    if keys == {"stringSet"}:
        return "phrases"
    if keys == {"stringUnit", "substitutions"}:
        return "substitutions"
    if keys == {"variations"} and set(value["variations"]) == {"plural"}:
        return "plural"
    return None


def forms(node: dict) -> dict:
    """`{category: text}` of a plural, or of one substitution."""
    plural = node.get("variations", {}).get("plural", {})
    return {c: f.get("stringUnit", {}).get("value") for c, f in plural.items()}


def complete(value: dict, locale: str) -> bool:
    """Whether every text is there, with each plural category the language needs."""
    def walk(node):
        if not isinstance(node, dict):
            return True
        if "plural" in node and not set(project.required_categories(locale)) <= set(node["plural"]):
            return False
        return all(walk(v) for v in node.values())

    return walk(value) and all(_filled(u) for u in _units(value))


def _sorted(node):
    return {k: _sorted(node[k]) for k in sorted(node)} if isinstance(node, dict) else node


def _insert(target: dict, key: str, value) -> None:
    """Set a key, putting a new one before the first that sorts after it, as Xcode does."""
    if key not in target:
        later = [(k, target.pop(k)) for k in list(target) if k > key]
        target[key] = value
        target.update(later)
    else:
        target[key] = value


def write(entry: dict, locale: str, value: dict) -> None:
    """Put a draft into an entry, every unit marked needs_review."""
    if "localizations" not in entry:
        _insert(entry, "localizations", {})
    draft = _map_units(value, lambda unit: {**unit, "state": NEEDS_REVIEW})
    _insert(entry["localizations"], locale, _sorted(draft))


# --- validation --------------------------------------------------------------

# No space flag: "5 % de" is a percent sign and a word, never a specifier.
_TOKEN = re.compile(
    r"%%"
    r"|%\#@(?P<name>\w+)@"
    r"|(?P<arg>%arg)"
    r"|%(?P<position>\d+\$)?(?P<type>[-+0#]*\d*(?:\.\d+)?(?:hh|h|ll|l|q|z|t|j)?[@dDiuUxXoOfFeEgGcCsSp])"
    r"|(?P<stray>%)"
)
_VARIABLE = re.compile(r"\$\{[^}]*\}")
_FULL_WIDTH = "％"
_CODE = re.compile(r"`[^`]*`")
_APP_NAME = "${applicationName}"


def without_placeholders(text: str) -> str:
    return _TOKEN.sub(" ", text)


class _Text:
    """What has to survive translation in one text."""

    def __init__(self, text: str):
        self.placeholders = Counter()
        self.doubled = self.stray = 0
        self.full_width = text.count(_FULL_WIDTH)
        self.numbered = self.unnumbered = 0
        self.order = []  # placeholders and substitutions as they come
        for match in _TOKEN.finditer(text):
            if match["name"] or match["type"]:
                self.order.append(match[0])
            if match["name"]:
                self.placeholders[f"%#@{match['name']}@"] += 1
            elif match["arg"]:
                self.placeholders["%arg"] += 1
            elif match["type"]:
                if match["position"]:
                    self.numbered += 1
                    position = match["position"]
                else:  # the n-th unnumbered placeholder takes the n-th argument
                    self.unnumbered += 1
                    position = f"{self.unnumbered}$"
                self.placeholders[f"%{position}{match['type']}"] += 1
            elif match["stray"]:
                self.stray += 1
            else:
                self.doubled += 1


def _list(counter: Counter) -> str:
    return " ".join(sorted(counter.elements())) or "none"


def _percent_differs(en: _Text, tr: _Text) -> bool:
    """The same number of percent signs. A sign may become the full-width one,
    which printf ignores, but never change between doubled and single."""
    if en.doubled + en.stray + en.full_width != tr.doubled + tr.stray + tr.full_width:
        return True
    if tr.doubled > en.doubled or tr.stray > en.stray:
        return True
    formatted = bool(en.placeholders) or en.doubled > 0
    return formatted and tr.stray > 0  # printf would read it


def _text_reason(source: str, text) -> str | None:
    if not isinstance(text, str) or not text.strip():
        return "empty"
    en, tr = _Text(source), _Text(text)
    if tr.numbered and tr.unnumbered:
        return "mixes numbered and unnumbered placeholders"
    if en.placeholders != tr.placeholders:
        return f"placeholders differ: {_list(en.placeholders)} became {_list(tr.placeholders)}"
    if _percent_differs(en, tr):
        return "percent signs differ"
    if Counter(_VARIABLE.findall(source)) != Counter(_VARIABLE.findall(text)):
        return "${…} variables differ"
    if source.count("**") != text.count("**"):
        return "emphasis (**) differs"
    if Counter(_CODE.findall(source)) != Counter(_CODE.findall(text)):
        return "code in backquotes differs"
    return None


def _forms_reason(source: dict, node: dict, locale: str) -> str | None:
    """Each form is held to the English form of its category, or to `other`
    where English has no such category (the Spanish `many`)."""
    needed = project.required_categories(locale)
    en, tr = forms(source), forms(node)
    absent = [c for c in needed if c not in tr]
    if absent:
        return f"plural forms missing: {', '.join(absent)}"
    extra = sorted(set(tr) - set(needed))
    if extra:
        return f"unexpected plural forms: {', '.join(extra)}"
    for category in needed:
        reason = _text_reason(en.get(category) or en.get("other") or "", tr[category])
        if reason:
            return f"{category}: {reason}"
    return None


def _substitutions_reason(source: dict, translation: dict, locale: str) -> str | None:
    sentence, text = source["stringUnit"]["value"], translation["stringUnit"].get("value")
    en, tr = source["substitutions"], translation["substitutions"]
    if set(en) != set(tr):
        return f"substitutions differ: {', '.join(sorted(en))} became {', '.join(sorted(tr)) or 'none'}"
    reason = _text_reason(sentence, text)
    if reason:
        return reason
    # %#@name@ takes an argument too, so unnumbered placeholders can't be told
    # apart by counting them alone.
    if _Text(sentence).numbered and _Text(text).unnumbered:
        return "placeholder positions are missing"
    if _Text(sentence).unnumbered and _Text(sentence).order != _Text(text).order:
        return "order of unnumbered placeholders differs"
    for name in sorted(en):
        for field in ("argNum", "formatSpecifier"):
            if en[name].get(field) != tr[name].get(field):
                return f"{name}: {field} differs"
        reason = _forms_reason(en[name], tr[name], locale)
        if reason:
            return f"{name}: {reason}"
    return None


def _phrases_reason(source: list, values) -> str | None:
    if not values or not isinstance(values, list) or any(not isinstance(v, str) or not v.strip() for v in values):
        return "empty"
    for value in values:
        if _APP_NAME not in value:
            return f"phrase without {_APP_NAME}: {value!r}"
    en = {v for phrase in source for v in _VARIABLE.findall(phrase)}
    tr = {v for phrase in values for v in _VARIABLE.findall(phrase)}
    if en - tr:
        return f"no phrase has {', '.join(sorted(en - tr))}"
    if tr - en:
        return f"unexpected {', '.join(sorted(tr - en))}"
    return None


def validate(source: dict, translation: dict, locale: str) -> str | None:
    """Why a translation must not be written, or None. Both are contents."""
    try:
        return _reason(source, translation, locale)
    except (AttributeError, KeyError, TypeError):
        return "malformed"


def _reason(source: dict, translation: dict, locale: str) -> str | None:
    if not any(_filled(u) for u in _units(translation)):
        return "empty"
    shape = kind(source)
    if shape is None or kind(translation) != shape:
        return f"wrong shape: English is {shape}, the translation is {kind(translation)}"
    if shape == "plain":
        return _text_reason(source["stringUnit"]["value"], translation["stringUnit"].get("value"))
    if shape == "plural":
        return _forms_reason(source, translation, locale)
    if shape == "phrases":
        return _phrases_reason(source["stringSet"]["values"], translation["stringSet"].get("values"))
    return _substitutions_reason(source, translation, locale)


# --- warnings ----------------------------------------------------------------


def texts(value: dict) -> list[str]:
    out = []
    for unit in _units(value):
        out += [unit["value"]] if unit.get("value") else list(unit.get("values") or [])
    return out


def _pairs(source: dict, translation: dict):
    """(English, translation) for each text of a valid translation."""
    def of_forms(en, tr):
        en = forms(en)
        return [(en.get(c) or en.get("other") or "", text) for c, text in forms(tr).items()]

    shape = kind(source)
    if shape == "phrases":
        longest = max(texts(source), key=len)
        return [(text if text in texts(source) else longest, text) for text in texts(translation)]
    if shape == "plural":
        return of_forms(source, translation)
    pairs = [(source["stringUnit"]["value"], translation["stringUnit"]["value"])]
    for name, node in translation.get("substitutions", {}).items():
        pairs += of_forms(source["substitutions"][name], node)
    return pairs


def _has_words(text: str) -> bool:
    bare = _VARIABLE.sub("", _TOKEN.sub("", text))
    return any(c.isalpha() for c in bare)


def warnings(source: dict, translation: dict, terms) -> list[str]:
    """What to read again in a translation that is written anyway."""
    out = []
    pairs = _pairs(source, translation)
    if any(en == tr and _has_words(en) for en, tr in pairs):
        out.append("identical to the English")
    if any(len(tr) > 1.5 * len(en) for en, tr in pairs):
        out.append("over 1.5 times the length of the English")
    en, tr = "\n".join(texts(source)), "\n".join(texts(translation)).casefold()
    for term, required in terms:
        if re.search(rf"(?<!\w){re.escape(term)}(?:s|es)?(?!\w)", en, re.IGNORECASE) and required.casefold() not in tr:
            out.append(f"glossary: {term!r} without {required!r}")
    return out

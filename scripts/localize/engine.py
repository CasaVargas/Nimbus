"""Translation engines. The pipeline knows only the `Engine` protocol."""
from __future__ import annotations

import contextlib
import json
import os
import re
import sys
from collections import Counter
from typing import Protocol

from . import catalog, project

# locale: (name, register)
LANGUAGES = {
    "es": ("neutral Spanish, for Spain and Latin America", "Informal: address the reader as tú."),
    "fr": ("French", "Address the reader as vous."),
    "ja": ("Japanese", "Polite です/ます style."),
    "zh-Hans": ("Simplified Chinese", "Use neutral written Chinese."),
    "pt-BR": ("Brazilian Portuguese", "Informal: address the reader as você."),
}

_CATEGORIES = ["one", "many", "other"]


# Also the languages that are only read back, never drafted.
_READ = {**{locale: name for locale, (name, _) in LANGUAGES.items()}, "de": "German"}


class EngineError(Exception):
    """The engine can't go on (credentials, credit, network). Stops the run."""


class Engine(Protocol):
    """Contents are catalog contents (see catalog.py). Each answer is keyed by
    the item's `key`; an item without an answer is left as it was."""

    def translate(self, locale: str, items: list[dict]) -> dict[str, dict]:
        """items: {"key", "comment", "source": content, "categories": [...]}"""

    def back_translate(self, locale: str, items: list[dict]) -> dict[str, dict]:
        """items: {"key", "translation": content}. The engine never sees the key."""

    def judge(self, items: list[dict]) -> dict[str, bool]:
        """items: {"key", "source": content, "back_translation": content}.
        True when the meaning survived."""


def _object(properties: dict, required: list[str]) -> dict:
    return {"type": "object", "properties": properties, "required": required, "additionalProperties": False}


def _array(items: dict) -> dict:
    return {"type": "array", "items": items}


_STRING = {"type": "string"}
_FORMS = _object({c: _STRING for c in _CATEGORIES}, [])
_TEXTS_SCHEMA = _object({
    "translations": _array(_object({
        "id": {"type": "integer"},
        "text": _STRING,
        "forms": _FORMS,
        "substitutions": _array(_object({"name": _STRING, "forms": _FORMS}, ["name", "forms"])),
        "phrases": _array(_STRING),
    }, ["id"])),
}, ["translations"])
_JUDGE_SCHEMA = _object({
    "results": _array(_object({"id": {"type": "integer"}, "same_meaning": {"type": "boolean"}}, ["id", "same_meaning"])),
}, ["results"])

_SHAPES = (
    "Answer every item once, by its `id`, in the fields it came with:\n"
    "- `text`: one string.\n"
    "- `forms`: a plural. Answer one text per category in `categories`.\n"
    "- `text` with `substitutions`: a sentence with several counts. `%#@name@` in the sentence is replaced by "
    "that substitution's form. Use each `%#@name@` in the sentence exactly once, and answer every substitution "
    "by its name with one form per category in `categories`. `%arg` in a form prints the number.\n"
    "- `phrases`: ways to say one command to Siri. Answer one or more, each with ${applicationName}.\n"
    "Keep every placeholder (%@, %lld, %1$@, %arg, %#@name@, ${name}) with its exact spelling. Numbered "
    "placeholders may change order; number them all when you reorder unnumbered ones. %% is a percent sign and "
    "stays doubled. A form prints the number wherever its English form does. Keep **bold** and `code` marks."
)


def system_prompt(locale: str, glossary: str) -> str:
    name, register = LANGUAGES[locale]
    prompt = (
        f"You translate the interface of Nimbus, a macOS cloud storage manager, from English into {name}. "
        "Nimbus connects cloud services through rclone and shows them in Finder; people browse, transfer, back "
        "up, mount and share files with it.\n"
        f"{register} Use the words macOS uses in this language, and keep labels short enough for buttons and menus.\n"
        "Product and provider names stay as they are: Nimbus, rclone, Finder, Google Drive and the rest. "
        "Keep file names, URLs, commands and option names unchanged.\n"
        "`comment` says where a text appears and what its placeholders are. Be exact about what is deleted, "
        "replaced or kept.\n"
        f"{_SHAPES}"
    )
    if glossary.strip():
        prompt += f"\n\nUse this glossary's translations:\n\n{glossary.strip()}"
    return prompt


def _back_prompt(locale: str) -> str:
    return (
        f"You translate interface text from {_READ[locale]} into English, literally. Say exactly what "
        "the text says, even when it is odd or unclear; don't improve it and don't guess what was meant.\n" + _SHAPES
    )


_JUDGE_PROMPT = (
    "Each item has two versions of a text from the interface of Nimbus, an app that manages people's files and "
    "clouds: `a` is the original, and `b` was translated to another language and back. Do they mean the same? "
    "Set same_meaning to true only if they do. Look in particular at:\n"
    "- what is deleted, kept, replaced, moved, freed, shared, encrypted or locked;\n"
    "- who does it, and which side it happens to (this Mac or the cloud, source or destination);\n"
    "- whether it can be undone, and when and under which conditions it happens;\n"
    "- negations and limits;\n"
    "- what a password is for and what is lost without it;\n"
    "- what a button or a choice does.\n"
    "Wording, style and tone don't matter.\n"
    "A version has a `text`, plural `forms`, a `text` with `substitutions`, or `phrases`. The languages have "
    "different plural categories: compare each form of `b` with the closest English form of `a`, `many` with "
    "`other` for example, and each substitution with the one of its name. Compare phrases as ways to ask for one "
    "thing. Any wrong form makes the whole item false. Placeholders must stand for the same things. "
    "If unsure, answer false."
)


def _redact(text: str) -> str:
    for name in ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN"):
        secret = os.environ.get(name, "").strip()
        if secret:
            text = text.replace(secret, "[redacted]")
    return re.sub(r"sk-ant-[\w-]+", "[redacted]", text)


def _outgoing(content: dict) -> dict:
    """A content as the model sees it."""
    out = {}
    if "stringUnit" in content:
        out["text"] = content["stringUnit"]["value"]
    if "variations" in content:
        out["forms"] = catalog.forms(content)
    if "substitutions" in content:
        out["substitutions"] = [{"name": n, "forms": catalog.forms(s)} for n, s in content["substitutions"].items()]
    if "stringSet" in content:
        out["phrases"] = content["stringSet"]["values"]
    return out


def _plural(forms: dict, categories: list[str]) -> dict:
    kept = {c: {"stringUnit": {"value": forms[c]}} for c in categories if c in forms}
    return {"variations": {"plural": kept}}


def _incoming(source: dict, answer: dict, categories: list[str]) -> dict:
    """The model's answer as a content. What is not language (argNum,
    formatSpecifier) comes from the source; validation judges the rest."""
    shape = catalog.kind(source)
    if shape == "phrases":
        return {"stringSet": {"values": answer.get("phrases", [])}}
    if shape == "plural":
        return _plural(answer.get("forms", {}), categories)
    out = {"stringUnit": {"value": answer.get("text", "")}}
    if shape == "substitutions":
        out["substitutions"] = {}
        for sub in answer.get("substitutions", []):
            if sub["name"] in out["substitutions"]:
                raise TypeError("a substitution answered twice")
            fixed = {k: v for k, v in source["substitutions"].get(sub["name"], {}).items() if k != "variations"}
            out["substitutions"][sub["name"]] = {**fixed, **_plural(sub["forms"], categories)}
    return out


def _once(pairs):
    out = dict(pairs)
    if len(out) != len(pairs):  # the last would win
        raise ValueError("a field given twice")
    return out


def _contents(answers: dict, items: list, field: str, categories: list) -> dict:
    """The answers by key; a malformed one is no answer."""
    out = {}
    for n, answer in answers.items():
        with contextlib.suppress(AttributeError, KeyError, TypeError):
            out[items[n]["key"]] = _incoming(items[n][field], answer, categories[n])
    return out


def _categories_of(content: dict) -> list[str]:
    found = set(catalog.forms(content))
    for sub in content.get("substitutions", {}).values():
        found |= set(catalog.forms(sub))
    return [c for c in _CATEGORIES if c in found]


class ClaudeEngine:
    """Items go out with numbers instead of keys: shorter, nothing to misspell,
    and the key is the English, which a back-translation must not see."""

    def __init__(self, model: str = "claude-sonnet-5-5", client=None, repo=project.REPO):
        if client is None:
            try:
                import anthropic  # only here, so nothing else needs the SDK
            except ImportError:
                raise EngineError("the anthropic package is not installed: pip install anthropic") from None
            try:
                client = anthropic.Anthropic()
            except Exception as error:  # noqa: BLE001
                raise EngineError(f"{type(error).__name__}: {_redact(str(error))}") from None
        self.client = client
        self.model = model
        self.repo = repo

    def translate(self, locale, items):
        payload = [
            {"id": n, "comment": item["comment"], "categories": item["categories"], **_outgoing(item["source"])}
            for n, item in enumerate(items)
        ]
        prompt = system_prompt(locale, project.glossary(self.repo, locale))
        answers = self._ask(f"{locale} batch", prompt, payload, _TEXTS_SCHEMA, "translations")
        return _contents(answers, items, "source", [item["categories"] for item in items])

    def back_translate(self, locale, items):
        categories = [_categories_of(item["translation"]) for item in items]
        payload = [
            {"id": n, "categories": categories[n], **_outgoing(item["translation"])} for n, item in enumerate(items)
        ]
        answers = self._ask(f"{locale} back-translation", _back_prompt(locale), payload, _TEXTS_SCHEMA, "translations")
        return _contents(answers, items, "translation", categories)

    def judge(self, items):
        payload = [
            {"id": n, "a": _outgoing(item["source"]), "b": _outgoing(item["back_translation"])}
            for n, item in enumerate(items)
        ]
        answers = self._ask("judge batch", _JUDGE_PROMPT, payload, _JUDGE_SCHEMA, "results")
        # Anything but a boolean is no answer, not a no.
        return {items[n]["key"]: a["same_meaning"] for n, a in answers.items() if type(a.get("same_meaning")) is bool}

    def _ask(self, what: str, system: str, payload: list, schema: dict, field: str) -> dict[int, dict]:
        """The answers by item number. A refusal, a cut-off or an unreadable
        answer is {} with a warning; an API error stops the run."""
        try:
            response = self.client.messages.create(
                model=self.model,
                max_tokens=16000,
                system=system,
                messages=[{"role": "user", "content": json.dumps({"items": payload}, ensure_ascii=False)}],
                output_config={"format": {"type": "json_schema", "schema": schema}, "effort": "low"},
            )
        except Exception as error:  # noqa: BLE001
            # The message can quote a malformed key, and so would a chained traceback.
            raise EngineError(f"{type(error).__name__}: {_redact(str(error))}") from None

        def dropped(why):
            print(f"{what}: {why}; {len(payload)} keys left missing", file=sys.stderr)
            return {}

        if response.stop_reason != "end_turn":
            return dropped(f"stopped with {response.stop_reason}")
        text = next((b.text for b in response.content if b.type == "text"), None)
        if text is None:
            return dropped("no text in the answer")
        try:
            answers = json.loads(text, object_pairs_hook=_once)[field]
            if any(type(a["id"]) is not int for a in answers):  # 0.0 and false are item 0 to Python
                return dropped("unreadable answer")
            found = [a for a in answers if 0 <= a["id"] < len(payload)]
            # Two answers to one item are no answer: they could contradict each other.
            times = Counter(a["id"] for a in found)
            return {a["id"]: a for a in found if times[a["id"]] == 1}
        except (ValueError, KeyError, TypeError):
            return dropped("unreadable answer")

#!/usr/bin/env python3
"""Find user-visible text that bypasses the String Catalogs.

A finding is a Swift string literal of two or more words (an interpolation
counts as one, and one must be a plain word of 2+ letters) that is not a key
of any String Catalog. Literals in comments, logger/print calls, arguments of
contains/hasPrefix/hasSuffix/range (matching machine text), the `comment:`
argument of String(localized:) (a note to translators), date-format
patterns, JSON fixtures, #Preview bodies, Views/Debug and Perf are not scanned.

  scripts/lint-unlocalized.py [--root DIR] [--write-baseline]

Two files next to this script hold the known findings, one `path:literal` per
line (the literal as written in source, a multi-line one joined by `\\n`; no
line numbers, so unrelated edits don't move them):

  lint-unlocalized-allow.txt     intentionally not localized; every line ends
                                 with `  # reason`
  lint-unlocalized-baseline.txt  text still to be localized (shrinks over time)

Exit 1 on a finding in neither file, or on an entry matching nothing.
"""
import argparse
import bisect
import json
import re
import sys
from pathlib import Path

SCAN_DIRS = [
    "Nimbus/Nimbus",
    "Nimbus/Shared",
    "Nimbus/FileProviderExtension",
    "Nimbus/ShareExtension",
]
SKIP_PATH_PARTS = ("/Views/Debug/", "/Perf/")
ALLOW_FILE = "scripts/lint-unlocalized-allow.txt"
BASELINE_FILE = "scripts/lint-unlocalized-baseline.txt"

# Callees whose arguments are developer-facing.
SKIP_CALLEE = re.compile(
    r"(?i)(^|\.)(logger|log|os_log|print|debugPrint|NSLog)(\.|$)|^#Preview$"
    # Arguments that only match against machine text (rclone errors, prefixes).
    r"|\.(contains|hasPrefix|hasSuffix|localizedCaseInsensitiveContains|range)$"
)
# Machine text, not words: DateFormatter patterns and JSON fixtures.
DATE_PATTERN = re.compile(r"[yMdHhmsSEaZz'\-:./ ]+")
DATE_FIELDS = re.compile(r"yyyy|MM|dd|HH|mm")
JSON_KEY = re.compile(r'"\w+"\s*:\s')
CALLEE_BEFORE_PAREN = re.compile(r"(\.?#?[A-Za-z_]\w*(?:\s*[?!]?\.[A-Za-z_]\w*)*)\s*[?!]?\s*$")
IDENT_CHAR = re.compile(r"[A-Za-z0-9_]")
COMMENT_LABEL = re.compile(r"\bcomment:\s*$")
SPEC = r"(?:\$\{\w+\}|%(?:\d+\$)?[-+# 0]*\d*(?:\.\d+)?(?:hh|h|ll|l|q|z|t|j|L)?[@dDiuUxXoOfeEgGaAcCsSpF])"
PUNCT = ".,:;!?…“”\"'()[]"
INTERP = "\x00"  # stands for one \(...) in decoded text


class Literal:
    def __init__(self, line, raw, marked):
        self.line = line
        self.raw = raw        # as in source, multi-line joined by \n
        self.marked = marked  # same, with INTERP in place of each interpolation


class Scanner:
    """Walks Swift source: comments, nested/raw/multi-line strings, interpolations."""

    def __init__(self, src):
        self.s = src
        self.n = len(src)
        self.i = 0
        self.stack = []  # frames: skip flag per open ( or {
        self.literals = []
        self.preview_level = None
        self.line_starts = [0] + [m.end() for m in re.finditer("\n", src)]

    def line_at(self, pos):
        return bisect.bisect_right(self.line_starts, pos)

    def skipping(self):
        return any(self.stack)

    def scan(self):
        self.code(None)
        return self.literals

    def callee_before(self, pos):
        """The call chain before the `(` at pos, e.g. `Self.logger.error`. A
        chain that continues an earlier call (`Logger(...)` then a line
        starting `.error(`) is prefixed with that call's callee."""
        lo = max(0, pos - 120)
        m = CALLEE_BEFORE_PAREN.search(self.s[lo:pos])
        if not m:
            return ""
        chain = m.group(1)
        if not chain.startswith("."):
            return chain
        lead = self.s[:lo + m.start(1)].rstrip()
        if not lead.endswith(")"):
            return chain
        depth, j = 0, len(lead) - 1
        while j >= 0:
            depth += {")": 1, "(": -1}.get(lead[j], 0)
            if depth == 0:
                break
            j -= 1
        return self.callee_before(j) + chain if j > 0 else chain

    def code(self, stop_len):
        """Scan code; inside an interpolation, return once its frame is popped
        (the stack is shorter than `stop_len`)."""
        s, n = self.s, self.n
        while self.i < n:
            c = s[self.i]
            if c == "/" and s.startswith("//", self.i):
                j = s.find("\n", self.i)
                self.i = n if j < 0 else j
            elif c == "/" and s.startswith("/*", self.i):
                self.block_comment()
            elif c == '"' or (c == "#" and re.match(r'#+"', s[self.i:self.i + 40])):
                self.string()
            elif c == "#" and s.startswith("#Preview", self.i) and not IDENT_CHAR.match(s[self.i + 8:self.i + 9] or " "):
                self.preview_level = len(self.stack)
                self.i += 8
            elif c == "(":
                self.stack.append(bool(SKIP_CALLEE.search(self.callee_before(self.i))) or self.preview_paren())
                self.i += 1
            elif c == "{":
                preview = self.preview_level == len(self.stack)
                if preview:
                    self.preview_level = None
                self.stack.append(preview)
                self.i += 1
            elif c in ")}":
                if self.stack:
                    self.stack.pop()
                self.i += 1
                if stop_len is not None and len(self.stack) < stop_len:
                    return
            else:
                self.i += 1

    def preview_paren(self):
        return self.preview_level == len(self.stack) and self.s[self.i - 8:self.i] == "#Preview"

    def block_comment(self):
        depth = 0
        s = self.s
        while self.i < self.n:
            if s.startswith("/*", self.i):
                depth += 1
                self.i += 2
            elif s.startswith("*/", self.i):
                depth -= 1
                self.i += 2
                if depth == 0:
                    return
            else:
                self.i += 1

    def string(self):
        s, n = self.s, self.n
        start = self.i
        hashes = 0
        while s[self.i] == "#":
            hashes += 1
            self.i += 1
        multi = s.startswith('"""', self.i)
        self.i += 3 if multi else 1
        body_start = self.i
        close = ('"""' if multi else '"') + "#" * hashes
        esc = "\\" + "#" * hashes
        marked = []
        raw = []  # source text, interpolations kept verbatim
        while self.i < n:
            if s.startswith(close, self.i):
                break
            if s.startswith(esc, self.i):
                after = self.i + len(esc)
                if s.startswith("(", after):
                    istart = self.i
                    self.i = after + 1
                    self.stack.append(False)
                    self.code(len(self.stack))
                    raw.append(s[istart:self.i])
                    marked.append(INTERP)
                    continue
                if s.startswith("u{", after):
                    j = s.find("}", after)
                    j = n if j < 0 else j + 1
                else:
                    j = min(n, after + 1)
                raw.append(s[self.i:j])
                marked.append(s[self.i:j])
                self.i = j
                continue
            if not multi and s[self.i] == "\n":
                return  # unterminated: not a string after all
            raw.append(s[self.i])
            marked.append(s[self.i])
            self.i += 1
        end_pos = self.i
        self.i += len(close)
        raw, marked = "".join(raw), "".join(marked)
        if multi:
            raw, marked = dedent(raw, s, body_start, end_pos), dedent(marked, s, body_start, end_pos)
        # `comment:` is a note to translators, never shown.
        if not self.skipping() and not COMMENT_LABEL.search(s[max(0, start - 20):start]):
            self.literals.append(Literal(self.line_at(start), raw.replace("\n", "\\n"), marked))


def dedent(text, src, body_start, end_pos):
    """Swift multi-line strings: drop the first newline, the last line's
    newline, and the closing delimiter's indentation from every line."""
    line_start = src.rfind("\n", 0, end_pos) + 1
    indent = src[line_start:end_pos]
    if indent.strip():
        indent = ""
    if text.startswith("\n"):
        text = text[1:]
    lines = text.split("\n")
    if lines and lines[-1].strip() == "":
        lines = lines[:-1]
    return "\n".join(l[len(indent):] if l.startswith(indent) else l.lstrip() for l in lines)


SIMPLE_ESCAPES = {"n": "\n", "t": "\t", "r": "\r", "0": "\0", '"': '"', "'": "'", "\\": "\\"}


def decode(marked):
    """Resolve escapes; line continuations vanish."""
    out, i = [], 0
    while i < len(marked):
        c = marked[i]
        if c == "\\" and i + 1 < len(marked):
            nxt = marked[i + 1]
            if nxt == "u" and marked.startswith("{", i + 2):
                j = marked.find("}", i)
                try:
                    out.append(chr(int(marked[i + 3:j], 16)))
                    i = j + 1
                    continue
                except ValueError:
                    pass
            if nxt in SIMPLE_ESCAPES:
                out.append(SIMPLE_ESCAPES[nxt])
                i += 2
                continue
            if nxt == "\n":
                i += 2
                continue
        out.append(c)
        i += 1
    return "".join(out)


class Catalogs:
    def __init__(self, root):
        self.plain = set()
        self.formatted = []  # keys containing %
        for path in sorted((root / "Nimbus").rglob("*.xcstrings")):
            rel = path.relative_to(root / "Nimbus").parts
            if rel[0] == "build":
                continue
            try:
                keys = json.loads(path.read_text()).get("strings", {})
            except (OSError, ValueError):
                continue
            for k, entry in keys.items():
                # App Shortcuts: one key holds every phrase of a shortcut as a stringSet.
                names = [k]
                for localization in (entry.get("localizations") or {}).values():
                    names.extend((localization.get("stringSet") or {}).get("values", []))
                for name in names:
                    self.plain.add(name)
                    if "%" in name or "${" in name:
                        self.formatted.append(name)

    def contains(self, text):
        if INTERP not in text:
            return text in self.plain or text.replace("%", "%%") in self.plain
        pattern = re.compile(
            "".join(SPEC if p == INTERP else re.escape(p.replace("%", "%%")) for p in re.split(f"({INTERP})", text) if p)
        )
        return any(pattern.fullmatch(k) for k in self.formatted)


WORD = re.compile(r"[^\W\d_]{2,}")


def is_finding(lit, catalogs):
    """Two or more whitespace-separated tokens (an interpolation is one), at
    least one a plain word of two or more letters, not a catalog key."""
    text = decode(lit.marked)
    tokens = text.split()
    if DATE_PATTERN.fullmatch(text) and DATE_FIELDS.search(text):
        return False
    if JSON_KEY.search(text):
        return False
    if len(tokens) < 2:
        return False
    if not any(WORD.fullmatch(tok.strip(PUNCT)) for tok in tokens):
        return False
    return not catalogs.contains(text)


def scan_findings(root):
    catalogs = Catalogs(root)
    findings = []  # (relpath, line, literal)
    for d in SCAN_DIRS:
        base = root / d
        if not base.is_dir():
            continue
        for path in sorted(base.rglob("*.swift")):
            rel = path.relative_to(root).as_posix()
            if any(part in "/" + rel for part in SKIP_PATH_PARTS):
                continue
            try:
                src = path.read_text()
            except (OSError, UnicodeDecodeError):
                continue
            for lit in Scanner(src).scan():
                if is_finding(lit, catalogs):
                    findings.append((rel, lit.line, lit.raw))
    return findings


def read_entries(path, need_reason):
    """-> (entries: set of 'path:literal', problems: list of messages)."""
    entries, problems = set(), []
    if not path.exists():
        return entries, problems
    for no, line in enumerate(path.read_text().splitlines(), 1):
        if not line.strip() or line.startswith("# "):
            continue
        if need_reason:
            body, sep, reason = line.rpartition("  # ")
            if not sep or not reason.strip():
                if line.endswith("  #") and not sep:
                    body, reason = line[:-3], ""
                else:
                    body, reason = line, ""
                problems.append(f"{path.name}:{no}: allowlist entry needs a reason (`  # reason`): {line}")
                continue
            line = body
        entries.add(line)
    return entries, problems


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--root", default=str(Path(__file__).resolve().parents[1]))
    ap.add_argument("--write-baseline", action="store_true",
                    help="rewrite the baseline from the current tree (minus the allowlist)")
    args = ap.parse_args(argv)
    root = Path(args.root)
    allow_path, base_path = root / ALLOW_FILE, root / BASELINE_FILE

    findings = scan_findings(root)
    keys = {f"{rel}:{lit}" for rel, _, lit in findings}
    allow, problems = read_entries(allow_path, need_reason=True)
    allow_keys = {a.rsplit("  # ", 1)[0] for a in allow}

    if args.write_baseline:
        base_path.parent.mkdir(parents=True, exist_ok=True)
        lines = sorted(keys - allow_keys)
        base_path.write_text("".join(l + "\n" for l in lines))
        for p in problems:
            print(p)
        print(f"Wrote {len(lines)} entries to {BASELINE_FILE}")
        return 1 if problems else 0

    base, _ = read_entries(base_path, need_reason=False)
    out = list(problems)
    for rel, line, lit in findings:
        if f"{rel}:{lit}" not in base and f"{rel}:{lit}" not in allow_keys:
            out.append(f"{rel}:{line}: {lit}")
    for name, entries in ((ALLOW_FILE, allow_keys), (BASELINE_FILE, base)):
        for e in sorted(entries - keys):
            out.append(f"{name}: stale entry (matches nothing): {e}")
    if out:
        print("\n".join(out))
        print("\nText that reaches the UI belongs in a String Catalog (use LocalizedStringKey /"
              " String(localized:)).\nIf it is intentionally not localized, add `path:literal  # reason`"
              f" to {ALLOW_FILE}.\nStale entries: delete them (or --write-baseline for the baseline).")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

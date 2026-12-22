#!/usr/bin/env python3
"""Audit apps/flutter/lib for hardcoded user-visible strings.

Scans lib/**/*.dart (excluding localized string tables and generated files)
and flags hardcoded English strings passed directly to Text('...'),
tooltip: '...', semanticsLabel: '...' or hintText: '...'.

Allowed:
- The proper noun 'Vehicoule'
- Pure punctuation / interpolation-only strings (e.g. 'v${version}', '${x}')
- Empty strings
- Single non-word characters (e.g. '•', '—')

Run with:
    python3 -m unittest discover -s apps/flutter/test -p 'localization_audit_test.py'
"""

import re
import unittest
from pathlib import Path

FLUTTER_LIB = Path(__file__).resolve().parents[1] / "lib"

EXCLUDED_FILES = {
    "strings.dart",
    "playback.g.dart",
    "explore/debug_catalog.dart",
}

PATTERNS = [
    ("Text", re.compile(r"(?<![A-Za-z_])(?:Selectable)?Text\s*\(\s*")),
    ("tooltip", re.compile(r"\btooltip:\s*")),
    ("semanticsLabel", re.compile(r"\bsemanticsLabel:\s*")),
    ("hintText", re.compile(r"\bhintText:\s*")),
    ("labelText", re.compile(r"\blabelText:\s*")),
    ("helperText", re.compile(r"\bhelperText:\s*")),
    ("errorText", re.compile(r"\berrorText:\s*")),
    ("Tooltip.message", re.compile(r"\bTooltip\s*\([^)]*\bmessage:\s*", re.DOTALL)),
    ("Semantics.label", re.compile(r"\bSemantics\s*\([^)]*\blabel:\s*", re.DOTALL)),
]

ALLOWED_PROPER_NOUNS = {"Vehicoule"}


def _strip_line_comments(source):
    """Blank out // line comments (outside strings) while preserving line numbers."""
    out = []
    i = 0
    n = len(source)
    in_quote = None
    is_raw = False
    while i < n:
        c = source[i]
        if in_quote is not None:
            out.append(c)
            if not is_raw and c == "\\" and i + 1 < n:
                out.append(source[i + 1])
                i += 2
                continue
            if source.startswith(in_quote, i):
                for _ in range(len(in_quote) - 1):
                    i += 1
                    out.append(source[i])
                in_quote = None
                is_raw = False
            i += 1
        elif c == "/" and i + 1 < n and source[i + 1] == "/":
            while i < n and source[i] != "\n":
                out.append(" ")
                i += 1
        elif c == "r" and i + 1 < n and source[i + 1] in "'\"":
            is_raw = True
            q = source[i + 1]
            if i + 3 < n and source[i + 2] == q and source[i + 3] == q:
                in_quote = q * 3
                out.append(source[i:i + 4])
                i += 4
            else:
                in_quote = q
                out.append(source[i:i + 2])
                i += 2
        elif c in "'\"":
            is_raw = False
            if i + 2 < n and source[i + 1] == c and source[i + 2] == c:
                in_quote = c * 3
                out.append(source[i:i + 3])
                i += 3
            else:
                in_quote = c
                out.append(c)
                i += 1
        else:
            out.append(c)
            i += 1
    return "".join(out)


def _parse_dart_string(source, pos):
    """Parse a Dart string literal starting at or after pos.

    Returns (raw_content, end_pos) or None if no string literal follows.
    Handles single/double/triple quotes, raw strings, and escapes.
    """
    while pos < len(source) and source[pos] in " \t\n\r":
        pos += 1
    if pos >= len(source):
        return None

    is_raw = False
    if source[pos] == "r" and pos + 1 < len(source) and source[pos + 1] in "'\"":
        is_raw = True
        pos += 1

    if pos >= len(source) or source[pos] not in "'\"":
        return None

    quote = source[pos]
    if pos + 2 < len(source) and source[pos + 1] == quote and source[pos + 2] == quote:
        terminator = quote * 3
        pos += 3
    else:
        terminator = quote
        pos += 1

    result = []
    while pos < len(source):
        if not is_raw and source[pos] == "\\" and pos + 1 < len(source):
            result.append(source[pos:pos + 2])
            pos += 2
        elif source.startswith(terminator, pos):
            return ("".join(result), pos + len(terminator))
        else:
            result.append(source[pos])
            pos += 1

    return None


def _strip_interpolations(text):
    """Remove $identifier and ${expr} interpolations from raw string content."""
    result = []
    i = 0
    while i < len(text):
        c = text[i]
        if c == "\\" and i + 1 < len(text):
            # Escaped character (e.g. \$ is a literal dollar, not interpolation)
            result.append(text[i:i + 2])
            i += 2
        elif c == "$":
            if i + 1 < len(text) and text[i + 1] == "{":
                depth = 1
                j = i + 2
                while j < len(text) and depth > 0:
                    if text[j] == "{":
                        depth += 1
                    elif text[j] == "}":
                        depth -= 1
                    j += 1
                i = j
            else:
                j = i + 1
                while j < len(text) and (text[j].isalnum() or text[j] == "_"):
                    j += 1
                i = j
        else:
            result.append(c)
            i += 1
    return "".join(result)


def _is_violation(raw_text):
    """Return True if the string is a hardcoded user-visible English string."""
    if not raw_text:
        return False

    stripped = _strip_interpolations(raw_text).strip()

    if not stripped:
        return False

    if stripped in ALLOWED_PROPER_NOUNS:
        return False

    # Flag any run of 2+ consecutive ASCII letters (likely an English word).
    # Single letters (e.g. 'v' in 'v${version}') and punctuation are allowed.
    return bool(re.search(r"[A-Za-z]{2,}", stripped))


def _should_exclude(rel_path):
    posix = rel_path.as_posix()
    name = rel_path.name
    if posix in EXCLUDED_FILES:
        return True
    if name.endswith("_strings.dart"):
        return True
    return False


def _find_violations(file_path):
    source = _strip_line_comments(file_path.read_text(encoding="utf-8"))
    violations = []
    for pattern_name, pattern in PATTERNS:
        for match in pattern.finditer(source):
            parsed = _parse_dart_string(source, match.end())
            if parsed is None:
                continue
            text, _ = parsed
            if _is_violation(text):
                line = source[:match.start()].count("\n") + 1
                violations.append((line, pattern_name, text))
    return violations


class LocalizationAuditTest(unittest.TestCase):
    def test_no_hardcoded_user_visible_strings(self):
        violations = []
        for dart_file in sorted(FLUTTER_LIB.rglob("*.dart")):
            rel = dart_file.relative_to(FLUTTER_LIB)
            if _should_exclude(rel):
                continue
            for line, pattern, text in _find_violations(dart_file):
                violations.append(f"  {rel}:{line}: {pattern} {text!r}")

        if violations:
            self.fail(
                "Hardcoded user-visible strings found. Move them to "
                "lib/strings.dart or a lib/**/*_strings.dart file:\n"
                + "\n".join(violations)
            )


if __name__ == "__main__":
    unittest.main()

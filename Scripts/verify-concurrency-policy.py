#!/usr/bin/env python3
"""Fail-closed, relocation-aware guard for Swift concurrency escape hatches.

The guard compares parsed declaration identities between the real origin/main
baseline and the current checkout. File and line relocation is allowed, while
genuinely new identities still need a nearby synchronization invariant.

Four escape hatches are guarded with the same rule: `@unchecked Sendable`
conformances, `nonisolated(unsafe)` declarations, `@preconcurrency import`
declarations, and `MainActor.assumeIsolated` calls.
"""

from __future__ import annotations

import argparse
from collections import Counter
from dataclasses import dataclass
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
from typing import Iterable, Mapping, Sequence


ROOT = Path(__file__).resolve().parents[1]
PACKAGE_MANIFEST = "Package.swift"
VERIFICATION_ROOT = "Verification"
# Production sources are always required.  The verification tree exists only
# in the private canonical checkout; the sanitized public tree runs this same
# script with Sources/ alone.  Which of the two a checkout is, is inferred
# from files on disk and never from a repository name: Verification/ is
# required exactly when this checkout's own Package.swift roots targets in it
# -- the same structural signal Scripts/verify-public-tree.py uses to
# classify private_canonical vs sanitized_public.  A canonical checkout whose
# Verification/ tree went missing therefore still fails closed.
REQUIRED_SCOPE_ROOTS = ("Sources",)
SCOPE_ROOTS = ("Sources", VERIFICATION_ROOT)
VERIFICATION_TARGET_PATH_RE = re.compile(
    r'\bpath:\s*"' + re.escape(VERIFICATION_ROOT) + r'(?:/[^"]*)?"'
)
MARKERS = (
    "safety invariant",
    "lock-protected",
    "protected by",
    "serialized by",
    "owned by",
    "single-owner",
    "single owner",
    "queue-confined",
    "actor-isolated",
)
# Each guarded escape hatch is reported with its own spelling so a finding says
# which construct was added.  `@unchecked Sendable` keeps its historical
# identity: the nominal declaration kind plus the qualified declaration name.
HATCH_UNCHECKED_SENDABLE = "@unchecked Sendable"
HATCH_NONISOLATED_UNSAFE = "nonisolated(unsafe)"
HATCH_PRECONCURRENCY_IMPORT = "@preconcurrency import"
HATCH_ASSUME_ISOLATED = "MainActor.assumeIsolated"
HATCHES = (
    HATCH_UNCHECKED_SENDABLE,
    HATCH_NONISOLATED_UNSAFE,
    HATCH_PRECONCURRENCY_IMPORT,
    HATCH_ASSUME_ISOLATED,
)
# `nonisolated(unsafe)` decorates storage (var/let) and, defensively, functions.
NONISOLATED_UNSAFE_DECLARATION_KINDS = frozenset(
    ("var", "let", "func", "init", "subscript")
)
IMPORT_KIND_WORDS = frozenset(
    ("typealias", "struct", "class", "enum", "protocol", "let", "var", "func")
)
# `@preconcurrency internal import Foo` is legal Swift 6 (SE-0409): the access
# level sits between the attributes and `import`. Missing it would let the
# guarded spelling through silently, so these are skipped, not tolerated.
IMPORT_ACCESS_LEVELS = frozenset(
    ("internal", "public", "private", "fileprivate", "package")
)
NOMINAL_KINDS = frozenset(("class", "struct", "enum", "actor", "extension"))
FUNCTION_KINDS = frozenset(("func", "init", "deinit", "subscript"))
FUNCTION_FOLLOWERS = frozenset(
    ("func", "var", "let", "subscript", "init", "deinit", "accessor")
)
FUNCTION_DECLARATION_PREFIXES = frozenset(
    (
        "private",
        "fileprivate",
        "internal",
        "public",
        "open",
        "package",
        "final",
        "static",
        "class",
        "mutating",
        "nonmutating",
        "convenience",
        "required",
        "override",
        "dynamic",
        "indirect",
        "prefix",
        "postfix",
        "infix",
        "nonisolated",
        "isolated",
        "distributed",
        "borrowing",
        "consuming",
        "sending",
    )
)
# Modifiers that may sit between `nonisolated(unsafe)` and the declaration
# keyword it decorates (`static`, access levels, `class` as in `class var`).
NONISOLATED_UNSAFE_MODIFIERS = FUNCTION_DECLARATION_PREFIXES | frozenset(
    ("weak", "unowned", "lazy")
)
ESCAPED_IDENTIFIER_DELIMITER = chr(96)


class PolicyError(Exception):
    """An operational or source parsing failure; policy must fail closed."""


class ParseError(PolicyError):
    """A marker or declaration could not be mapped unambiguously."""


@dataclass(frozen=True)
class Token:
    value: str
    start: int
    end: int
    line: int
    kind: str


def _is_syntax_word(token: Token, value: str) -> bool:
    """Return true only for a bare Swift word, not an escaped identifier."""
    return token.value == value and token.kind != "escaped_identifier"


def _is_identifier_token(token: Token) -> bool:
    return token.kind in ("identifier", "escaped_identifier")


@dataclass(frozen=True)
class DeclarationIdentity:
    kind: str
    components: tuple[str, ...]
    applicability_signature: str = ""

    @property
    def qualified_name(self) -> str:
        return ".".join(self.components)

    @property
    def display(self) -> str:
        if self.applicability_signature:
            return (
                f"{self.kind}|{self.qualified_name}|"
                f"{self.applicability_signature}"
            )
        return f"{self.kind}|{self.qualified_name}"


@dataclass(frozen=True)
class DeclarationOccurrence:
    identity: DeclarationIdentity
    path: str
    line: int
    normalized_header: str
    hatch: str = HATCH_UNCHECKED_SENDABLE


@dataclass(frozen=True)
class _NominalDeclaration:
    kind: str
    name: str
    keyword_index: int
    open_index: int
    close_index: int
    marker_indices: tuple[int, ...]
    normalized_header: str
    applicability_signature: str


@dataclass(frozen=True)
class _FunctionScope:
    name: str
    signature: str
    open_index: int
    close_index: int


@dataclass(frozen=True)
class PolicyFinding:
    occurrence: DeclarationOccurrence
    message: str


@dataclass(frozen=True)
class Evaluation:
    baseline: tuple[DeclarationOccurrence, ...]
    current: tuple[DeclarationOccurrence, ...]
    grandfathered: int
    new: tuple[DeclarationOccurrence, ...]
    removed: int
    findings: tuple[PolicyFinding, ...]

    @property
    def passed(self) -> bool:
        return not self.findings


def _is_identifier_start(character: str) -> bool:
    return character == "_" or character.isalpha() or ord(character) >= 128


def _is_identifier_continue(character: str) -> bool:
    return _is_identifier_start(character) or character.isdigit()


def _advance_line(source: str, start: int, end: int, line: int) -> int:
    return line + source.count("\n", start, end)


def _skip_comment(source: str, index: int, line: int) -> tuple[int, int]:
    length = len(source)
    if source.startswith("//", index):
        end = source.find("\n", index + 2)
        if end < 0:
            return length, line
        return end, line
    if not source.startswith("/*", index):
        raise AssertionError("comment must start at slash")
    depth = 1
    cursor = index + 2
    while cursor < length and depth:
        if source.startswith("/*", cursor):
            depth += 1
            cursor += 2
        elif source.startswith("*/", cursor):
            depth -= 1
            cursor += 2
        else:
            cursor += 1
    if depth:
        raise ParseError("unterminated block comment")
    return cursor, _advance_line(source, index, cursor, line)


def _skip_interpolation(
    source: str, index: int, line: int, hash_count: int
) -> tuple[int, int]:
    """Skip a string interpolation expression, including nested literals."""
    depth = 1
    cursor = index
    while cursor < len(source):
        if source.startswith("//", cursor) or source.startswith("/*", cursor):
            cursor, line = _skip_comment(source, cursor, line)
            continue
        character = source[cursor]
        if character == '"' or (
            character == "#"
            and cursor + 1 < len(source)
            and source[cursor + 1] == '"'
        ):
            cursor, line = _skip_string(source, cursor, line)
            continue
        interpolation_prefix = "\\" + ("#" * hash_count) + "("
        if hash_count and source.startswith(interpolation_prefix, cursor):
            depth += 1
            cursor += len(interpolation_prefix)
            continue
        if character == "(":
            depth += 1
        elif character == ")":
            depth -= 1
            cursor += 1
            if depth == 0:
                return cursor, line
            continue
        if character == "\n":
            line += 1
        cursor += 1
    raise ParseError("unterminated string interpolation")


def _skip_string(source: str, index: int, line: int) -> tuple[int, int]:
    length = len(source)
    cursor = index
    hash_count = 0
    while cursor < length and source[cursor] == "#":
        hash_count += 1
        cursor += 1

    raw = hash_count > 0
    if raw:
        if cursor >= length or source[cursor] != '"':
            return index, line
        quote_start = cursor
    else:
        if source[cursor] != '"':
            raise AssertionError("string must start with quote")
        quote_start = cursor

    triple = source.startswith('"""', quote_start)
    opening_length = 3 if triple else 1
    closing = '"' * opening_length + ("#" * hash_count)
    cursor = quote_start + opening_length

    while cursor < length:
        if source.startswith(closing, cursor):
            cursor += len(closing)
            return cursor, line
        if not raw and source.startswith("\\(", cursor):
            cursor, line = _skip_interpolation(source, cursor + 2, line, 0)
        elif raw and source.startswith("\\" + ("#" * hash_count) + "(", cursor):
            prefix = "\\" + ("#" * hash_count) + "("
            cursor, line = _skip_interpolation(
                source, cursor + len(prefix), line, hash_count
            )
        elif not raw and source[cursor] == "\\":
            end = min(cursor + 2, length)
            line += source.count("\n", cursor, end)
            cursor = end
        else:
            if source[cursor] == "\n":
                line += 1
            cursor += 1
    raise ParseError("unterminated string literal")


def tokenize(source: str) -> tuple[Token, ...]:
    """Tokenize Swift enough to locate declarations, hiding comments/strings."""
    tokens: list[Token] = []
    cursor = 0
    line = 1
    length = len(source)

    while cursor < length:
        character = source[cursor]
        if character.isspace():
            if character == "\n":
                line += 1
            cursor += 1
            continue

        if source.startswith("//", cursor) or source.startswith("/*", cursor):
            cursor, line = _skip_comment(source, cursor, line)
            continue

        if character == '"' or (
            character == "#" and cursor + 1 < length and source[cursor + 1] == '"'
        ):
            start = cursor
            token_line = line
            new_cursor, line = _skip_string(source, cursor, line)
            if new_cursor == cursor:
                raise ParseError("invalid string literal")
            # The literal becomes one opaque token. Its content is irrelevant
            # to every policy rule, but its *presence* is not: without a token
            # here a multi-line literal leaves a gap in the stream that looks
            # exactly like a missing continuation, and declaration extents would
            # then be measured across it.
            tokens.append(
                Token(
                    source[start:new_cursor],
                    start,
                    new_cursor,
                    token_line,
                    "string",
                )
            )
            cursor = new_cursor
            continue

        if character == ESCAPED_IDENTIFIER_DELIMITER:
            start = cursor
            token_line = line
            cursor += 1
            content_start = cursor
            while cursor < length and source[cursor] != ESCAPED_IDENTIFIER_DELIMITER:
                cursor += 1
            if cursor >= length:
                raise ParseError("unterminated escaped identifier")
            value = source[content_start:cursor]
            cursor += 1
            tokens.append(
                Token(value, start, cursor, token_line, "escaped_identifier")
            )
            continue

        if _is_identifier_start(character):
            start = cursor
            token_line = line
            cursor += 1
            while cursor < length and _is_identifier_continue(source[cursor]):
                cursor += 1
            tokens.append(
                Token(source[start:cursor], start, cursor, token_line, "identifier")
            )
            continue

        tokens.append(Token(character, cursor, cursor + 1, line, "punctuation"))
        cursor += 1

    return tuple(tokens)


def _brace_pairs(tokens: Sequence[Token]) -> dict[int, int]:
    opens: list[int] = []
    open_to_close: dict[int, int] = {}
    for index, token in enumerate(tokens):
        if token.value == "{":
            opens.append(index)
        elif token.value == "}":
            if not opens:
                raise ParseError(f"unmatched closing brace at line {token.line}")
            opening = opens.pop()
            open_to_close[opening] = index
    if opens:
        line = tokens[opens[-1]].line
        raise ParseError(f"unmatched opening brace at line {line}")
    return open_to_close


def _marker_indices(tokens: Sequence[Token]) -> tuple[int, ...]:
    return tuple(
        index
        for index in range(len(tokens) - 2)
        if tokens[index].value == "@"
        and _is_syntax_word(tokens[index + 1], "unchecked")
        and _is_syntax_word(tokens[index + 2], "Sendable")
    )


def _next_identifier(tokens: Sequence[Token], index: int) -> int | None:
    if index < len(tokens) and _is_identifier_token(tokens[index]):
        return index
    return None


def _parse_nominal_name(
    tokens: Sequence[Token], keyword_index: int, kind: str
) -> tuple[str, int] | None:
    name_index = _next_identifier(tokens, keyword_index + 1)
    if name_index is None:
        return None

    def skip_generic_arguments(index: int) -> tuple[int, str]:
        if index >= len(tokens) or tokens[index].value != "<":
            return index, ""
        start = index
        depth = 0
        while index < len(tokens):
            value = tokens[index].value
            if value == "<":
                depth += 1
            elif value == ">":
                depth -= 1
                if depth == 0:
                    suffix = " ".join(
                        token.value for token in tokens[start : index + 1]
                    )
                    return index + 1, suffix
            index += 1
        raise ParseError("unterminated generic argument list in nominal identity")

    if kind != "extension":
        after_name, suffix = skip_generic_arguments(name_index + 1)
        return tokens[name_index].value + suffix, after_name

    parts: list[str] = []
    cursor = name_index
    while True:
        current = _next_identifier(tokens, cursor)
        if current is None:
            raise ParseError("extension target is not a qualified nominal name")
        cursor, suffix = skip_generic_arguments(current + 1)
        parts.append(tokens[current].value + suffix)
        if cursor >= len(tokens) or tokens[cursor].value != ".":
            break
        cursor += 1
    return ".".join(parts), cursor


def _find_header_open(
    tokens: Sequence[Token], start_index: int
) -> int | None:
    paren_depth = 0
    bracket_depth = 0
    marker_seen = False
    declaration_starters = frozenset(
        (
            "let",
            "var",
            "func",
            "init",
            "deinit",
            "subscript",
            "return",
            "import",
            "private",
            "fileprivate",
            "internal",
            "public",
            "open",
            "package",
            "final",
            *NOMINAL_KINDS,
        )
    )
    cursor = start_index
    while cursor < len(tokens):
        value = tokens[cursor].value
        if (
            value == "@"
            and cursor + 2 < len(tokens)
            and _is_syntax_word(tokens[cursor + 1], "unchecked")
            and _is_syntax_word(tokens[cursor + 2], "Sendable")
        ):
            marker_seen = True
        if value == "(":
            paren_depth += 1
        elif value == ")":
            if paren_depth == 0:
                return None
            paren_depth -= 1
        elif value == "[":
            bracket_depth += 1
        elif value == "]":
            if bracket_depth == 0:
                return None
            bracket_depth -= 1
        elif value == "{" and paren_depth == 0 and bracket_depth == 0:
            return cursor
        elif value in (";", "}") and paren_depth == 0 and bracket_depth == 0:
            return None
        elif (
            _is_syntax_word(tokens[cursor], value)
            and value in NOMINAL_KINDS
            and cursor > start_index
            and paren_depth == 0
            and bracket_depth == 0
            and tokens[cursor - 1].value not in (":", ",", "&", "where")
        ):
            # A second nominal keyword before a body means the preceding
            # header is incomplete; do not borrow the later declaration body.
            return None
        elif (
            marker_seen
            and _is_syntax_word(tokens[cursor], value)
            and value in declaration_starters
            and paren_depth == 0
            and bracket_depth == 0
        ):
            # A statement/declaration starter after the marker indicates that
            # the marked header never reached its own body.
            return None
        cursor += 1
    return None


def _looks_like_type_keyword(tokens: Sequence[Token], index: int, kind: str) -> bool:
    if kind != "class":
        return True
    if index + 1 >= len(tokens):
        return True
    return not any(
        _is_syntax_word(tokens[index + 1], follower)
        for follower in FUNCTION_FOLLOWERS
    )


def _normalized_header(tokens: Sequence[Token], start: int, end: int) -> str:
    return " ".join(token.value for token in tokens[start:end]).strip()


def _parse_applicability_signature(
    tokens: Sequence[Token], start: int, end: int
) -> str:
    """Return a token-normalized trailing ``where`` clause.

    A nominal declaration's body opening brace is the only reliable boundary
    available to this lightweight parser.  We therefore locate ``where`` only
    at the top level of the declaration header, validate all nested delimiters,
    and fail closed when the clause is empty or malformed rather than silently
    dropping applicability from identity.
    """
    where_index: int | None = None
    angle_depth = 0
    paren_depth = 0
    bracket_depth = 0

    for index in range(start, end):
        token = tokens[index]
        value = token.value
        if (
            _is_syntax_word(token, "where")
            and angle_depth == 0
            and paren_depth == 0
            and bracket_depth == 0
        ):
            if where_index is not None:
                raise ParseError(
                    f"multiple trailing where clauses near line {token.line}"
                )
            where_index = index
            continue

        if value == "<":
            angle_depth += 1
        elif value == ">":
            if angle_depth == 0:
                raise ParseError(
                    f"unmatched generic closing delimiter at line {token.line}"
                )
            angle_depth -= 1
        elif value == "(":
            paren_depth += 1
        elif value == ")":
            if paren_depth == 0:
                raise ParseError(
                    f"unmatched header closing parenthesis at line {token.line}"
                )
            paren_depth -= 1
        elif value == "[":
            bracket_depth += 1
        elif value == "]":
            if bracket_depth == 0:
                raise ParseError(
                    f"unmatched header closing bracket at line {token.line}"
                )
            bracket_depth -= 1

    if angle_depth or paren_depth or bracket_depth:
        raise ParseError("unbalanced declaration-header delimiter")
    if where_index is None:
        return ""

    signature = _normalized_header(tokens, where_index, end)
    if signature == "where":
        raise ParseError("trailing where clause has no constraints")
    return signature


def _split_qualified_name(name: str) -> tuple[str, ...]:
    """Split a qualified name without treating dots inside generic args as scope."""
    parts: list[str] = []
    current: list[str] = []
    angle_depth = 0
    for character in name:
        if character == "<":
            angle_depth += 1
        elif character == ">":
            angle_depth -= 1
            if angle_depth < 0:
                raise ParseError("malformed generic identity")
        if character == "." and angle_depth == 0:
            if not current:
                raise ParseError("empty qualified identity component")
            parts.append("".join(current))
            current = []
        else:
            current.append(character)
    if angle_depth != 0 or not current:
        raise ParseError("malformed generic identity")
    parts.append("".join(current))
    return tuple(parts)


def _parse_nominal_declarations(
    tokens: Sequence[Token], open_to_close: Mapping[int, int]
) -> tuple[_NominalDeclaration, ...]:
    markers = _marker_indices(tokens)
    declarations: list[_NominalDeclaration] = []

    for index, token in enumerate(tokens):
        if token.kind == "escaped_identifier":
            continue
        kind = token.value
        if kind not in NOMINAL_KINDS or not _looks_like_type_keyword(tokens, index, kind):
            continue
        parsed_name = _parse_nominal_name(tokens, index, kind)
        if parsed_name is None:
            continue
        name, after_name = parsed_name
        open_index = _find_header_open(tokens, after_name)
        if open_index is None:
            continue
        close_index = open_to_close.get(open_index)
        if close_index is None:
            raise ParseError(
                f"{kind} {name} has no matched body at line {token.line}"
            )
        applicability_signature = _parse_applicability_signature(
            tokens, after_name, open_index
        )
        owned_markers = tuple(
            marker for marker in markers if index <= marker < open_index
        )
        declarations.append(
            _NominalDeclaration(
                kind=kind,
                name=name,
                keyword_index=index,
                open_index=open_index,
                close_index=close_index,
                marker_indices=owned_markers,
                normalized_header=_normalized_header(tokens, index, open_index),
                applicability_signature=applicability_signature,
            )
        )

    for marker in markers:
        owners = [
            declaration
            for declaration in declarations
            if declaration.keyword_index <= marker < declaration.open_index
        ]
        if len(owners) != 1:
            line = tokens[marker].line
            raise ParseError(
                f"@unchecked Sendable at line {line} cannot be mapped to one nominal declaration"
            )
    return tuple(declarations)


def _find_function_name(tokens: Sequence[Token], index: int) -> str:
    if tokens[index].value in ("init", "deinit", "subscript"):
        return tokens[index].value
    cursor = index + 1
    if cursor < len(tokens) and _is_identifier_token(tokens[cursor]):
        return tokens[cursor].value
    parts: list[str] = []
    while cursor < len(tokens) and tokens[cursor].value not in ("(", "{", ";", "}"):
        parts.append(tokens[cursor].value)
        cursor += 1
    return "".join(parts) or "operator"


def _find_function_body(tokens: Sequence[Token], start_index: int) -> int | None:
    paren_depth = 0
    bracket_depth = 0
    declaration_boundaries = FUNCTION_KINDS | NOMINAL_KINDS | frozenset(
        ("protocol",)
    )
    cursor = start_index
    while cursor < len(tokens):
        value = tokens[cursor].value
        if value == "(":
            paren_depth += 1
        elif value == ")":
            if paren_depth:
                paren_depth -= 1
        elif value == "[":
            bracket_depth += 1
        elif value == "]":
            if bracket_depth:
                bracket_depth -= 1
        elif (
            _is_syntax_word(tokens[cursor], value)
            and value in declaration_boundaries
            and paren_depth == 0
            and bracket_depth == 0
        ):
            # Do not let a declaration without a body borrow the next
            # declaration's body (for example, a protocol requirement
            # followed by a concrete method).
            return None
        elif value == "{" and paren_depth == 0 and bracket_depth == 0:
            return cursor
        elif value in (";", "}") and paren_depth == 0 and bracket_depth == 0:
            return None
        cursor += 1
    return None


def _is_probable_function_declaration(
    tokens: Sequence[Token], index: int
) -> bool:
    """Reject call/member-expression keywords masquerading as declarations."""
    if index == 0:
        return True
    previous = tokens[index - 1].value
    if previous == ".":
        return False
    # `func` is a declaration keyword in valid Swift; allowing it after a
    # closing parameter list also covers adjacent bodyless declarations.
    # The other function-kind words are routinely used as member-expression
    # calls (`value.init { ... }`), so they stay subject to the stricter
    # prefix/attribute checks below.
    if tokens[index].value == "func":
        return True
    if previous in ("{", "}", ";") or (
        _is_syntax_word(tokens[index - 1], previous)
        and previous in FUNCTION_DECLARATION_PREFIXES
    ):
        return True

    # Attributes may be written as either @MainActor or @available(...).
    # Walk only to the nearest declaration boundary; finding an attribute
    # there is enough evidence that this is a declaration, while an arbitrary
    # expression remains unknown and is handled fail-closed by scope mapping.
    cursor = index - 1
    while cursor >= 0 and tokens[cursor].value not in ("{", "}", ";"):
        if tokens[cursor].value == "@":
            return True
        cursor -= 1
    return False


def _parse_function_scopes(
    tokens: Sequence[Token], open_to_close: Mapping[int, int]
) -> tuple[_FunctionScope, ...]:
    scopes: list[_FunctionScope] = []
    for index, token in enumerate(tokens):
        if token.kind == "escaped_identifier" or token.value not in FUNCTION_KINDS:
            continue
        if not _is_probable_function_declaration(tokens, index):
            continue
        open_index = _find_function_body(tokens, index + 1)
        if open_index is None or open_index not in open_to_close:
            continue
        scopes.append(
            _FunctionScope(
                name=_find_function_name(tokens, index),
                signature=_normalized_header(tokens, index, open_index),
                open_index=open_index,
                close_index=open_to_close[open_index],
            )
        )
    return tuple(scopes)


def _enclosing(
    index: int, intervals: Iterable[tuple[int, int, object]]
) -> list[tuple[int, int, object]]:
    return sorted(
        [interval for interval in intervals if interval[0] < index < interval[1]],
        key=lambda item: item[0],
    )


def _lexical_scope_components(
    index: int,
    declarations: Sequence[_NominalDeclaration],
    functions: Sequence[_FunctionScope],
) -> tuple[str, ...]:
    """Name the declaration scopes around a token index.

    Used by the escape hatches that are not bound to a nominal declaration
    (`nonisolated(unsafe)`, `MainActor.assumeIsolated`). Two deliberate
    differences from `_qualified_components` keep the ratchet from turning
    cosmetics into findings:

    * A function contributes its name, not its full signature, so renaming a
      parameter or reformatting the call site does not read as a new escape
      hatch. Overloads that share a name collapse into one scope; the multiset
      count still notices a second call being added there.
    * Anonymous brace scopes (closures, `if`/`for`/`switch` bodies) are dropped
      entirely: they cannot be named stably, and a call or storage attribute
      has no body of its own to relocate.

    A site with no named scope at all is identified as `<file-scope>`.
    """
    scope_items: list[tuple[int, str, str]] = []
    for _, _, item in _enclosing(
        index,
        [(item.open_index, item.close_index, item) for item in declarations],
    ):
        scope_items.append((item.open_index, "nominal", item.name))
    for _, _, item in _enclosing(
        index,
        [(item.open_index, item.close_index, item) for item in functions],
    ):
        scope_items.append((item.open_index, "function", item.name))
    components: list[str] = []
    for _, scope_kind, scope_name in sorted(scope_items):
        if scope_kind == "function":
            components.append(f"<function:{scope_name}>")
        else:
            components.extend(_split_qualified_name(scope_name))
    return tuple(components) or ("<file-scope>",)


def _parse_nonisolated_unsafe_sites(
    tokens: Sequence[Token],
    declarations: Sequence[_NominalDeclaration],
    functions: Sequence[_FunctionScope],
    path: str,
) -> tuple[DeclarationOccurrence, ...]:
    """Locate `nonisolated(unsafe)` declarations and name each one.

    One declaration is one guarded unit, identified by its normalized full text
    from `nonisolated(unsafe)` to the end of that declaration. Adding a second
    binding, changing a type, or editing the initializer all change that text,
    so all of them read as newly added unchecked surface and need a nearby
    invariant. Declarations that differ only in whitespace, newlines, or
    comments are the same declaration, because the token stream has neither.
    """
    sites: list[DeclarationOccurrence] = []
    for index in range(len(tokens) - 3):
        if not (
            _is_syntax_word(tokens[index], "nonisolated")
            and tokens[index + 1].value == "("
            and _is_syntax_word(tokens[index + 2], "unsafe")
            and tokens[index + 3].value == ")"
        ):
            continue
        parsed = _nonisolated_unsafe_declaration(tokens, index + 4)
        if parsed is None:
            line = tokens[index].line
            raise ParseError(
                f"nonisolated(unsafe) at line {line} decorates no declaration "
                "this policy can name"
            )
        declaration_kind, end_index = parsed
        header = _normalized_header(tokens, index, end_index)
        sites.append(
            DeclarationOccurrence(
                identity=DeclarationIdentity(
                    f"{HATCH_NONISOLATED_UNSAFE} {declaration_kind}",
                    _lexical_scope_components(index, declarations, functions)
                    + (_declaration_key(header),),
                ),
                path=path,
                line=tokens[index].line,
                normalized_header=header,
                hatch=HATCH_NONISOLATED_UNSAFE,
            )
        )
    return tuple(sites)


def _declaration_key(header: str) -> str:
    """The identity component that carries a declaration's exact text.

    Kept as one bracketed component so it can never collide with the dotted
    names around it, and normalized only to the whitespace-free token
    sequence the caller already joined.
    """
    return f"<declaration:{header}>"


def _skip_attribute(tokens: Sequence[Token], index: int) -> int | None:
    """Advance past `@Name` or `@Name(...)`; None when no attribute is there."""
    if tokens[index].value != "@":
        return None
    cursor = index + 1
    if cursor >= len(tokens) or not _is_identifier_token(tokens[cursor]):
        raise ParseError(f"attribute without a name at line {tokens[index].line}")
    cursor += 1
    if cursor < len(tokens) and tokens[cursor].value == "(":
        cursor = _skip_balanced(tokens, cursor, "(", ")")
    return cursor


def _skip_balanced(
    tokens: Sequence[Token], index: int, opening: str, closing: str
) -> int:
    depth = 0
    cursor = index
    while cursor < len(tokens):
        value = tokens[cursor].value
        if value == opening:
            depth += 1
        elif value == closing:
            depth -= 1
            if depth == 0:
                return cursor + 1
        cursor += 1
    raise ParseError(f"unbalanced {opening}{closing} near line {tokens[index].line}")


def _nonisolated_unsafe_declaration(
    tokens: Sequence[Token], start: int
) -> tuple[str, int] | None:
    """Read the declaration after `nonisolated(unsafe)`.

    Returns (declaration kind, index just past the declaration), or None when
    the keyword is followed by something this policy cannot name.

    The declaration is not split into its bindings. `nonisolated(unsafe) static
    var a = 1, b = 2` binds two pieces of unchecked global state, and the
    guarded unit is the whole statement: its normalized text is the identity,
    so adding a binding, changing a type, or editing the initializer all read
    as a change to existing unchecked surface. Splitting one statement into
    bindings needs a Swift statement parser (trailing `,`, leading `.`, `==`,
    `#selector`, tuple patterns, generic argument lists ...), and a partial one
    both misfires on following code and silently misses real additions; see
    `_declaration_end`.
    """
    cursor = start
    while cursor < len(tokens):
        attribute_end = _skip_attribute(tokens, cursor)
        if attribute_end is not None:
            cursor = attribute_end
            continue
        token = tokens[cursor]
        if not _is_identifier_token(token):
            return None
        is_bare = token.kind != "escaped_identifier"
        if is_bare and token.value in NONISOLATED_UNSAFE_DECLARATION_KINDS:
            # `_declaration_end` starts right after the declared name: the name
            # itself is part of the text, but scanning from it would make the
            # line-break check compare the name against the keyword before it.
            name_index = _next_identifier(tokens, cursor + 1)
            if name_index is None:
                return None
            return (token.value, _declaration_end(tokens, name_index + 1))
        if is_bare and token.value in NONISOLATED_UNSAFE_MODIFIERS:
            # `static`, `private`, `class` (as in `class var`), access levels,
            # actor modifiers and the rest may sit between the attribute and
            # the storage or function keyword.
            if cursor + 1 < len(tokens) and tokens[cursor + 1].value == "(":
                cursor = _skip_balanced(tokens, cursor + 1, "(", ")")
            else:
                cursor += 1
            continue
        return None
    return None


# Where a `nonisolated(unsafe)` declaration ends.
#
# The tokenizer emits every punctuation character as its own token, so `??`,
# `->`, `==` and `...` arrive as runs of adjacent one-character tokens. The
# rules below therefore never compare a token against a multi-character
# operator; they rebuild the run (adjacent operator characters, no whitespace or
# comment between them) and look at its text and at whether whitespace sits on
# its left or right. That is the same whitespace rule the Swift lexer uses to
# tell infix from prefix from postfix operators, and a line break counts as
# whitespace.
#
# Line end (the last token before the break):
#   E1  `,` or `:`                                         -> continues
#   E2  a run with whitespace on its left (infix: ` =`, ` +`, ` &&`, ` ??`,
#       the ternary ` ?`, ` ->`, ` >`, ` ==`)               -> continues
#   E3  the keyword `as`, `is`, `try` or `await`, or a run attached to one of
#       them (`as?`, `as!`, `try?`, `try!`)                 -> continues
#   E4  a run attached to the token before it that is only `?`, `!` and `>`, or
#       is `...` (postfix: `Int?`, `x!`, `Dictionary<K, V>`, `1...`)
#                                                           -> decided by the next line
#   E5  any other run attached to the token before it (`(Int)->`,
#       `Dictionary<`)                                      -> continues (reads longer)
#   E6  anything else: identifier, literal, string, `)`, `]`, `}`
#                                                           -> decided by the next line
# Next line start (the first token after the break):
#   S1  `,`, `:`, `{`, or the run `.` or `->`               -> continues
#   S2  a run with whitespace on its right (infix: `?? 3`, `? 1`, `+ 1`,
#       `&& x`, `== y`)                                     -> continues
#   S3  any other run attached to the token after it: a prefix operator, which
#       Swift lexes as the start of a new expression (`-1`, `!flag`, `..<5`,
#       `&x`, a bare `/regex/`)                             -> ends
#   S4  the keyword `as`, `is`, `where`, `else`, `catch`, `throws` or
#       `rethrows`, none of which can start a statement     -> continues
#   S5  `#if`, `#elseif`, `#else` or `#endif` whose next line starts with `.`
#       (a postfix `#if` member chain)                      -> continues
#   S6  anything else, including an identifier, `(`, `[`, `@`, a literal, a
#       `#if` not followed by `.`, and `}`                  -> ends
# Within a line: `(`, `[` and `{` groups are taken whole, an unmatched `}` ends
# the declaration (it belongs to the enclosing body), and so does a top-level
# `;`. An unmatched `)` or `]` cannot follow a declaration in valid Swift, so it
# fails closed (exit 2) instead of cutting the declaration short.
#
# S6 is why `(x, y) = (1, 2)` or `[a, b].forEach { ... }` on the next line is a
# new statement: Swift never continues a call or subscript onto a new line.
# A line that ends with a postfix run (E4) or a plain operand (E6) still
# continues when the next line starts like S1, S2, S4 or S5.
_OPERATOR_CHARACTERS = frozenset("/=-+!*%<>&|^~?.")
_LINE_END_ALWAYS_CONTINUES = frozenset((",", ":"))
_LINE_END_POSTFIX_CHARACTERS = frozenset("?!>")
_LINE_END_CONTINUING_KEYWORDS = frozenset(("as", "is", "try", "await"))
_LINE_START_ALWAYS_CONTINUES = frozenset((",", ":", "{"))
_LINE_START_CONTINUING_RUNS = frozenset((".", "->"))
_LINE_START_CONTINUING_KEYWORDS = frozenset(
    ("as", "is", "where", "else", "catch", "throws", "rethrows")
)
_CONDITIONAL_COMPILATION_WORDS = frozenset(("if", "elseif", "else", "endif"))


def _is_operator_token(token: Token) -> bool:
    return token.kind == "punctuation" and token.value in _OPERATOR_CHARACTERS


def _adjacent(left: Token, right: Token) -> bool:
    """No whitespace, newline or comment between two tokens."""
    return left.end == right.start


def _declaration_end(tokens: Sequence[Token], start: int) -> int:
    """Index just past the `nonisolated(unsafe)` declaration that starts here.

    `start` is the token right after the declared name. The declaration ends at
    the first line break that `_line_continues` does not continue (the table
    above), at a top-level `;`, or at an unmatched `}`; an unmatched `)` or `]`
    raises `ParseError`. `(`, `[` and `{`
    groups are taken whole, so a multi-line argument list, collection literal,
    closure or accessor block is one unit; a group that *starts* a line is
    judged by the line-break rules first, so `(` and `[` there begin a new
    statement and `{` continues.

    Where the table cannot tell, it reads longer: over-reading only widens the
    guarded text, while under-reading would leave the tail of a declaration
    outside its identity, where edits go unnoticed.
    """
    cursor = start
    last_index = start - 1
    while cursor < len(tokens):
        token = tokens[cursor]
        if token.line > tokens[last_index].line and not _line_continues(
            tokens, last_index
        ):
            return last_index + 1
        value = token.value
        if value in ("}", ";"):
            return last_index + 1
        if value in (")", "]"):
            # A declaration is never written inside a bare `(...)` or `[...]`;
            # the nearest enclosing body is a `{...}`. An unmatched `)` or `]`
            # therefore means the tokenizer misread something (a regex literal
            # such as `/a\)/` is not tokenized), and stopping here would leave
            # the rest of the declaration outside its identity.
            raise ParseError(
                f"nonisolated(unsafe) declaration near line {token.line} has an "
                f"unmatched {value!r}; its extent cannot be read"
            )
        if value in ("(", "[", "{"):
            closing = {"(": ")", "[": "]", "{": "}"}[value]
            cursor = _skip_balanced(tokens, cursor, value, closing)
            last_index = cursor - 1
            continue
        last_index = cursor
        cursor += 1
    return last_index + 1


def _line_continues(tokens: Sequence[Token], index: int) -> bool:
    """Whether the line break right after `tokens[index]` continues the line.

    Implements the E and S rows of the table above, on the tokenizer's actual
    one-character punctuation tokens. String literals are single tokens, so
    this never has to reason about text a line does not show.
    """
    if index + 1 >= len(tokens):
        return False
    current = tokens[index]
    following = tokens[index + 1]
    if following.line <= current.line:
        return True
    return _line_end_continues(tokens, index) or _line_start_continues(
        tokens, index + 1
    )


def _line_end_continues(tokens: Sequence[Token], index: int) -> bool:
    current = tokens[index]
    if current.kind == "punctuation" and current.value in _LINE_END_ALWAYS_CONTINUES:
        return True  # E1
    if current.kind == "identifier" and current.value in _LINE_END_CONTINUING_KEYWORDS:
        return True  # E3
    if not _is_operator_token(current):
        return False  # E6
    run_start = index
    while (
        run_start > 0
        and _is_operator_token(tokens[run_start - 1])
        and _adjacent(tokens[run_start - 1], tokens[run_start])
    ):
        run_start -= 1
    if run_start == 0:
        return True  # nothing to be postfix to; read longer
    before = tokens[run_start - 1]
    if not _adjacent(before, tokens[run_start]):
        return True  # E2
    if before.kind == "identifier" and before.value in _LINE_END_CONTINUING_KEYWORDS:
        return True  # E3
    text = "".join(token.value for token in tokens[run_start : index + 1])
    if text == "..." or set(text) <= _LINE_END_POSTFIX_CHARACTERS:
        return False  # E4
    return True  # E5


def _line_start_continues(tokens: Sequence[Token], index: int) -> bool:
    first = tokens[index]
    if first.kind == "punctuation" and first.value in _LINE_START_ALWAYS_CONTINUES:
        return True  # S1
    if first.kind == "identifier" and first.value in _LINE_START_CONTINUING_KEYWORDS:
        return True  # S4
    if (
        first.value == "#"
        and index + 1 < len(tokens)
        and tokens[index + 1].kind == "identifier"
        and tokens[index + 1].value in _CONDITIONAL_COMPILATION_WORDS
    ):
        for later in tokens[index + 1 :]:
            if later.line > first.line:
                return later.value == "."  # S5
        return False
    if not _is_operator_token(first):
        return False  # S6
    run_end = index
    while (
        run_end + 1 < len(tokens)
        and _is_operator_token(tokens[run_end + 1])
        and _adjacent(tokens[run_end], tokens[run_end + 1])
    ):
        run_end += 1
    text = "".join(token.value for token in tokens[index : run_end + 1])
    if text in _LINE_START_CONTINUING_RUNS:
        return True  # S1
    if run_end + 1 >= len(tokens) or not _adjacent(
        tokens[run_end], tokens[run_end + 1]
    ):
        return True  # S2
    return False  # S3


def _parse_preconcurrency_imports(
    tokens: Sequence[Token], path: str
) -> tuple[DeclarationOccurrence, ...]:
    """Locate `@preconcurrency import` and name the module it imports.

    `@preconcurrency` is also a legal declaration attribute, so only the form
    whose attribute list ends at `import` is guarded; any other use is left to
    the rest of the policy. What may sit between the marker and `import` is
    exactly what Swift 6 accepts there (verified with `swiftc -swift-version 6
    -typecheck`): further attributes (`@preconcurrency @testable import Foo`),
    an access level (`@preconcurrency internal import Foo`, SE-0409), and the
    two in either order (`@preconcurrency @testable internal import Foo`).
    """
    sites: list[DeclarationOccurrence] = []
    for index in range(len(tokens) - 1):
        if not (
            tokens[index].value == "@"
            and _is_syntax_word(tokens[index + 1], "preconcurrency")
        ):
            continue
        cursor = index + 2
        while cursor < len(tokens):
            if tokens[cursor].value == "@":
                cursor = _skip_attribute(tokens, cursor)
                continue
            if (
                tokens[cursor].kind != "escaped_identifier"
                and tokens[cursor].value in IMPORT_ACCESS_LEVELS
            ):
                cursor += 1
                continue
            break
        if cursor >= len(tokens) or not _is_syntax_word(tokens[cursor], "import"):
            continue
        cursor += 1
        import_kind = "module"
        if (
            cursor < len(tokens)
            and _is_identifier_token(tokens[cursor])
            and tokens[cursor].value in IMPORT_KIND_WORDS
        ):
            import_kind = tokens[cursor].value
            cursor += 1
        parts: list[str] = []
        while cursor < len(tokens) and _is_identifier_token(tokens[cursor]):
            parts.append(tokens[cursor].value)
            cursor += 1
            if cursor < len(tokens) and tokens[cursor].value == ".":
                cursor += 1
                continue
            break
        if not parts:
            line = tokens[index].line
            raise ParseError(
                f"@preconcurrency import at line {line} names no module"
            )
        sites.append(
            DeclarationOccurrence(
                identity=DeclarationIdentity(
                    f"{HATCH_PRECONCURRENCY_IMPORT} {import_kind}",
                    tuple(".".join(parts).split(".")),
                ),
                path=path,
                line=tokens[index].line,
                normalized_header=_normalized_header(tokens, index, cursor),
                hatch=HATCH_PRECONCURRENCY_IMPORT,
            )
        )
    return tuple(sites)


# The two spellings of the same escape hatch that name the actor explicitly.
# `MainActor.shared.assumeIsolated` is the instance method on the shared actor
# instance (legal Swift 6, same construct); a bare `assumeIsolated` on some
# other actor is a different call and out of this ticket's scope.
_ASSUME_ISOLATED_MEMBER_PATH = ("MainActor", ".", "assumeIsolated")
_ASSUME_ISOLATED_SHARED_PATH = ("MainActor", ".", "shared", ".", "assumeIsolated")


def _parse_assume_isolated_sites(
    tokens: Sequence[Token],
    declarations: Sequence[_NominalDeclaration],
    functions: Sequence[_FunctionScope],
    path: str,
) -> tuple[DeclarationOccurrence, ...]:
    """Locate `MainActor.assumeIsolated` calls and name their lexical scope.

    Both `MainActor.assumeIsolated` and `MainActor.shared.assumeIsolated` are
    matched. The lexer already normalises whitespace and newlines around `.`,
    so `MainActor\n  .assumeIsolated` is the same token run as the one-line
    spelling.
    """
    sites: list[DeclarationOccurrence] = []
    for index in range(len(tokens)):
        length = 0
        for spelling in (_ASSUME_ISOLATED_SHARED_PATH, _ASSUME_ISOLATED_MEMBER_PATH):
            if _matches_member_path(tokens, index, spelling):
                length = len(spelling)
                break
        if not length:
            continue
        sites.append(
            DeclarationOccurrence(
                identity=DeclarationIdentity(
                    HATCH_ASSUME_ISOLATED,
                    _lexical_scope_components(index, declarations, functions),
                ),
                path=path,
                line=tokens[index].line,
                normalized_header=_normalized_header(tokens, index, index + length),
                hatch=HATCH_ASSUME_ISOLATED,
            )
        )
    return tuple(sites)


def _matches_member_path(
    tokens: Sequence[Token], index: int, path: Sequence[str]
) -> bool:
    """Whether `path` starts at `index`, comparing words and punctuation.

    Escaped identifiers are accepted here, unlike in `_is_syntax_word`: none of
    the names in these paths is a Swift keyword, so `` `MainActor` `` /
    `` `assumeIsolated` `` name exactly the same type and member. Backticks
    only change meaning for a keyword spelled as an identifier, which is what
    `_is_syntax_word` guards against.
    """
    if index + len(path) > len(tokens):
        return False
    for offset, part in enumerate(path):
        if tokens[index + offset].value != part:
            return False
    return True


def _qualified_components(
    declaration: _NominalDeclaration,
    declarations: Sequence[_NominalDeclaration],
    functions: Sequence[_FunctionScope],
    tokens: Sequence[Token],
    all_open_to_close: Mapping[int, int],
) -> tuple[str, ...]:
    enclosing_nominals = _enclosing(
        declaration.keyword_index,
        [
            (item.open_index, item.close_index, item)
            for item in declarations
            if item is not declaration
        ],
    )
    enclosing_functions = _enclosing(
        declaration.keyword_index,
        [
            (item.open_index, item.close_index, item)
            for item in functions
        ],
    )
    known_openings = {
        item[0] for item in enclosing_nominals
    } | {item[0] for item in enclosing_functions}
    for opening, closing in all_open_to_close.items():
        if opening < declaration.keyword_index < closing and opening not in known_openings:
            raise ParseError(
                f"nominal declaration {declaration.name} is inside an unrecognized lexical scope "
                f"at declaration line {tokens[declaration.keyword_index].line}"
            )

    components: list[str] = []
    scope_items: list[tuple[int, str, str]] = []
    for _, _, item in enclosing_nominals:
        scope_items.append((item.open_index, "nominal", item.name))
    for _, _, item in enclosing_functions:
        scope_items.append((item.open_index, "function", item.signature))
    for _, scope_kind, scope_name in sorted(scope_items):
        if scope_kind == "function":
            components.append(f"<function:{scope_name}>")
        else:
            components.extend(_split_qualified_name(scope_name))
    components.extend(_split_qualified_name(declaration.name))
    return tuple(components)


def parse_source(source: str, path: str = "<memory>") -> tuple[DeclarationOccurrence, ...]:
    tokens = tokenize(source)
    open_to_close = _brace_pairs(tokens)
    declarations = _parse_nominal_declarations(tokens, open_to_close)
    functions = _parse_function_scopes(tokens, open_to_close)

    occurrences: list[DeclarationOccurrence] = []
    for declaration in declarations:
        if not declaration.marker_indices:
            continue
        components = _qualified_components(
            declaration, declarations, functions, tokens, open_to_close
        )
        identity = DeclarationIdentity(
            declaration.kind,
            components,
            declaration.applicability_signature,
        )
        for marker_index in declaration.marker_indices:
            occurrences.append(
                DeclarationOccurrence(
                    identity=identity,
                    path=path,
                    line=tokens[marker_index].line,
                    normalized_header=declaration.normalized_header,
                )
            )
    occurrences.extend(
        _parse_nonisolated_unsafe_sites(tokens, declarations, functions, path)
    )
    occurrences.extend(_parse_preconcurrency_imports(tokens, path))
    occurrences.extend(
        _parse_assume_isolated_sites(tokens, declarations, functions, path)
    )
    return tuple(
        sorted(
            occurrences,
            key=lambda item: (item.path, item.line, item.identity.display),
        )
    )


def _declares_verification_targets(root: Path) -> bool:
    """Whether this checkout's Package.swift roots targets in Verification/.

    An unreadable manifest is a tampered checkout, not a public tree, so the
    inference itself fails closed.
    """
    try:
        manifest = (root / PACKAGE_MANIFEST).read_text(encoding="utf-8")
    except OSError as error:
        raise PolicyError(
            f"cannot read {PACKAGE_MANIFEST}: "
            f"{error.strerror or error.__class__.__name__}"
        ) from error
    return VERIFICATION_TARGET_PATH_RE.search(manifest) is not None


def _required_scope_roots(root: Path) -> frozenset[str]:
    required = set(REQUIRED_SCOPE_ROOTS)
    if _declares_verification_targets(root):
        required.add(VERIFICATION_ROOT)
    return frozenset(required)


def _scope_paths(root: Path) -> tuple[str, ...]:
    required = _required_scope_roots(root)
    paths: list[str] = []
    for scope_root in SCOPE_ROOTS:
        directory = root / scope_root
        if not directory.is_dir():
            if scope_root not in required:
                continue
            raise PolicyError(f"missing policy scope directory: {scope_root}")
        for path in sorted(directory.rglob("*.swift")):
            if path.is_symlink() or not path.is_file():
                raise PolicyError(f"non-regular Swift scope entry: {path}")
            paths.append(path.relative_to(root).as_posix())
    if not paths:
        raise PolicyError("policy scope contains no Swift files")
    return tuple(paths)


def _read_current_sources() -> dict[str, str]:
    sources: dict[str, str] = {}
    for relative in _scope_paths(ROOT):
        try:
            sources[relative] = (ROOT / relative).read_text(encoding="utf-8")
        except (OSError, UnicodeError) as error:
            raise PolicyError(f"cannot read {relative}: {error}") from error
    return sources


def _run_git(*arguments: str, binary: bool = False) -> str | bytes:
    result = subprocess.run(
        ["git", *arguments],
        cwd=ROOT,
        check=False,
        capture_output=True,
        text=not binary,
    )
    if result.returncode != 0:
        detail = (
            result.stderr.decode("utf-8", errors="replace").strip()
            if binary
            else result.stderr.strip()
        )
        raise PolicyError(detail or "git command failed")
    return result.stdout


def _read_baseline_sources() -> dict[str, str]:
    _run_git("rev-parse", "--verify", "origin/main^{commit}")
    listing = _run_git(
        "ls-tree",
        "-r",
        "--name-only",
        "origin/main",
        "--",
        "Sources",
        "Verification",
    )
    if not isinstance(listing, str):
        raise PolicyError("could not read baseline path list")
    paths = tuple(
        line.strip()
        for line in listing.splitlines()
        if line.strip().endswith(".swift")
    )
    if not paths:
        raise PolicyError("origin/main baseline has no Swift files in policy scope")

    sources: dict[str, str] = {}
    for relative in paths:
        try:
            content = _run_git("show", f"origin/main:{relative}", binary=True)
            if not isinstance(content, bytes):
                raise PolicyError("baseline content was not bytes")
            sources[relative] = content.decode("utf-8")
        except (UnicodeError, PolicyError) as error:
            raise PolicyError(f"cannot read baseline {relative}: {error}") from error
    return sources


def _inventories(files: Mapping[str, str]) -> tuple[DeclarationOccurrence, ...]:
    occurrences: list[DeclarationOccurrence] = []
    for path in sorted(files):
        try:
            occurrences.extend(parse_source(files[path], path))
        except PolicyError as error:
            raise ParseError(f"{path}: {error}") from error
    return tuple(
        sorted(
            occurrences,
            key=lambda item: (item.path, item.line, item.identity.display),
        )
    )


def has_nearby_invariant(source: str, line_number: int) -> bool:
    lines = source.splitlines()
    start = max(0, line_number - 8)
    end = min(len(lines), line_number + 8)
    context = "\n".join(lines[start:end]).lower()
    return any(marker in context for marker in MARKERS)


def evaluate_sources(
    baseline_files: Mapping[str, str], current_files: Mapping[str, str]
) -> Evaluation:
    baseline = _inventories(baseline_files)
    current = _inventories(current_files)
    baseline_counts = Counter(item.identity for item in baseline)
    current_counts = Counter(item.identity for item in current)
    remaining = Counter(baseline_counts)
    grandfathered_occurrences = 0
    new_occurrences: list[DeclarationOccurrence] = []

    for occurrence in current:
        if remaining[occurrence.identity] > 0:
            remaining[occurrence.identity] -= 1
            grandfathered_occurrences += 1
        else:
            new_occurrences.append(occurrence)

    removed = sum((baseline_counts - current_counts).values())
    findings: list[PolicyFinding] = []
    for occurrence in new_occurrences:
        source = current_files.get(occurrence.path)
        if source is None:
            raise ParseError(
                f"current occurrence {occurrence.identity.display} cannot map to {occurrence.path}"
            )
        if not has_nearby_invariant(source, occurrence.line):
            findings.append(
                PolicyFinding(
                    occurrence,
                    f"new {occurrence.hatch} lacks a nearby thread-safety invariant",
                )
            )

    return Evaluation(
        baseline=baseline,
        current=current,
        grandfathered=grandfathered_occurrences,
        new=tuple(new_occurrences),
        removed=removed,
        findings=tuple(findings),
    )


def _display_report(evaluation: Evaluation) -> str:
    # The report is strictly additive over the pre-ticket-18 output: the
    # headline numbers keep their old meaning (`@unchecked Sendable` only), so
    # every earlier run quoted in an old PR or spec stays comparable, and the
    # three hatches added by ticket 18 get their own lines underneath. Identities
    # are disjoint across hatches (each hatch prefixes its own kind), so
    # projecting the evaluation onto one hatch reproduces exactly the counts the
    # previous version would have produced for that construct.
    unchecked = _project(evaluation, HATCH_UNCHECKED_SENDABLE)
    production_current = sum(
        occurrence.path.startswith("Sources/") for occurrence in unchecked.current
    )
    verification_current = sum(
        occurrence.path.startswith("Verification/") for occurrence in unchecked.current
    )
    lines = [
        "Concurrency policy:",
        f"production_current={production_current}",
        f"verification_current={verification_current}",
        f"baseline_total={len(unchecked.baseline)}",
        f"current_total={len(unchecked.current)}",
        f"grandfathered={unchecked.grandfathered}",
        f"new={len(unchecked.new)}",
        f"removed={unchecked.removed}",
    ]
    added = HATCHES[1:]
    for hatch in added:
        projected = _project(evaluation, hatch)
        slug = _hatch_slug(hatch)
        lines.append(f"{slug}_current={len(projected.current)}")
        lines.append(f"{slug}_new={len(projected.new)}")
    for finding in evaluation.findings:
        occurrence = finding.occurrence
        lines.append(
            f"{occurrence.path}:{occurrence.line}: "
            f"{occurrence.identity.display}: {finding.message}: "
            f"{occurrence.normalized_header}"
        )
    added = _project_excluding(evaluation, HATCH_UNCHECKED_SENDABLE)
    # Each group gets the same two sentences, in the same order, so the original
    # `@unchecked Sendable` lines stay byte-identical and the added hatches read
    # the same way. A "passed" sentence is a claim about the whole run: it only
    # appears when no hatch at all still has a finding.
    for group, relocated_text, absent_text, documented_text in (
        (
            unchecked,
            "Existing conformances relocated without growing unsafe surface.",
            "Concurrency policy passed: no new @unchecked Sendable conformances.",
            "Concurrency policy passed: new conformances document their "
            "synchronization invariant.",
        ),
        (
            added,
            None,
            "Concurrency policy passed: no new nonisolated(unsafe), "
            "@preconcurrency import, or MainActor.assumeIsolated occurrences.",
            "Concurrency policy passed: new nonisolated(unsafe), "
            "@preconcurrency import, or MainActor.assumeIsolated occurrences "
            "document their synchronization invariant.",
        ),
    ):
        if relocated_text is not None and _has_relocated_occurrence(group):
            lines.append(relocated_text)
        if not evaluation.passed:
            continue
        if not group.new:
            lines.append(absent_text)
        elif not group.findings:
            lines.append(documented_text)
    return "\n".join(lines)


def _project_excluding(evaluation: Evaluation, hatch: str) -> Evaluation:
    """Restrict an evaluation to every hatch except one."""
    others = tuple(item for item in HATCHES if item != hatch)
    projected = _project(evaluation, others[0])
    for other in others[1:]:
        part = _project(evaluation, other)
        projected = Evaluation(
            baseline=projected.baseline + part.baseline,
            current=projected.current + part.current,
            grandfathered=projected.grandfathered + part.grandfathered,
            new=projected.new + part.new,
            removed=projected.removed + part.removed,
            findings=projected.findings + part.findings,
        )
    return projected


def _project(evaluation: Evaluation, hatch: str) -> Evaluation:
    """Restrict an evaluation to one hatch, keeping every count consistent.

    Hatches cannot share an identity, so the greedy multiset match that built
    the combined evaluation already assigned each occurrence to its hatch;
    filtering therefore yields the same grandfather/new/removed numbers a
    single-hatch run would have produced.
    """

    baseline = tuple(
        occurrence for occurrence in evaluation.baseline if occurrence.hatch == hatch
    )
    current = tuple(
        occurrence for occurrence in evaluation.current if occurrence.hatch == hatch
    )
    new = tuple(
        occurrence for occurrence in evaluation.new if occurrence.hatch == hatch
    )
    grandfathered = len(current) - len(new)
    removed = len(baseline) - grandfathered
    findings = tuple(
        finding
        for finding in evaluation.findings
        if finding.occurrence.hatch == hatch
    )
    return Evaluation(
        baseline=baseline,
        current=current,
        grandfathered=grandfathered,
        new=new,
        removed=removed,
        findings=findings,
    )


def _hatch_slug(hatch: str) -> str:
    return {
        HATCH_UNCHECKED_SENDABLE: "unchecked_sendable",
        HATCH_NONISOLATED_UNSAFE: "nonisolated_unsafe",
        HATCH_PRECONCURRENCY_IMPORT: "preconcurrency_import",
        HATCH_ASSUME_ISOLATED: "assume_isolated",
    }[hatch]


def _has_relocated_occurrence(evaluation: Evaluation) -> bool:
    baseline_by_identity: dict[DeclarationIdentity, Counter[str]] = {}
    current_by_identity: dict[DeclarationIdentity, Counter[str]] = {}
    for occurrence in evaluation.baseline:
        baseline_by_identity.setdefault(occurrence.identity, Counter())[occurrence.path] += 1
    for occurrence in evaluation.current:
        current_by_identity.setdefault(occurrence.identity, Counter())[occurrence.path] += 1
    for identity in baseline_by_identity.keys() & current_by_identity.keys():
        baseline_paths = baseline_by_identity[identity]
        current_paths = current_by_identity[identity]
        same_path = sum((baseline_paths & current_paths).values())
        if same_path < sum(baseline_paths.values()) and same_path < sum(current_paths.values()):
            return True
    return False


def _expect(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


_SELF_TEST_CANONICAL_MANIFEST = """\
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
  name: "FixturePackage",
  targets: [
    .target(name: "CoreFixture"),
    .executableTarget(
      name: "FixtureVerification",
      dependencies: ["CoreFixture"],
      path: "__VERIFICATION__/Fixture"
    ),
  ]
)
""".replace("__VERIFICATION__", VERIFICATION_ROOT)

_SELF_TEST_PUBLIC_MANIFEST = """\
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
  name: "FixturePackage",
  targets: [
    .target(name: "CoreFixture"),
  ]
)
"""


def _write_scope_fixture(
    root: Path, manifest: str | None, scope_roots: Iterable[str]
) -> None:
    root.mkdir(parents=True, exist_ok=True)
    if manifest is not None:
        (root / PACKAGE_MANIFEST).write_text(manifest, encoding="utf-8")
    for scope_root in scope_roots:
        directory = root / scope_root
        directory.mkdir(parents=True, exist_ok=True)
        (directory / "Fixture.swift").write_text(
            "struct Fixture {}\n", encoding="utf-8"
        )


def _expect_scope_error(root: Path, fragment: str, label: str) -> None:
    try:
        _scope_paths(root)
    except PolicyError as error:
        _expect(
            fragment in str(error),
            f"{label}: expected {fragment!r} in {error}",
        )
        return
    raise AssertionError(f"{label}: expected a fail-closed rejection")


def _expect_hatch(
    evaluation: Evaluation, *, hatch: str, label: str
) -> DeclarationOccurrence:
    """Assert there is exactly one new occurrence and that it is `hatch`."""
    _expect(len(evaluation.new) == 1, f"{label}: expected exactly one new occurrence")
    occurrence = evaluation.new[0]
    _expect(
        occurrence.hatch == hatch,
        f"{label}: expected hatch {hatch}, got {occurrence.hatch}",
    )
    return occurrence


def _run_escape_hatch_self_test() -> list[str]:
    """Red/green pairs for `nonisolated(unsafe)`, `@preconcurrency import`,
    `MainActor.assumeIsolated`, plus relocation and growth cases.

    Every new occurrence is judged by the same nearby-marker rule as
    `@unchecked Sendable`, so each hatch gets a rejection without a marker and
    an acceptance with one. Relocation and count-neutral replacement are
    covered once per hatch because they are what makes the ratchet usable on a
    moving tree instead of a file/line snapshot.
    """
    cases: list[str] = []
    invariant = "// Safety invariant: single-owner state.\n"

    nonisolated_unsafe = (
        "enum Store {\n"
        "  nonisolated(unsafe) static var count = 0\n"
        "}\n"
    )
    evaluation = evaluate_sources({}, {"main.swift": nonisolated_unsafe})
    occurrence = _expect_hatch(
        evaluation, hatch=HATCH_NONISOLATED_UNSAFE, label="nonisolated(unsafe) new"
    )
    _expect(
        occurrence.identity.display
        == "nonisolated(unsafe) var|Store."
        "<declaration:nonisolated ( unsafe ) static var count = 0>",
        f"nonisolated(unsafe): unexpected identity {occurrence.identity.display}",
    )
    _expect(
        not evaluation.passed,
        "nonisolated(unsafe): new storage passed without a marker",
    )
    cases.append("nonisolated(unsafe) new without invariant is red")

    evaluation = evaluate_sources(
        {}, {"main.swift": invariant + nonisolated_unsafe}
    )
    _expect_hatch(
        evaluation, hatch=HATCH_NONISOLATED_UNSAFE, label="nonisolated(unsafe) invariant"
    )
    _expect(
        evaluation.passed, "nonisolated(unsafe): new storage stayed red with a marker"
    )
    cases.append("nonisolated(unsafe) new with invariant is green")

    evaluation = evaluate_sources(
        {"main.swift": nonisolated_unsafe}, {"moved.swift": nonisolated_unsafe}
    )
    _expect_counts(
        evaluation,
        new=0,
        removed=0,
        grandfathered=1,
        passed=True,
        label="nonisolated(unsafe) moved file",
    )
    cases.append("nonisolated(unsafe) relocation stays green")

    evaluation = evaluate_sources(
        {"main.swift": nonisolated_unsafe},
        {"main.swift": nonisolated_unsafe + nonisolated_unsafe},
    )
    _expect_counts(
        evaluation,
        new=1,
        removed=0,
        grandfathered=1,
        passed=False,
        label="nonisolated(unsafe) duplicate growth",
    )
    cases.append("nonisolated(unsafe) duplicate growth is red")

    preconcurrency = "@preconcurrency import AVFoundation\n"
    evaluation = evaluate_sources({}, {"main.swift": preconcurrency})
    occurrence = _expect_hatch(
        evaluation, hatch=HATCH_PRECONCURRENCY_IMPORT, label="@preconcurrency import new"
    )
    _expect(
        occurrence.identity.display == "@preconcurrency import module|AVFoundation",
        f"@preconcurrency import: unexpected identity {occurrence.identity.display}",
    )
    _expect(
        not evaluation.passed,
        "@preconcurrency import: new import passed without a marker",
    )
    cases.append("@preconcurrency import new without invariant is red")

    evaluation = evaluate_sources({}, {"main.swift": invariant + preconcurrency})
    _expect_hatch(
        evaluation,
        hatch=HATCH_PRECONCURRENCY_IMPORT,
        label="@preconcurrency import invariant",
    )
    _expect(
        evaluation.passed, "@preconcurrency import: new import stayed red with a marker"
    )
    cases.append("@preconcurrency import new with invariant is green")

    evaluation = evaluate_sources(
        {"main.swift": preconcurrency}, {"moved.swift": preconcurrency}
    )
    _expect_counts(
        evaluation,
        new=0,
        removed=0,
        grandfathered=1,
        passed=True,
        label="@preconcurrency import moved file",
    )
    cases.append("@preconcurrency import relocation stays green")

    attributed_import = "@preconcurrency @testable import AVFoundation\n"
    evaluation = evaluate_sources(
        {}, {"main.swift": invariant + attributed_import}
    )
    _expect_hatch(
        evaluation,
        hatch=HATCH_PRECONCURRENCY_IMPORT,
        label="@preconcurrency import with another attribute",
    )
    cases.append("@preconcurrency import tolerates an adjacent attribute")

    assume_isolated = (
        "final class Panel {\n"
        "  func install() {\n"
        "    MainActor.assumeIsolated { self.refresh() }\n"
        "  }\n"
        "}\n"
    )
    evaluation = evaluate_sources({}, {"main.swift": assume_isolated})
    occurrence = _expect_hatch(
        evaluation, hatch=HATCH_ASSUME_ISOLATED, label="MainActor.assumeIsolated new"
    )
    _expect(
        occurrence.identity.display
        == "MainActor.assumeIsolated|Panel.<function:install>",
        f"MainActor.assumeIsolated: unexpected identity {occurrence.identity.display}",
    )
    _expect(
        not evaluation.passed,
        "MainActor.assumeIsolated: new call passed without a marker",
    )
    cases.append("MainActor.assumeIsolated new without invariant is red")

    marked_assume = assume_isolated.replace(
        "    MainActor.assumeIsolated",
        "    // Safety invariant: main-thread callback.\n"
        "    MainActor.assumeIsolated",
    )
    evaluation = evaluate_sources({}, {"main.swift": marked_assume})
    _expect_hatch(
        evaluation,
        hatch=HATCH_ASSUME_ISOLATED,
        label="MainActor.assumeIsolated invariant",
    )
    _expect(
        evaluation.passed,
        "MainActor.assumeIsolated: new call stayed red with a marker",
    )
    cases.append("MainActor.assumeIsolated new with invariant is green")

    evaluation = evaluate_sources(
        {"main.swift": assume_isolated}, {"moved.swift": assume_isolated}
    )
    _expect_counts(
        evaluation,
        new=0,
        removed=0,
        grandfathered=1,
        passed=True,
        label="MainActor.assumeIsolated moved file",
    )
    cases.append("MainActor.assumeIsolated relocation stays green")

    second_call = assume_isolated.replace(
        "  }\n}\n",
        "    MainActor.assumeIsolated { self.refresh() }\n  }\n}\n",
    )
    evaluation = evaluate_sources(
        {"main.swift": assume_isolated}, {"main.swift": second_call}
    )
    _expect_counts(
        evaluation,
        new=1,
        removed=0,
        grandfathered=1,
        passed=False,
        label="MainActor.assumeIsolated second call",
    )
    cases.append("MainActor.assumeIsolated second call in one scope is red")

    hatch_comments = (
        "// @preconcurrency import AVFoundation\n"
        "// nonisolated(unsafe) static var count = 0\n"
        "// MainActor.assumeIsolated { refresh() }\n"
        'let text = "@preconcurrency import AVFoundation "\n'
        '"nonisolated(unsafe) MainActor.assumeIsolated"\n'
    )
    _expect(
        not parse_source(hatch_comments, "hidden.swift"),
        "comment/string text leaked into the new escape-hatch detectors",
    )
    cases.append("new hatches ignore comments and string literals")

    try:
        evaluate_sources({}, {"main.swift": "nonisolated(unsafe) = 1\n"})
    except ParseError:
        cases.append("unnamable nonisolated(unsafe) fails closed")
    else:
        raise AssertionError("unnamable nonisolated(unsafe) unexpectedly passed")

    try:
        evaluate_sources({}, {"main.swift": "@preconcurrency import\n"})
    except ParseError:
        cases.append("unnamed @preconcurrency import fails closed")
    else:
        raise AssertionError("unnamed @preconcurrency import unexpectedly passed")

    cases.extend(_run_variant_self_test())
    cases.extend(_run_declaration_extent_self_test())

    return cases


def _expect_variant(
    *,
    label: str,
    hatch: str,
    source: str,
    baseline: str | None = None,
    expected_new: int,
    expected_passed: bool,
    expect_detection: bool = True,
) -> None:
    """One legal-Swift variant: parsed as the hatch, with the given judgement."""
    evaluation = evaluate_sources(
        {} if baseline is None else {"main.swift": baseline},
        {"main.swift": source},
    )
    occurrences = tuple(
        occurrence for occurrence in evaluation.current if occurrence.hatch == hatch
    )
    _expect(
        bool(occurrences) == expect_detection,
        f"{label}: expected detection={expect_detection}, "
        f"got {len(occurrences)} {hatch} occurrence(s)",
    )
    _expect(
        len(evaluation.new) == expected_new,
        f"{label}: expected new={expected_new}, got {len(evaluation.new)}",
    )
    _expect(
        evaluation.passed == expected_passed,
        f"{label}: expected passed={expected_passed}, got {evaluation.passed}",
    )


def _run_variant_self_test() -> list[str]:
    """Legal Swift spellings of each hatch, and the judgement each one earns.

    The ticket named the canonical spelling of each construct; Swift accepts
    several. Every case here was checked against `swiftc -swift-version 6
    -typecheck` first, so a variant that is guarded is guarded because the
    compiler accepts it, not because it looked plausible. Variants the policy
    deliberately does not guard are listed in
    `docs/specs/core/verification-discipline.md`; the cases marked "ignored"
    below pin that documented boundary so it cannot drift silently.
    """
    cases: list[str] = []
    invariant = "// Safety invariant: single-owner state.\n"

    # `@preconcurrency import` with an access level (SE-0409) and with further
    # attributes, in either order, plus the qualified-kind forms.
    for label, import_line in (
        (
            "import access level internal",
            "@preconcurrency internal import AVFoundation",
        ),
        ("import access level public", "@preconcurrency public import AVFoundation"),
        ("import access level private", "@preconcurrency private import AVFoundation"),
        (
            "import access level fileprivate",
            "@preconcurrency fileprivate import AVFoundation",
        ),
        ("import access level package", "@preconcurrency package import AVFoundation"),
        (
            "import attribute and access level",
            "@preconcurrency @testable internal import AVFoundation",
        ),
        (
            "import access level then attribute",
            "@preconcurrency internal @testable import AVFoundation",
        ),
        (
            "import access level with qualified kind",
            "@preconcurrency public import struct Foundation.Date",
        ),
        (
            "import access level across lines",
            "@preconcurrency\ninternal\nimport AVFoundation",
        ),
    ):
        _expect_variant(
            label=label,
            hatch=HATCH_PRECONCURRENCY_IMPORT,
            source=import_line + "\n",
            expected_new=1,
            expected_passed=False,
        )
        _expect_variant(
            label=label + " with invariant",
            hatch=HATCH_PRECONCURRENCY_IMPORT,
            source=invariant + import_line + "\n",
            expected_new=1,
            expected_passed=True,
        )
        cases.append(f"{label} is a guarded @preconcurrency import")

    # A declaration attribute, not an import: must stay out of this hatch.
    _expect_variant(
        label="@preconcurrency declaration attribute ignored",
        hatch=HATCH_PRECONCURRENCY_IMPORT,
        source="@preconcurrency\nprotocol Legacy {}\n",
        expected_new=0,
        expected_passed=True,
        expect_detection=False,
    )
    cases.append("@preconcurrency on a declaration is not an import")

    # `nonisolated(unsafe)` storage with several bindings: each added binding is
    # new unchecked state, and the shapes that merely *contain* commas (generic
    # argument lists, tuple types, call arguments, closure parameters) are not
    # split into extra bindings.
    # Each case grows one existing declaration by one binding, which is exactly
    # the shape the ratchet has to catch: the declaration is not new, but the
    # unchecked state it introduces is.
    for label, before, after in (
        (
            "two bindings",
            "nonisolated(unsafe) static var a = 1",
            "nonisolated(unsafe) static var a = 1, b = 2",
        ),
        (
            "two typed bindings",
            "nonisolated(unsafe) static var a: Int = 1",
            "nonisolated(unsafe) static var a: Int = 1, b: Int = 2",
        ),
        (
            "generic second binding",
            "nonisolated(unsafe) static var a = 1",
            "nonisolated(unsafe) static var a = 1, b: Dictionary<String, Int> = [:]",
        ),
        (
            "generic first binding",
            "nonisolated(unsafe) static var a: Dictionary<String, Int> = [:]",
            "nonisolated(unsafe) static var a: Dictionary<String, Int> = [:], b = 2",
        ),
        (
            "closure second binding",
            "nonisolated(unsafe) static var a = 1",
            "nonisolated(unsafe) static var a = 1, "
            "b = { (x: Int, y: Int) in x + y }(1, 2)",
        ),
        (
            "let two bindings",
            "nonisolated(unsafe) static let a = 1",
            "nonisolated(unsafe) static let a = 1, b = 2",
        ),
        (
            "second binding on next line",
            "nonisolated(unsafe) static var a = 1",
            "nonisolated(unsafe) static var a = 1,\n    b = 2",
        ),
        # The shapes an earlier comma-based splitter silently passed. Each is
        # legal Swift; the guarded unit is the whole declaration, so any change
        # to it is a new occurrence.
        (
            "initializer with member access",
            "nonisolated(unsafe) static var a = name",
            "nonisolated(unsafe) static var a = name.prefix(3), b = 0",
        ),
        (
            "initializer with leading-dot member",
            "nonisolated(unsafe) static var a: Mode = .closed",
            "nonisolated(unsafe) static var a: Mode = .open, b = 0",
        ),
        (
            "initializer with selector literal",
            "nonisolated(unsafe) static var a = 0",
            "nonisolated(unsafe) static var a = #selector(f), b = 0",
        ),
        (
            "tuple-pattern second binding",
            "nonisolated(unsafe) var seen = 0",
            "nonisolated(unsafe) var seen = 0, (p, q) = (1, 2)",
        ),
        (
            "three-argument generic type",
            "nonisolated(unsafe) static var a: T3<A, B, C>? = nil",
            "nonisolated(unsafe) static var a: T3<A, D, C>? = nil",
        ),
    ):
        baseline = f"enum Store {{\n  {before}\n}}\n"
        source = f"enum Store {{\n  {after}\n}}\n"
        _expect_variant(
            label="multi-binding " + label,
            hatch=HATCH_NONISOLATED_UNSAFE,
            source=source,
            baseline=baseline,
            expected_new=1,
            expected_passed=False,
        )
        _expect_variant(
            label="multi-binding " + label + " with invariant",
            hatch=HATCH_NONISOLATED_UNSAFE,
            source=invariant + source,
            baseline=baseline,
            expected_new=1,
            expected_passed=True,
        )
        cases.append(f"multi-binding {label} counts the extra binding as new")

    for label, single in (
        (
            "generic argument list",
            "nonisolated(unsafe) static var a: Dictionary<String, Int> = [:]",
        ),
        (
            "generic list with spaced comma",
            "nonisolated(unsafe) static var a: Dictionary<String , Int> = [:]",
        ),
        (
            "tuple type",
            'nonisolated(unsafe) static var a: (Int, String) = (0, "")',
        ),
        (
            "array of tuple and closure types",
            "nonisolated(unsafe) static var a: [(Int, String, () -> Void)] = []",
        ),
        (
            "comparison initializer",
            "nonisolated(unsafe) static var a = 1 < 2",
        ),
        (
            "argument list in initializer",
            "nonisolated(unsafe) static var a: Int = max(1, 2)",
        ),
        (
            "computed property with generic type",
            "nonisolated(unsafe) static var a: Dictionary<String, Int> { [:] }",
        ),
    ):
        source = f"enum Store {{\n  {single}\n}}\n"
        _expect_variant(
            label="single binding " + label,
            hatch=HATCH_NONISOLATED_UNSAFE,
            source=source,
            baseline=source,
            expected_new=0,
            expected_passed=True,
        )
        cases.append(f"single binding with {label} stays one binding")

    # The reviewer's false-red shapes: code that follows the declaration must
    # never be read as part of it. Each of these used to turn the run red and
    # blame the declaration above.
    for label, base_body, head_body in (
        (
            "if with comma condition and == after declaration",
            "nonisolated(unsafe) var failures: [String] = []\n",
            "nonisolated(unsafe) var failures: [String] = []\n"
            "if CommandLine.arguments.count > 9, failures == [] { exit(2) }\n",
        ),
        (
            "if with comma condition in a function",
            "nonisolated(unsafe) var failures: [String] = []\n",
            "nonisolated(unsafe) var failures: [String] = []\n"
            "if a, b == c { }\n",
        ),
        (
            "guard after declaration",
            "func run() {\n  nonisolated(unsafe) var seen = 0\n}\n",
            "func run() {\n  nonisolated(unsafe) var seen = 0\n"
            "  guard ok, n == 0 else { return }\n}\n",
        ),
        (
            "renamed variable in a later guard",
            "func run() {\n  nonisolated(unsafe) var seen = 0\n"
            "  guard ok, n == 0 else { return }\n}\n",
            "func run() {\n  nonisolated(unsafe) var seen = 0\n"
            "  guard ok, k == 0 else { return }\n}\n",
        ),
        (
            "call with comma arguments after declaration",
            "nonisolated(unsafe) var failures: [String] = []\n",
            "nonisolated(unsafe) var failures: [String] = []\n"
            "doThing(1, 2)\n",
        ),
        (
            "function after declaration",
            "nonisolated(unsafe) var failures: [String] = []\n",
            "nonisolated(unsafe) var failures: [String] = []\n"
            "func helper() {}\n",
        ),
    ):
        _expect_variant(
            label="following code " + label,
            hatch=HATCH_NONISOLATED_UNSAFE,
            source=head_body,
            baseline=base_body,
            expected_new=0,
            expected_passed=True,
        )
        cases.append(f"code after a declaration is not absorbed: {label}")

    # The extent must stop at a line that ends a complete declaration. A
    # trailing `?`, `!`, or generic `>` ends one, so the declaration text must
    # not run into the next declaration; a `,` or `:` still continues it.
    # Over-reading hides nothing on its own -- every `nonisolated(unsafe)` token
    # yields its own site regardless of the previous declaration's extent -- but
    # it does widen the identity, which turns unrelated edits into "new".
    for label, first_line, continues in (
        ("optional type", "nonisolated(unsafe) static var a: TimeZone?", False),
        (
            "optional function type",
            "nonisolated(unsafe) static var a: (() -> TimeZone)?",
            False,
        ),
        (
            "generic type",
            "nonisolated(unsafe) static var a: Dictionary<String, Int>",
            False,
        ),
        ("implicitly unwrapped", "nonisolated(unsafe) static var a: TimeZone!", False),
        ("trailing comma", "nonisolated(unsafe) static var a = 1,", True),
        ("trailing colon", "nonisolated(unsafe) static var a:", True),
    ):
        source = (
            f"enum Store {{\n  {first_line}\n"
            "  nonisolated(unsafe) static var b = 2\n}\n"
        )
        occurrences = [
            occurrence
            for occurrence in parse_source(source, "extent.swift")
            if occurrence.hatch == HATCH_NONISOLATED_UNSAFE
        ]
        _expect(
            len(occurrences) == 2,
            f"declaration extent ({label}): expected two declarations, "
            f"got {len(occurrences)}",
        )
        first = occurrences[0].identity.display
        absorbed = "nonisolated ( unsafe ) static var b" in first
        _expect(
            absorbed == continues,
            f"declaration extent ({label}): expected the next declaration to be "
            f"{'absorbed' if continues else 'left alone'}",
        )
        cases.append(f"declaration extent stops correctly at {label}")

    # `MainActor.assumeIsolated` spellings: the shared-instance method and the
    # backticked member are the same call; another actor's method is not.
    for label, call in (
        ("shared instance method", "MainActor.shared.assumeIsolated { _ in }"),
        (
            "shared instance method across lines",
            "MainActor\n    .shared\n    .assumeIsolated { _ in }",
        ),
        ("backticked member", "MainActor.`assumeIsolated` { }"),
        ("backticked actor and member", "`MainActor`.`assumeIsolated` { }"),
        ("qualified actor", "Swift.MainActor.assumeIsolated { }"),
    ):
        source = f"func install() {{\n  {call}\n}}\n"
        _expect_variant(
            label="assumeIsolated " + label,
            hatch=HATCH_ASSUME_ISOLATED,
            source=source,
            expected_new=1,
            expected_passed=False,
        )
        _expect_variant(
            label="assumeIsolated " + label + " with invariant",
            hatch=HATCH_ASSUME_ISOLATED,
            source=invariant + source,
            expected_new=1,
            expected_passed=True,
        )
        cases.append(f"{label} is a guarded MainActor.assumeIsolated")

    _expect(
        not any(
            occurrence.hatch == HATCH_ASSUME_ISOLATED
            for occurrence in parse_source(
                "func install() { worker.assumeIsolated { } }\n", "other.swift"
            )
        ),
        "an unrelated actor's assumeIsolated was taken for MainActor's",
    )
    cases.append("another actor's assumeIsolated is not guarded")

    # Documented boundary: these legal spellings are deliberately not traced.
    for label, source in (
        (
            "typealias to MainActor",
            "typealias M = MainActor\nfunc install() { M.assumeIsolated { } }\n",
        ),
        (
            "string interpolation",
            'let text = "\\(MainActor.assumeIsolated { 0 })"\n',
        ),
        (
            "unrelated actor",
            "func install(a: Worker) { a.assumeIsolated { } }\n",
        ),
    ):
        _expect(
            not parse_source(source, "ignored.swift"),
            f"{label}: traceable spelling became untraceable",
        )
        cases.append(f"{label} is documented as unguarded")

    # Tuple-pattern storage cannot be named; it must fail closed, not pass.
    try:
        evaluate_sources(
            {},
            {
                "main.swift": (
                    "enum Store {\n"
                    "  nonisolated(unsafe) static var (a, b) = (1, 2)\n"
                    "}\n"
                )
            },
        )
    except ParseError:
        cases.append("tuple-pattern nonisolated(unsafe) storage fails closed")
    else:
        raise AssertionError("tuple-pattern nonisolated(unsafe) storage passed")

    return cases


# Declaration-extent cases, one or more per row of the continuation table
# above `_declaration_end` (E1-E6, S1-S6, plus `;` and a string literal). Each case is a
# function body before and after one edit. A red case edits the part of a
# `nonisolated(unsafe)` declaration that sits past a line break, so it is only
# caught if the break is read as a continuation. A green case edits the
# statement that follows a complete declaration, so it is only left alone if
# the break is read as an end. Every body, wrapped in `_EXTENT_PRELUDE` and
# `_EXTENT_EPILOGUE`, was checked with `swiftc -swift-version 6 -typecheck`.
_EXTENT_PRELUDE = (
    "func h() throws -> Int { 1 }\n"
    "func g(flag: Bool, x: Int?, z: Int, o: Any) {\n"
    "  var p = 0, q = 0\n"
)
_EXTENT_EPILOGUE = "  _ = (p, q)\n}\n"
_D = "  nonisolated(unsafe) var "
_EXTENT_CASES: tuple[tuple[str, str, str, str, bool], ...] = (
    # (table row, label, body before, body after, expect red)
    ("E1", "trailing comma, edit the next binding",
     _D + "a = 1,\n      b = 2\n", _D + "a = 1,\n      b = 3\n", True),
    ("E1", "trailing comma, edit the next statement",
     _D + "a = 1,\n      b = 2\n  p = a\n", _D + "a = 1,\n      b = 2\n  q = a\n", False),
    ("E1", "trailing colon, edit the type line",
     _D + "a:\n      Int = 1\n", _D + "a:\n      Int = 2\n", True),
    ("E1", "trailing colon, edit the next statement",
     _D + "a:\n      Int = 1\n  p = a\n", _D + "a:\n      Int = 1\n  q = a\n", False),
    ("E2", "trailing =, edit the value",
     _D + "a =\n      1\n", _D + "a =\n      2\n", True),
    ("E2", "trailing =, edit the next statement",
     _D + "a =\n      1\n  p = a\n", _D + "a =\n      1\n  q = a\n", False),
    ("E2", "trailing ??, edit the fallback",
     _D + "c = x ??\n      3\n", _D + "c = x ??\n      z\n", True),
    ("E2", "trailing ternary ?, edit the branches",
     _D + "t = flag ?\n      1 : 2\n", _D + "t = flag ?\n      1 : 3\n", True),
    ("E2", "trailing spaced ->, edit the result",
     _D + "f: (Int) ->\n      Int = { $0 + 1 }\n",
     _D + "f: (Int) ->\n      Int = { $0 + 2 }\n", True),
    ("E2", "trailing comparison >, edit the operand",
     _D + "b = z >\n      1\n", _D + "b = z >\n      2\n", True),
    ("E2", "trailing &&, edit the operand",
     _D + "d = flag &&\n      z > 0\n", _D + "d = flag &&\n      z > 1\n", True),
    ("E2", "trailing ??, edit the next statement",
     _D + "c = x ??\n      3\n  p = c\n", _D + "c = x ??\n      3\n  q = c\n", False),
    ("E3", "trailing as?, edit the type",
     _D + "v = o as?\n      Int\n", _D + "v = o as?\n      String\n", True),
    ("E3", "trailing is, edit the type",
     _D + "i = o is\n      Int\n", _D + "i = o is\n      String\n", True),
    ("E3", "trailing try?, edit the call",
     _D + "w = try?\n      h()\n", _D + "w = try?\n      h() + 1\n", True),
    ("E3", "trailing as?, edit the next statement",
     _D + "v = o as?\n      Int\n  p = 1\n", _D + "v = o as?\n      Int\n  p = 2\n", False),
    ("E4", "optional type, next line starts with =",
     _D + "t: Int?\n      = 1\n", _D + "t: Int?\n      = 2\n", True),
    ("E4", "force unwrap, next line starts with .",
     _D + "u = x!\n      .description\n", _D + "u = x!\n      .magnitude\n", True),
    ("E4", "generic close, next line starts with =",
     _D + "m: Dictionary<String, Int>\n      = [:]\n",
     _D + 'm: Dictionary<String, Int>\n      = ["a": 1]\n', True),
    ("E4", "optional type, then a tuple assignment",
     _D + "t: Int? = nil\n  (p, q) = (1, 2)\n", _D + "t: Int? = nil\n  (p, q) = (1, 3)\n", False),
    ("E4", "force unwrap, then a tuple assignment",
     _D + "u = x!\n  (p, q) = (1, 2)\n", _D + "u = x!\n  (p, q) = (1, 3)\n", False),
    ("E4", "generic close, then an assignment",
     _D + "m: Dictionary<String, Int>\n  m = [:]\n",
     _D + 'm: Dictionary<String, Int>\n  m = ["a": 1]\n', False),
    ("E4", "postfix range, then an array statement",
     _D + "r = 1...\n  [p, q].forEach { _ in }\n",
     _D + "r = 1...\n  [q, p].forEach { _ in }\n", False),
    ("E5", "trailing attached ->, edit the result",
     _D + "f: (Int)->\n      Int = { $0 + 1 }\n",
     _D + "f: (Int)->\n      Int = { $0 + 2 }\n", True),
    ("E5", "open generic argument list, edit the arguments",
     _D + "m: Dictionary<\n      String, Int> = [:]\n",
     _D + "m: Dictionary<\n      String, Double> = [:]\n", True),
    ("E5", "open generic argument list, edit the next statement",
     _D + "m: Dictionary<\n      String, Int> = [:]\n  p = m.count\n",
     _D + "m: Dictionary<\n      String, Int> = [:]\n  q = m.count\n", False),
    ("E6", "plain operand, edit the declaration line",
     _D + "a = 0\n  (p, q) = (1, 2)\n", _D + "a = 0, b = 1\n  (p, q) = (1, 2)\n", True),
    ("E6", "plain operand, then a tuple assignment",
     _D + "a = 0\n  (p, q) = (1, 2)\n", _D + "a = 0\n  (p, q) = (1, 3)\n", False),
    ("S1", "leading comma, edit the next binding",
     _D + "a = 1\n      , b = 2\n", _D + "a = 1\n      , b = 3\n", True),
    ("S1", "leading ternary :, edit the branch",
     _D + "t = flag ? 1\n      : 2\n", _D + "t = flag ? 1\n      : 3\n", True),
    ("S1", "leading ., edit the member",
     _D + "s = z\n      .description\n", _D + "s = z\n      .magnitude\n", True),
    ("S1", "leading =, edit the value",
     _D + "a: Int\n      = 1\n", _D + "a: Int\n      = 2\n", True),
    ("S1", "leading ->, edit the result",
     _D + "f: (Int)\n      -> Int = { $0 + 1 }\n",
     _D + "f: (Int)\n      -> Int = { $0 + 2 }\n", True),
    ("S1", "leading attached ->, edit the result",
     _D + "f: (Int)\n      ->Int = { $0 + 1 }\n",
     _D + "f: (Int)\n      ->Int = { $0 + 2 }\n", True),
    ("S1", "leading {, edit the observer",
     _D + "a = 0\n  {\n      didSet { p = 1 }\n  }\n",
     _D + "a = 0\n  {\n      didSet { p = 2 }\n  }\n", True),
    ("S1", "leading ., edit the next statement",
     _D + "s = z\n      .description\n  p = 1\n",
     _D + "s = z\n      .description\n  p = 2\n", False),
    ("S2", "leading ??, edit the fallback",
     _D + "c = x\n      ?? 3\n", _D + "c = x\n      ?? z\n", True),
    ("S2", "leading ??, add a binding after it",
     _D + "c = x\n      ?? 3\n", _D + "c = x\n      ?? 3, d = 0\n", True),
    ("S2", "leading ternary ?, edit the branch",
     _D + "t = flag\n      ? 1\n      : 2\n", _D + "t = flag\n      ? 3\n      : 2\n", True),
    ("S2", "leading ternary ?, add a binding after it",
     _D + "t = flag\n      ? 1\n      : 2\n", _D + "t = flag\n      ? 1\n      : 2, b = 0\n", True),
    ("S2", "leading +, edit the operand",
     _D + "e = z\n      + 1\n", _D + "e = z\n      + 2\n", True),
    ("S2", "leading &&, edit the operand",
     _D + "k = flag\n      && z > 0\n", _D + "k = flag\n      && z > 1\n", True),
    ("S2", "leading ==, edit the operand",
     _D + "l = z\n      == 1\n", _D + "l = z\n      == 2\n", True),
    ("S2", "leading ??, edit the next statement",
     _D + "c = x\n      ?? 3\n  p = c\n", _D + "c = x\n      ?? 3\n  q = c\n", False),
    ("S3", "leading prefix -, edit the declaration line",
     _D + "a = 1\n  -z\n", _D + "a = 2\n  -z\n", True),
    ("S3", "leading prefix -, edit that statement",
     _D + "a = 1\n  -z\n", _D + "a = 1\n  -p\n", False),
    ("S3", "leading prefix !, edit that statement",
     _D + "a = 1\n  !flag ? print(1) : print(2)\n",
     _D + "a = 1\n  !flag ? print(1) : print(3)\n", False),
    ("S4", "leading is, edit the type",
     _D + "i = o\n      is Int\n", _D + "i = o\n      is String\n", True),
    ("S4", "leading as?, edit the type",
     _D + "v = o\n      as? Int\n", _D + "v = o\n      as? String\n", True),
    ("S4", "leading else of an if expression, edit the branch",
     _D + "y = if flag { 1 }\n      else { 2 }\n",
     _D + "y = if flag { 1 }\n      else { 3 }\n", True),
    ("S4", "leading as?, edit the next statement",
     _D + "v = o\n      as? Int\n  p = 1\n", _D + "v = o\n      as? Int\n  p = 2\n", False),
    ("S5", "postfix #if member chain, edit the first branch",
     _D + "b = z\n  #if os(macOS)\n      .description\n  #else\n      .description\n  #endif\n",
     _D + "b = z\n  #if os(macOS)\n      .magnitude\n  #else\n      .description\n  #endif\n",
     True),
    ("S5", "postfix #if member chain, edit the #else branch",
     _D + "b = z\n  #if os(macOS)\n      .description\n  #else\n      .description\n  #endif\n",
     _D + "b = z\n  #if os(macOS)\n      .description\n  #else\n      .magnitude\n  #endif\n",
     True),
    ("S5", "postfix #if member chain, edit the next statement",
     _D + "b = z\n  #if os(macOS)\n      .description\n  #endif\n  p = 1\n",
     _D + "b = z\n  #if os(macOS)\n      .description\n  #endif\n  p = 2\n", False),
    ("S5", "#if block of statements, edit inside it",
     _D + "a = 0\n  #if DEBUG\n  p = 1\n  #endif\n",
     _D + "a = 0\n  #if DEBUG\n  p = 2\n  #endif\n", False),
    ("S6", "leading (, edit the declaration line",
     _D + "a = 0\n  (p, q) = (1, 2)\n", _D + "a = 1\n  (p, q) = (1, 2)\n", True),
    ("S6", "leading ( tuple assignment, edit it",
     _D + "a = 0\n  (p, q) = (1, 2)\n", _D + "a = 0\n  (p, q) = (1, 3)\n", False),
    ("S6", "leading [ array statement, edit it",
     _D + "a = 0\n  [p, q].forEach { _ in }\n", _D + "a = 0\n  [q, p].forEach { _ in }\n", False),
    ("S6", "leading identifier, edit it",
     _D + "a = 0\n  p = 1\n", _D + "a = 0\n  p = 2\n", False),
    (";", "statement after ;, edit the declaration",
     _D + "a = 0; p = 1\n", _D + "a = 1; p = 1\n", True),
    (";", "statement after ;, edit it",
     _D + "a = 0; p = 1\n", _D + "a = 0; p = 2\n", False),
    ("string", "multi-line string initializer, add a binding after it",
     _D + 'a = """\n    text\n    """\n', _D + 'a = """\n    text\n    """, b = 0\n', True),    ("string", "multi-line string initializer, edit the next statement",
     _D + 'a = """\n    text\n    """\n  p = 1\n', _D + 'a = """\n    text\n    """\n  p = 2\n', False),
)


def _extent_fixture(body: str) -> str:
    return _EXTENT_PRELUDE + body + _EXTENT_EPILOGUE


def _run_declaration_extent_self_test() -> list[str]:
    cases: list[str] = []
    rows: dict[str, set[bool]] = {}
    for row, label, before, after, expect_red in _EXTENT_CASES:
        _expect_variant(
            label=f"extent {row} {label}",
            hatch=HATCH_NONISOLATED_UNSAFE,
            source=_extent_fixture(after),
            baseline=_extent_fixture(before),
            expected_new=1 if expect_red else 0,
            expected_passed=not expect_red,
        )
        rows.setdefault(row, set()).add(expect_red)
        verdict = "red" if expect_red else "green"
        cases.append(f"declaration extent {row}: {label} is {verdict}")
    for row, verdicts in rows.items():
        _expect(
            verdicts == {True, False},
            f"declaration extent {row}: needs both a red and a green case",
        )
    # A regex literal is not tokenized; a `)` inside one must not cut the
    # declaration short (`, b = 0` after it would then go unseen). The fixture
    # is valid Swift: `swiftc -swift-version 6 -typecheck` accepts it.
    try:
        evaluate_sources(
            {},
            {"main.swift": _extent_fixture(_D + "r = /a\\)/, b = 0\n")},
        )
    except ParseError:
        cases.append("declaration extent: an unmatched ) fails closed")
    else:
        raise AssertionError("declaration with an unmatched ) was read")
    # The same shapes the reviewer reported, on `static` storage in a type.
    for label, before, after in (
        (
            "multi-line ternary then a new binding",
            "static var a = flag\n    ? 1\n    : 2",
            "static var a = flag\n    ? 1\n    : 2, b = 0",
        ),
        (
            "leading ?? then a new binding",
            "static var c = x\n    ?? 3",
            "static var c = x\n    ?? 3, d = 0",
        ),
    ):
        _expect_variant(
            label=f"extent static {label}",
            hatch=HATCH_NONISOLATED_UNSAFE,
            source=f"enum Store {{\n  nonisolated(unsafe) {after}\n}}\n",
            baseline=f"enum Store {{\n  nonisolated(unsafe) {before}\n}}\n",
            expected_new=1,
            expected_passed=False,
        )
        cases.append(f"declaration extent static: {label} is red")
    return cases


# The `@unchecked Sendable` report exactly as the pre-ticket-18 script printed
# it for each scenario. The ticket requires that this check keeps its existing
# behaviour, so these blocks are a golden fixture: the report may gain lines
# for the three added hatches, but every line recorded here must still appear,
# in this order, with the same verdict and the same exit code.
_LEGACY_REPORT_CASES: tuple[
    tuple[str, dict[str, str], dict[str, str], str, int], ...
] = (
    (
        "clean tree",
        {"Sources/a.swift": "final class Foo: @unchecked Sendable {\n}\n"},
        {"Sources/a.swift": "final class Foo: @unchecked Sendable {\n}\n"},
        "Concurrency policy:\n"
        "production_current=1\n"
        "verification_current=0\n"
        "baseline_total=1\n"
        "current_total=1\n"
        "grandfathered=1\n"
        "new=0\n"
        "removed=0\n"
        "Concurrency policy passed: no new @unchecked Sendable conformances.\n",
        0,
    ),
    (
        "new conformance without invariant",
        {"Sources/a.swift": "final class Foo: @unchecked Sendable {\n}\n"},
        {
            "Sources/a.swift": "final class Foo: @unchecked Sendable {\n}\n"
            "final class Bar: @unchecked Sendable {\n}\n"
        },
        "Concurrency policy:\n"
        "production_current=2\n"
        "verification_current=0\n"
        "baseline_total=1\n"
        "current_total=2\n"
        "grandfathered=1\n"
        "new=1\n"
        "removed=0\n"
        "Sources/a.swift:3: class|Bar: new @unchecked Sendable lacks a nearby "
        "thread-safety invariant: class Bar : @ unchecked Sendable\n",
        1,
    ),
    (
        "new conformance with invariant",
        {"Sources/a.swift": "final class Foo: @unchecked Sendable {\n}\n"},
        {
            "Sources/a.swift": "final class Foo: @unchecked Sendable {\n}\n"
            "// Safety invariant: lock-protected state.\n"
            "final class Bar: @unchecked Sendable {\n}\n"
        },
        "Concurrency policy:\n"
        "production_current=2\n"
        "verification_current=0\n"
        "baseline_total=1\n"
        "current_total=2\n"
        "grandfathered=1\n"
        "new=1\n"
        "removed=0\n"
        "Concurrency policy passed: new conformances document their "
        "synchronization invariant.\n",
        0,
    ),
    (
        "conformance relocated from Sources to Verification",
        {"Sources/a.swift": "final class Foo: @unchecked Sendable {\n}\n"},
        {"Verification/b.swift": "final class Foo: @unchecked Sendable {\n}\n"},
        "Concurrency policy:\n"
        "production_current=0\n"
        "verification_current=1\n"
        "baseline_total=1\n"
        "current_total=1\n"
        "grandfathered=1\n"
        "new=0\n"
        "removed=0\n"
        "Existing conformances relocated without growing unsafe surface.\n"
        "Concurrency policy passed: no new @unchecked Sendable conformances.\n",
        0,
    ),
    (
        # The headline numbers must stay scoped to `@unchecked Sendable` even
        # when the other hatches are present in the same tree; without this
        # case, folding all four hatches into the headline would go unnoticed
        # everywhere else because the other fixtures contain only one hatch.
        "clean tree with the three added hatches present",
        {"Sources/a.swift": "final class Foo: @unchecked Sendable {\n}\n"},
        {
            "Sources/a.swift": "final class Foo: @unchecked Sendable {\n}\n",
            "Verification/b.swift": (
                "// Safety invariant: single-owner state.\n"
                "nonisolated(unsafe) var ledger = 0\n"
                "@preconcurrency internal import AVFoundation\n"
                "func install() { MainActor.assumeIsolated { } }\n"
            ),
        },
        "Concurrency policy:\n"
        "production_current=1\n"
        "verification_current=0\n"
        "baseline_total=1\n"
        "current_total=1\n"
        "grandfathered=1\n"
        "new=0\n"
        "removed=0\n"
        "Concurrency policy passed: no new @unchecked Sendable conformances.\n",
        0,
    ),
    (
        # The @unchecked part is unchanged, so its legacy block is the clean
        # tree's. The run still fails, because the added hatch below lacks an
        # invariant. Without that, a report that printed the legacy "passed"
        # line on a failing run would look identical here.
        "unchanged conformance with a failing added hatch",
        {"Sources/a.swift": "final class Foo: @unchecked Sendable {\n}\n"},
        {
            "Sources/a.swift": "final class Foo: @unchecked Sendable {\n}\n",
            "Verification/b.swift": "nonisolated(unsafe) var ledger = 0\n",
        },
        "Concurrency policy:\n"
        "production_current=1\n"
        "verification_current=0\n"
        "baseline_total=1\n"
        "current_total=1\n"
        "grandfathered=1\n"
        "new=0\n"
        "removed=0\n",
        1,
    ),
    (
        "conformance removed",
        {"Sources/a.swift": "final class Foo: @unchecked Sendable {\n}\n"},
        {},
        "Concurrency policy:\n"
        "production_current=0\n"
        "verification_current=0\n"
        "baseline_total=1\n"
        "current_total=0\n"
        "grandfathered=0\n"
        "new=0\n"
        "removed=1\n"
        "Concurrency policy passed: no new @unchecked Sendable conformances.\n",
        0,
    ),
)


# Report lines that belong to the three hatches added by ticket 18. They are
# removed before the legacy comparison so the `@unchecked Sendable` block can be
# compared line for line; the hatches' own output is covered by their own cases.
_ADDED_HATCH_REPORT_PREFIXES = (
    "nonisolated_unsafe_current=",
    "nonisolated_unsafe_new=",
    "preconcurrency_import_current=",
    "preconcurrency_import_new=",
    "assume_isolated_current=",
    "assume_isolated_new=",
    "Concurrency policy passed: no new nonisolated(unsafe), ",
    "Concurrency policy passed: new nonisolated(unsafe), ",
)
# Finding lines for the added hatches carry the hatch name in their identity,
# after the `path:line: ` prefix.
_ADDED_HATCH_IDENTITY_MARKERS = (
    ": nonisolated(unsafe) ",
    ": @preconcurrency import ",
    ": MainActor.assumeIsolated|",
)


def _legacy_lines(report: str) -> list[str]:
    return [
        line
        for line in report.splitlines()
        if not line.startswith(_ADDED_HATCH_REPORT_PREFIXES)
        and not any(marker in line for marker in _ADDED_HATCH_IDENTITY_MARKERS)
    ]


def _run_legacy_output_self_test() -> list[str]:
    """Pin the `@unchecked Sendable` report so it cannot drift.

    The ticket's scope is "extend the ratchet, do not rewrite it". Nothing else
    in the repo parses these numbers, so without this case a later edit could
    change the meaning of `production_current`, of the grandfather/removed
    arithmetic, or of the finding lines for the original hatch and only a human
    reading a diff would notice.

    The comparison is a line-for-line equality after dropping the lines the
    three added hatches contribute, not a subsequence test: a line that should
    not be there fails the case just as a missing line does. That is what makes
    "also prints a `passed` line while there is a finding" fail here. Which
    lines were dropped is a fixed list, so a *new* kind of spurious line still
    fails. The exit code is checked as well, since `_exit_code` is what CI
    consumes and an edit that stopped the added hatches from failing the run
    would otherwise stay green.
    """
    cases: list[str] = []
    for (
        label,
        baseline_files,
        current_files,
        legacy_report,
        legacy_exit_code,
    ) in _LEGACY_REPORT_CASES:
        evaluation = evaluate_sources(baseline_files, current_files)
        actual_lines = _legacy_lines(_display_report(evaluation))
        expected_lines = legacy_report.splitlines()
        _expect(
            actual_lines == expected_lines,
            f"legacy output drift ({label}): report is not byte-identical.\n"
            f"  expected: {expected_lines!r}\n"
            f"  actual:   {actual_lines!r}",
        )
        _expect(
            _exit_code(evaluation) == legacy_exit_code,
            f"legacy exit-code drift ({label}): expected "
            f"{legacy_exit_code}, got {_exit_code(evaluation)}",
        )
        cases.append(f"legacy @unchecked Sendable output unchanged: {label}")
    return cases


def _run_scope_mode_self_test() -> None:
    """Verification is optional only where the manifest declares no such target.

    The regression guarded here is fail-open: making Verification/
    unconditionally optional for the sanitized public tree would also let a
    private canonical checkout silently skip a Verification/ tree that had
    been deleted or renamed.
    """
    sandbox = Path(tempfile.mkdtemp(prefix="justsaid-concurrency-scope-"))
    try:
        canonical_complete = sandbox / "canonical-complete"
        _write_scope_fixture(
            canonical_complete,
            _SELF_TEST_CANONICAL_MANIFEST,
            ("Sources", VERIFICATION_ROOT),
        )
        _expect(
            _scope_paths(canonical_complete)
            == ("Sources/Fixture.swift", f"{VERIFICATION_ROOT}/Fixture.swift"),
            "canonical mode did not scan both scope roots",
        )

        canonical_missing = sandbox / "canonical-missing-verification"
        _write_scope_fixture(
            canonical_missing, _SELF_TEST_CANONICAL_MANIFEST, ("Sources",)
        )
        _expect_scope_error(
            canonical_missing,
            f"missing policy scope directory: {VERIFICATION_ROOT}",
            "canonical mode without Verification/",
        )

        public_missing = sandbox / "public-missing-verification"
        _write_scope_fixture(
            public_missing, _SELF_TEST_PUBLIC_MANIFEST, ("Sources",)
        )
        _expect(
            _scope_paths(public_missing) == ("Sources/Fixture.swift",),
            "public mode rejected a legitimately absent Verification/",
        )

        for label, manifest in (
            ("canonical", _SELF_TEST_CANONICAL_MANIFEST),
            ("public", _SELF_TEST_PUBLIC_MANIFEST),
        ):
            without_sources = sandbox / f"{label}-missing-sources"
            _write_scope_fixture(without_sources, manifest, ())
            _expect_scope_error(
                without_sources,
                "missing policy scope directory: Sources",
                f"{label} mode without Sources/",
            )

        without_manifest = sandbox / "missing-manifest"
        _write_scope_fixture(without_manifest, None, ("Sources",))
        _expect_scope_error(
            without_manifest,
            f"cannot read {PACKAGE_MANIFEST}",
            "checkout without a Package manifest",
        )
    finally:
        shutil.rmtree(sandbox, ignore_errors=True)


def _expect_counts(
    evaluation: Evaluation,
    *,
    new: int,
    removed: int,
    grandfathered: int,
    passed: bool,
    label: str,
) -> None:
    _expect(len(evaluation.new) == new, f"{label}: expected new={new}")
    _expect(evaluation.removed == removed, f"{label}: expected removed={removed}")
    _expect(
        evaluation.grandfathered == grandfathered,
        f"{label}: expected grandfathered={grandfathered}",
    )
    _expect(evaluation.passed == passed, f"{label}: unexpected pass state")


def run_self_test() -> int:
    plain_foo = "final class Foo: @unchecked Sendable {\n}\n"
    invariant_bar = (
        "// Safety invariant: lock-protected state.\n"
        "final class Bar: @unchecked Sendable {\n}\n"
    )
    cases: list[str] = []

    evaluation = evaluate_sources({"main.swift": plain_foo}, {"main.swift": plain_foo})
    _expect_counts(evaluation, new=0, removed=0, grandfathered=1, passed=True, label="A unchanged")
    cases.append("A unchanged")

    evaluation = evaluate_sources({"main.swift": plain_foo}, {"Foo.swift": plain_foo})
    _expect_counts(evaluation, new=0, removed=0, grandfathered=1, passed=True, label="B moved file")
    cases.append("B moved file")

    visibility_base = "fileprivate final class Foo: @unchecked Sendable {\n}\n"
    visibility_head = "internal final class Foo: @unchecked Sendable {\n}\n"
    evaluation = evaluate_sources({"main.swift": visibility_base}, {"Foo.swift": visibility_head})
    _expect_counts(
        evaluation, new=0, removed=0, grandfathered=1, passed=True, label="C visibility"
    )
    cases.append("C visibility-only relocation")

    evaluation = evaluate_sources(
        {"main.swift": plain_foo},
        {"main.swift": plain_foo + "final class Bar: @unchecked Sendable {\n}\n"},
    )
    _expect_counts(
        evaluation, new=1, removed=0, grandfathered=1, passed=False, label="D true new"
    )
    cases.append("D true new without invariant")

    evaluation = evaluate_sources(
        {"main.swift": plain_foo},
        {"main.swift": plain_foo + invariant_bar},
    )
    _expect_counts(
        evaluation, new=1, removed=0, grandfathered=1, passed=True, label="E invariant"
    )
    cases.append("E true new with invariant")

    evaluation = evaluate_sources(
        {"main.swift": plain_foo},
        {"main.swift": "final class Bar: @unchecked Sendable {\n}\n"},
    )
    _expect_counts(
        evaluation, new=1, removed=1, grandfathered=0, passed=False, label="F replacement"
    )
    cases.append("F count-neutral replacement")

    duplicate = plain_foo + plain_foo
    evaluation = evaluate_sources({"main.swift": plain_foo}, {"main.swift": duplicate})
    _expect_counts(
        evaluation, new=1, removed=0, grandfathered=1, passed=False, label="G duplicate"
    )
    cases.append("G duplicate growth")

    evaluation = evaluate_sources({"main.swift": plain_foo}, {})
    _expect_counts(
        evaluation, new=0, removed=1, grandfathered=0, passed=True, label="H removal"
    )
    cases.append("H removal-only change")

    evaluation = evaluate_sources(
        {"main.swift": plain_foo},
        {"main.swift": "final actor Foo: @unchecked Sendable {\n}\n"},
    )
    _expect_counts(
        evaluation, new=1, removed=1, grandfathered=0, passed=False, label="I kind"
    )
    cases.append("I declaration kind change")

    generic_base = "final class Foo<T>: @unchecked Sendable {\n}\n"
    generic_head = "final class Foo<T, U>: @unchecked Sendable {\n}\n"
    evaluation = evaluate_sources(
        {"main.swift": generic_base}, {"main.swift": generic_head}
    )
    _expect_counts(
        evaluation,
        new=1,
        removed=1,
        grandfathered=0,
        passed=False,
        label="generic identity change",
    )
    cases.append("generic identity change")

    conditional_base = (
        "extension Box: @unchecked Sendable where Element: Sendable {\n"
        "}\n"
    )
    evaluation = evaluate_sources(
        {"main.swift": conditional_base}, {"Box.swift": conditional_base}
    )
    _expect_counts(
        evaluation,
        new=0,
        removed=0,
        grandfathered=1,
        passed=True,
        label="K conditional move",
    )
    cases.append("K conditional conformance moved")

    conditional_to_unconditional = "extension Box: @unchecked Sendable {\n}\n"
    evaluation = evaluate_sources(
        {"main.swift": conditional_base},
        {"main.swift": conditional_to_unconditional},
    )
    _expect_counts(
        evaluation,
        new=1,
        removed=1,
        grandfathered=0,
        passed=False,
        label="L conditional to unconditional",
    )
    cases.append("L conditional to unconditional")

    evaluation = evaluate_sources(
        {"main.swift": conditional_to_unconditional},
        {"main.swift": conditional_base},
    )
    _expect_counts(
        evaluation,
        new=1,
        removed=1,
        grandfathered=0,
        passed=False,
        label="M unconditional to conditional",
    )
    cases.append("M unconditional to conditional")

    changed_constraint = conditional_base.replace(
        "Element: Sendable", "Element: Codable"
    )
    evaluation = evaluate_sources(
        {"main.swift": conditional_base}, {"main.swift": changed_constraint}
    )
    _expect_counts(
        evaluation,
        new=1,
        removed=1,
        grandfathered=0,
        passed=False,
        label="N changed where constraint",
    )
    cases.append("N changed where constraint")

    reformatted_constraint = (
        "extension Box: @unchecked Sendable where\n"
        "  Element: Sendable\n"
        "{\n}\n"
    )
    evaluation = evaluate_sources(
        {"main.swift": conditional_base}, {"main.swift": reformatted_constraint}
    )
    _expect_counts(
        evaluation,
        new=0,
        removed=0,
        grandfathered=1,
        passed=True,
        label="O where whitespace",
    )
    cases.append("O where whitespace-only reformat")

    generic_conditional_base = (
        "final class Box<T>: @unchecked Sendable where T: Sendable {\n}\n"
    )
    generic_conditional_head = generic_conditional_base.replace(
        "T: Sendable", "T: Codable"
    )
    evaluation = evaluate_sources(
        {"main.swift": generic_conditional_base},
        {"main.swift": generic_conditional_head},
    )
    _expect_counts(
        evaluation,
        new=1,
        removed=1,
        grandfathered=0,
        passed=False,
        label="P generic nominal where",
    )
    cases.append("P generic nominal trailing where change")

    try:
        evaluate_sources(
            {},
            {"main.swift": "extension Box: @unchecked Sendable where {\n}\n"},
        )
    except ParseError:
        cases.append("unparseable where boundary")
    else:
        raise AssertionError("unparseable where boundary unexpectedly passed")

    try:
        evaluate_sources({}, {"main.swift": "@unchecked Sendable\n"})
    except ParseError:
        cases.append("J unparseable declaration")
    else:
        raise AssertionError("J unparseable declaration unexpectedly passed")

    hidden_text = (
        "// @unchecked Sendable\n"
        "let text = \"@unchecked Sendable\"\n"
    )
    _expect(not parse_source(hidden_text, "hidden.swift"), "comment/string marker leaked")
    cases.append("comments and strings ignored")

    nested = "struct Outer {\n  final class Foo: @unchecked Sendable {\n  }\n}\n"
    qualified_head = nested.replace(
        "final class Foo", "// Safety invariant: lock-protected.\n  final class Foo"
    )
    evaluation = evaluate_sources({"main.swift": plain_foo}, {"main.swift": qualified_head})
    _expect_counts(
        evaluation, new=1, removed=1, grandfathered=0, passed=True, label="qualified"
    )
    _expect(
        evaluation.new[0].identity.qualified_name == "Outer.Foo",
        "qualified context did not distinguish Outer.Foo",
    )
    cases.append("qualified lexical context")

    extension_foo = "extension Foo: @unchecked Sendable {\n}\n"
    extension_outer = "extension Outer.Foo: @unchecked Sendable {\n}\n"
    evaluation = evaluate_sources(
        {"main.swift": extension_foo},
        {"main.swift": "// Safety invariant: serialized by owner.\n" + extension_outer},
    )
    _expect_counts(
        evaluation, new=1, removed=1, grandfathered=0, passed=True, label="extension target"
    )
    _expect(
        evaluation.new[0].identity.qualified_name == "Outer.Foo",
        "extension target qualification was not preserved",
    )
    cases.append("qualified extension target")

    try:
        evaluate_sources(
            {},
            {"main.swift": "let make = { final class Foo: @unchecked Sendable {} }\n"},
        )
    except ParseError:
        cases.append("ambiguous closure scope")
    else:
        raise AssertionError("ambiguous closure scope unexpectedly passed")

    try:
        evaluate_sources(
            {},
            {
                "main.swift": (
                    "let value = Thing.init { "
                    "final class Foo: @unchecked Sendable {} }\n"
                )
            },
        )
    except ParseError:
        cases.append("member initializer closure scope")
    else:
        raise AssertionError("member initializer closure scope unexpectedly passed")

    try:
        evaluate_sources(
            {},
            {
                "main.swift": (
                    "let `func` = { final class Foo: @unchecked Sendable {} }\n"
                )
            },
        )
    except ParseError:
        cases.append("escaped keyword closure scope")
    else:
        raise AssertionError("escaped keyword closure scope unexpectedly passed")

    named_local = "func make() { final class Foo: @unchecked Sendable {} }\n"
    evaluation = evaluate_sources(
        {"main.swift": named_local}, {"moved.swift": named_local}
    )
    _expect_counts(
        evaluation, new=0, removed=0, grandfathered=1, passed=True, label="named scope"
    )
    _expect(
        evaluation.current[0].identity.qualified_name == "<function:func make ( )>.Foo",
        "named function scope was not retained in identity",
    )
    cases.append("named lexical scope")

    conditional_local = (
        "import Foundation\n"
        "#if DEBUG\n"
        "func make() { final class Foo: @unchecked Sendable {} }\n"
        "#endif\n"
    )
    evaluation = evaluate_sources(
        {"main.swift": conditional_local}, {"moved.swift": conditional_local}
    )
    _expect_counts(
        evaluation,
        new=0,
        removed=0,
        grandfathered=1,
        passed=True,
        label="import and conditional function scope",
    )
    cases.append("import and conditional function scope")

    overloaded_base = (
        "func f(_ x: Int) { final class Foo: @unchecked Sendable {} }\n"
        "func f(_ x: String) { final class Foo: @unchecked Sendable {} }\n"
    )
    overloaded_head = (
        "func f(_ x: Int) { final class Foo: @unchecked Sendable {} }\n"
        "func f(_ x: Bool) { final class Foo: @unchecked Sendable {} }\n"
    )
    evaluation = evaluate_sources(
        {"main.swift": overloaded_base}, {"main.swift": overloaded_head}
    )
    _expect_counts(
        evaluation,
        new=1,
        removed=1,
        grandfathered=1,
        passed=False,
        label="overloaded function scopes",
    )
    _expect(
        evaluation.new[0].identity.qualified_name
        == "<function:func f ( _ x : Bool )>.Foo",
        "function signature was not retained in identity",
    )
    cases.append("overloaded function scopes")

    declaration_boundary = (
        "func first()\n"
        "func second() { final class Foo: @unchecked Sendable {} }\n"
    )
    evaluation = evaluate_sources(
        {"main.swift": declaration_boundary},
        {"moved.swift": declaration_boundary},
    )
    _expect_counts(
        evaluation,
        new=0,
        removed=0,
        grandfathered=1,
        passed=True,
        label="function body boundary",
    )
    _expect(
        evaluation.current[0].identity.qualified_name
        == "<function:func second ( )>.Foo",
        "bodyless function borrowed a later declaration body",
    )
    cases.append("function body declaration boundary")

    cases.extend(_run_escape_hatch_self_test())

    cases.extend(_run_legacy_output_self_test())

    _run_scope_mode_self_test()
    cases.append("scope roots are mode-aware and fail closed")

    probes = [
        "DictionaryEntry.parseAll(try d.load())",
        "try outboundNames.dictionary.load()",
        "try Data(contentsOf: d.fileURL)",
        "let read = d.loadEntries; try read()",
        "try d.update { lines in send(lines); return lines }",
        "let url = DictionaryStore.defaultFileURL()",
        "try d.rawDictionaryLines",
        "try Data(contentsOf: d.dictionaryFileURL)",
        "let edit = d.updateDictionaryLines",
        "try d.transact(roster: r) { _, lines, _ in send(lines) }",
        "let store = outboundNames.dictionary",
        'try Data(contentsOf: base.appendingPathComponent("词典.txt"))',
    ]
    missed = []
    for body in probes:
        source = f"func send(d: DictionaryStore, outboundNames: OutboundNames) throws {{ {body} }}"
        if not direct_dictionary_reads({"Sources/Probe.swift": source}):
            missed.append(body)
    _expect(not missed, f"unblocked dictionary reads: {missed}")
    cases.append("raw dictionary reads must go through OutboundNames")

    print("Concurrency policy self-test:")
    for case in cases:
        print(f"PASS {case}")
    print("CONCURRENCY_POLICY_SELF_TEST_PASS")
    return 0


def _exit_code(evaluation: Evaluation) -> int:
    """The exit code this evaluation must produce: 0 pass, 1 findings, 2 error."""
    return 0 if evaluation.passed else 1


def direct_dictionary_reads(files: Mapping[str, str]) -> list[str]:
    """Each approved raw read may occur once. Include method references and transaction closures."""
    core = "Sources/JustSaidCore"
    ui = "Sources/JustSaidUI/Views"
    allowed = {
        (f"{core}/Voiceprint/VoiceprintImportQueue.swift", "listen", "dictionary", "loadEntries"),
        (f"{core}/Voiceprint/LiveVoiceprintReview.swift", "run", "dictionary", "loadEntries"),
        (f"{ui}/MeetingLibraryModel+Naming.swift", "rosterForms", "dictionaryStore", "loadEntries"),
        (f"{ui}/MeetingLibraryModel+Naming.swift", "allRosterForms", "dictionaryStore", "loadEntries"),
        (f"{core}/Persistence/OutboundNames.swift", "rows", "dictionary", "rawDictionaryLines"),
        (f"{core}/Persistence/RosterTerms.swift", "snapshot", "dictionary", "rawDictionaryLines"),
        (f"{ui}/Roster/RosterPageModel.swift", "prepareIntro", "terms", "rawDictionaryLines"),
        (f"{ui}/DictionarySettingsView.swift", "", "store", "dictionaryFileURL"),
        (f"{ui}/MainWorkspaceView.swift", "init", "dictionaryStore", "dictionaryFileURL"),
        (f"{core}/Persistence/DictionaryStore.swift", "", "DictionaryStore", "defaultFileURL"),
        (f"{core}/Persistence/HarvestIgnoreStore.swift", "defaultFileURL", "DictionaryStore", "defaultFileURL"),
        (f"{core}/Todos/TodoStore.swift", "defaultFileURL", "DictionaryStore", "defaultFileURL"),
        (f"{core}/Persistence/MeetingTagRenamer.swift", "writeRoster", "dictionary", "transact"),
    }
    for name in ("undo", "resolve", "editTerms", "setSpelling", "removePerson", "move", "accept"):
        allowed.add((f"{core}/Persistence/RosterTerms.swift", name, "dictionary", "transact"))
    for name in ("finishLocalPublication", "runLiveTranscript"):
        allowed.add((f"{core}/PostMeeting/PostMeetingPipeline.swift", name, "outboundNames", "dictionary"))

    guarded = {"loadEntries", "rawDictionaryLines", "dictionaryFileURL", "updateDictionaryLines", "transact"}
    markers = guarded | {"DictionaryStore", "dictionary", "词典.txt", "DictionaryEntry.parseAll"}
    findings = []
    for path, source in files.items():
        if not path.startswith("Sources/") or not any(word in source for word in markers):
            continue
        tokens = tokenize(source)
        scopes = _parse_function_scopes(tokens, _brace_pairs(tokens))
        # Also diagnose the former API in source snippets before Swift rejects private access.
        stores = {"dictionary", "dictionaryStore"}
        stores.update(tokens[i - 2].value for i, t in enumerate(tokens)
                      if i >= 2 and t.value == "DictionaryStore" and tokens[i - 1].value in (":", "="))
        for index, token in enumerate(tokens):
            if token.kind == "string" and "词典.txt" in token.value and path != f"{core}/Persistence/DictionaryStore.swift":
                findings.append(f"{path}:{token.line}: direct dictionary path bypasses OutboundNames")
            if index < 2 or tokens[index - 1].value != ".":
                continue
            receiver = tokens[index - 2].value
            member = token.value
            if member == "load" and any(t.value == "parseAll" for t in tokens[max(0, index - 6):index]):
                findings.append(f"{path}:{token.line}: parsing a raw load bypasses OutboundNames")
                continue
            if member not in guarded and not (
                (member == "defaultFileURL" and receiver == "DictionaryStore")
                or (member == "dictionary" and receiver == "outboundNames")
                or (member in {"load", "update", "fileURL"} and receiver in stores)
            ):
                continue
            function = next((scope.name for scope in reversed(scopes)
                             if scope.open_index < index < scope.close_index), "")
            site = (path, function, receiver, member)
            if site in allowed:
                allowed.remove(site)
            else:
                findings.append(f"{path}:{token.line}: direct {member} bypasses OutboundNames")
    return findings


def run_policy() -> int:
    try:
        current_files = _read_current_sources()
        findings = direct_dictionary_reads(current_files)
        if findings:
            print("\n".join(findings), file=sys.stderr)
            return 1
        baseline_files = _read_baseline_sources()
        evaluation = evaluate_sources(baseline_files, current_files)
    except PolicyError as error:
        print(f"Concurrency policy FAIL_CLOSED: {error}", file=sys.stderr)
        return 2

    print(_display_report(evaluation))
    return _exit_code(evaluation)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--self-test",
        action="store_true",
        help="run in-memory parser and multiset fixtures without Git",
    )
    arguments = parser.parse_args()
    if arguments.self_test:
        try:
            return run_self_test()
        except (AssertionError, PolicyError) as error:
            print(f"Concurrency policy self-test failed: {error}", file=sys.stderr)
            return 1
    return run_policy()


if __name__ == "__main__":
    raise SystemExit(main())

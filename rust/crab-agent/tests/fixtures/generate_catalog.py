#!/usr/bin/env python3
"""Extract ToolCatalog.all's descriptor values into the checked Rust fixture."""

from __future__ import annotations

import hashlib
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[4]
SOURCE = ROOT / "Sources/AgentSurface/ToolCatalog.swift"
ENGINE = ROOT / "Sources/EngineBridge/EngineTab.swift"
OUTPUT = Path(__file__).with_name("catalog.json")
DESKTOP_EXTENSION = {
    "name": "list_bookmarks",
    "title": "List bookmarks",
    "summary": "Recent bookmarks recorded for this session's own profile.",
    "inputSchema": (
        '{"type":"object","properties":{"limit":{"type":"integer","minimum":1,'
        '"maximum":200,"default":50},"profile_id":{"type":"string","description":'
        '"Must be this session\'s profile (pf_*); other profiles are refused."}},'
        '"required":[]}'
    ),
    "returnsPageContent": True,
}
PROFILE_ID_PROPERTY = {
    "type": "string",
    "description": "Must be this session's profile (pf_*); other profiles are refused.",
}


def skip_string(source: str, index: int) -> int:
    """Return the byte position immediately after a Swift string literal."""
    hashes = 0
    while index + hashes < len(source) and source[index + hashes] == "#":
        hashes += 1
    quote = index + hashes
    if quote >= len(source) or source[quote] != '"':
        raise ValueError("expected Swift string")
    raw = hashes > 0
    i = quote + 1
    while i < len(source):
        if source[i] == '"':
            if source.startswith("#" * hashes, i + 1):
                return i + 1 + hashes
            if not raw and hashes == 0:
                return i + 1
        if source[i] == "\\" and not raw:
            i += 2
        else:
            i += 1
    raise ValueError("unterminated Swift string")


def find_calls(source: str, start: int, end: int) -> list[tuple[int, int]]:
    calls = []
    needle = "ToolDescriptor("
    cursor = start
    while True:
        at = source.find(needle, cursor, end)
        if at < 0:
            return calls
        opening = at + len(needle) - 1
        depth = 1
        i = opening + 1
        while i < end and depth:
            if source[i] == '"' or source[i] == '#':
                marker = i
                while marker < end and source[marker] == '#':
                    marker += 1
                if marker < end and source[marker] == '"':
                    i = skip_string(source, i)
                    continue
            if source.startswith("//", i):
                newline = source.find("\n", i)
                i = end if newline < 0 else newline + 1
                continue
            if source.startswith("/*", i):
                close = source.find("*/", i + 2)
                i = end if close < 0 else close + 2
                continue
            if source[i] == "(":
                depth += 1
            elif source[i] == ")":
                depth -= 1
            i += 1
        if depth:
            raise ValueError("unterminated ToolDescriptor")
        calls.append((opening + 1, i - 1))
        cursor = i


def split_arguments(body: str) -> list[str]:
    pieces = []
    start = 0
    stack: list[str] = []
    i = 0
    pairs = {"(": ")", "[": "]", "{": "}"}
    while i < len(body):
        ch = body[i]
        if ch == '"' or ch == '#':
            marker = i
            while marker < len(body) and body[marker] == '#':
                marker += 1
            if marker < len(body) and body[marker] == '"':
                i = skip_string(body, i)
                continue
        if body.startswith("//", i):
            newline = body.find("\n", i)
            i = len(body) if newline < 0 else newline + 1
            continue
        if body.startswith("/*", i):
            close = body.find("*/", i + 2)
            i = len(body) if close < 0 else close + 2
            continue
        if ch in pairs:
            stack.append(pairs[ch])
        elif stack and ch == stack[-1]:
            stack.pop()
        elif ch == "," and not stack:
            pieces.append(body[start:i].strip())
            start = i + 1
        i += 1
    if body[start:].strip():
        pieces.append(body[start:].strip())
    return pieces


def string_value(expression: str, constants: dict[str, str], interpolations: dict[str, str]) -> str:
    expression = expression.strip().rstrip(",").strip()
    if expression in constants:
        return constants[expression]
    hashes = 0
    while hashes < len(expression) and expression[hashes] == "#":
        hashes += 1
    quote = hashes
    if quote >= len(expression) or expression[quote] != '"':
        raise ValueError(f"not a string expression: {expression[:100]}")
    stop = '"' + ('#' * hashes)
    content = expression[quote + 1:expression.rfind(stop)]
    if hashes:
        for source, replacement in constants.items():
            content = content.replace(f"\\{'#' * hashes}({source})", replacement)
        return content
    # Swift's normal escapes match JSON for the static catalog strings. Protect the two runtime
    # substitutions first so json.loads can decode the remaining escapes exactly.
    for source, replacement in interpolations.items():
        content = content.replace(f"\\({source})", replacement)
    return json.loads('"' + content + '"')


def extract() -> dict:
    source = SOURCE.read_text()
    engine = ENGINE.read_text()
    begin = source.index("public static let readOnly:")
    end = source.index("public static let all:", begin)
    section = source[begin:end]
    diff_start = source.index("private static let pageDiffSchemaProperty")
    diff_literal = source.index("#\"", diff_start)
    page_diff = string_value(source[diff_literal:skip_string(source, diff_literal)], {}, {})
    no_args = r'{"type":"object","properties":{},"required":[]}'
    option_count = re.search(r"optionListCollapseThreshold\s*=\s*(\d+)", engine)
    if not option_count:
        raise ValueError("option-list threshold unavailable")
    # This sentence is generated from EngineTab.ElementActionability.allCases in enum order.
    actionability = "It waits until the element is visible, enabled, still and not covered, and a failure names which of those it could not get."
    constants = {"noArgumentsSchema": no_args, "pageDiffSchemaProperty": page_diff}
    interpolations = {
        "EnginePageText.optionListCollapseThreshold": option_count.group(1),
        "actionabilityGuarantee": actionability,
    }
    descriptors = []
    for start, stop in find_calls(source, begin, end):
        body = source[start:stop]
        fields = {}
        for piece in split_arguments(body):
            piece = "\n".join(line for line in piece.splitlines() if not line.lstrip().startswith("//")).strip()
            match = re.match(r"(name|title|summary|inputSchema|returnsPageContent)\s*:\s*(.*)$", piece, re.S)
            if match:
                fields[match.group(1)] = match.group(2).strip()
        if not all(name in fields for name in ("name", "title", "summary", "inputSchema", "returnsPageContent")):
            continue
        name = string_value(fields["name"], constants, interpolations)
        title = string_value(fields["title"], constants, interpolations)
        summary_expr = fields["summary"].rstrip(",").strip()
        summary = string_value(summary_expr, constants, interpolations)
        schema = string_value(fields["inputSchema"], constants, interpolations)
        content = fields["returnsPageContent"].rstrip(",").strip() == "true"
        descriptors.append({
            "name": name,
            "title": title,
            "summary": summary,
            "inputSchema": schema,
            "returnsPageContent": content,
        })
    if len(descriptors) != 69:
        raise ValueError(f"expected 69 Swift descriptors, extracted {len(descriptors)}")
    names = [tool["name"] for tool in descriptors]
    if len(set(names)) != 69:
        raise ValueError("catalog contains duplicate names")
    for descriptor in descriptors:
        if descriptor["name"] in {"search_history", "list_downloads"}:
            schema = json.loads(descriptor["inputSchema"])
            schema["properties"]["profile_id"] = PROFILE_ID_PROPERTY
            descriptor["inputSchema"] = json.dumps(schema, separators=(",", ":"))
    downloads_index = next(
        index for index, descriptor in enumerate(descriptors) if descriptor["name"] == "list_downloads"
    )
    descriptors.insert(downloads_index + 1, DESKTOP_EXTENSION)
    extended_names = [tool["name"] for tool in descriptors]
    if len(set(extended_names)) != len(extended_names):
        raise ValueError("desktop extension duplicates a source tool name")
    for descriptor in descriptors:
        try:
            schema = json.loads(descriptor["inputSchema"])
        except json.JSONDecodeError as error:
            raise ValueError(f"{descriptor['name']} inputSchema is invalid JSON: {error}") from error
        if not isinstance(schema, dict):
            raise ValueError(f"{descriptor['name']} inputSchema must be a JSON object")
    return {
        "schema_version": 1,
        "source": "Sources/AgentSurface/ToolCatalog.swift: ToolCatalog.all descriptor array order; list_bookmarks is a Rust desktop extension",
        "source_sha256": hashlib.sha256(section.encode()).hexdigest(),
        "count": len(descriptors),
        "tools": descriptors,
    }


def main() -> int:
    fixture = extract()
    encoded = json.dumps(fixture, ensure_ascii=False, indent=2) + "\n"
    if "--check" in sys.argv:
        if not OUTPUT.exists() or OUTPUT.read_text() != encoded:
            print("catalog fixture is stale; rerun generate_catalog.py", file=sys.stderr)
            return 1
        return 0
    OUTPUT.write_text(encoded)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

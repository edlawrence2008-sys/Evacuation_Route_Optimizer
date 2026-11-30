"""Audit in-text citations against the reference list.

Usage: python tools/audit_references.py

The check is deliberately approximate: for every reference entry it asks whether
the first author's surname occurs near the same year anywhere in the body. This
catches missing and uncited references without pretending to be a full parser.
"""
from __future__ import annotations

import re
from pathlib import Path

import sys

PAPER = Path("docs/Research paper/Group 7 CAPSTONE STEM.md")


def main() -> int:
    sys.stdout.reconfigure(encoding="utf-8")
    text = PAPER.read_text(encoding="utf-8")
    body, _, refs_block = text.partition("# **REFERENCES**")
    refs_block = refs_block.split("# **APPENDIX A")[0]

    entries = []
    for line in refs_block.splitlines():
        line = line.strip()
        if not line or line.startswith("---") or line.startswith("#"):
            continue
        match = re.match(r"^(.+?)\((\d{4})\)\.", line)
        if match:
            entries.append((match.group(1).strip(), match.group(2), line))

    def surname(name: str) -> str:
        return name.split(",")[0].strip().rstrip(".")

    missing = []
    for name, year, line in entries:
        key = surname(name)
        window = re.compile(re.escape(key) + r"[\s\S]{0,160}?" + year)
        if not window.search(body):
            missing.append((key, year, line))

    cited_keys = {(surname(n), y) for n, y, _ in entries}
    year_hits = set()
    for match in re.finditer(r"(19|20)\d{2}", body):
        window = body[max(0, match.start() - 140):match.end()]
        for key, year in cited_keys:
            if year == match.group(0) and key in window:
                year_hits.add((key, year))
    uncited = sorted(cited_keys - year_hits)

    print(f"reference entries: {len(entries)}")
    print(f"\nIn the reference list but not detected in the body ({len(missing)}):")
    for key, year, line in missing:
        print(f"  {key} ({year}) :: {line[:90]}")
    print(f"\nReference keys with no nearby year match ({len(uncited)}):")
    for key, year in uncited:
        print(f"  {key} ({year})")

    # Reverse check: only citation-shaped patterns, not every capitalised word.
    keys = cited_keys
    candidates: set[tuple[str, str]] = set()
    for match in re.finditer(r"([A-Z][A-Za-zÀ-ÿ'’\-]+)\s+et\s+al\.?,?\s*\(?((?:19|20)\d{2})", body):
        candidates.add((match.group(1), match.group(2)))
    for match in re.finditer(r"\(([A-Z][A-Za-zÀ-ÿ'’\-]+)(?:\s*(?:,|&|and)\s*[^)]{0,80})?,?\s*((?:19|20)\d{2})\)", body):
        candidates.add((match.group(1), match.group(2)))
    for match in re.finditer(r"(?<![A-Za-z\-])(?<!and )(?<!& )([A-Z][A-Za-zÀ-ÿ'’\-]+)\s+\(((?:19|20)\d{2})\)", body):
        candidates.add((match.group(1).removesuffix("'s").removesuffix("’s"), match.group(2)))
    unknown = {item for item in candidates if item not in keys}
    print(f"\nLooks like a citation but no matching reference ({len(unknown)}):")
    for name, year in sorted(unknown):
        print(f"  {name} ({year})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

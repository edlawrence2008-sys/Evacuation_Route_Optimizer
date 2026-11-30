"""Check local image paths and in-document links in the manuscript.

Usage: python tools/check_links.py
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

PAPER = Path("docs/Research paper/Group 7 CAPSTONE STEM.md")


def main() -> int:
    sys.stdout.reconfigure(encoding="utf-8")
    text = PAPER.read_text(encoding="utf-8")
    problems = 0

    for match in re.finditer(r"!\[[^\]]*\]\(([^)]+)\)", text):
        target = match.group(1).strip()
        if target.startswith(("http://", "https://")):
            continue
        path = (PAPER.parent / target).resolve()
        if not path.exists():
            print(f"missing image: {target}")
            problems += 1

    anchors = {match.group(1) for match in re.finditer(r"\{#([^}]+)\}", text)}
    for match in re.finditer(r"\[[^\]]+\]\(#([^)]+)\)", text):
        anchor = match.group(1)
        if anchor not in anchors:
            print(f"missing anchor: #{anchor}")
            problems += 1

    print(f"images and anchors checked; problems={problems}")
    return 1 if problems else 0


if __name__ == "__main__":
    raise SystemExit(main())

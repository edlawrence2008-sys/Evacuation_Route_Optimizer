"""Strip project-tracking tags and the revision appendices from the manuscript.

Usage:
    python tools/finalize_paper.py [--check]

Without --check the manuscript is rewritten in place. With --check it only
reports what would change. Run this last, after Chapter 4 and 5 are complete.
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

PAPER = Path("docs/Research paper/Group 7 CAPSTONE STEM.md")
TAGS = ("REVISED", "EDITED", "UNCHANGED", "BLUEPRINT", "PROVISIONAL", "RESULTS")


def transform(text: str) -> tuple[str, dict[str, int]]:
    counts: dict[str, int] = {}

    note = re.compile(r"^> \*\*Revision note.*?Remove the tags and the appendices before submission\.\n\n", re.M | re.S)
    text, n = note.subn("", text)
    counts["revision note"] = n

    for tag in TAGS:
        pattern = re.compile(r"\s*\[" + tag + r"\]")
        text, n = pattern.subn("", text)
        counts[f"tag {tag}"] = n

    text, n = re.subn(r"^- \[Appendix [AB][^\n]*\n", "", text, flags=re.M)
    counts["toc appendix lines"] = n

    text, n = re.subn(
        r"^> Rows are based on the cited records and abstracts; the full texts still need to be checked before the method and evaluation columns are treated as final \(see Appendix B, B\.4\)\.\n\n",
        "> Rows summarise the cited records and abstracts.\n\n",
        text,
        flags=re.M,
    )
    counts["table 1 appendix note"] = n

    marker = text.find("# **APPENDIX A")
    if marker != -1:
        text = text[:marker].rstrip() + "\n"
        counts["appendix block removed"] = 1
    return text, counts


def main() -> int:
    sys.stdout.reconfigure(encoding="utf-8")
    text = PAPER.read_text(encoding="utf-8")
    result, counts = transform(text)
    for key, value in counts.items():
        print(f"{key}: {value}")
    if "--check" in sys.argv:
        print("check only; manuscript not written")
        return 0
    PAPER.write_text(result, encoding="utf-8")
    print(f"wrote {PAPER}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

"""Emit paper-ready result rows from an analyze_export.py summary.

Usage:
    python tools/make_results_tables.py <analysis_summary.md> [scenario]

The script parses the generated markdown tables instead of re-deriving the
statistics, so the manuscript rows and the archived summary cannot diverge.
"""
from __future__ import annotations

import re
import sys
from pathlib import Path


def condition_order(label: str) -> int:
    match = re.match(r"C(\d+)", label)
    return int(match.group(1)) if match else 99


def parse_table(lines: list[str]) -> tuple[list[str], list[list[str]]]:
    header: list[str] = []
    rows: list[list[str]] = []
    for line in lines:
        line = line.strip()
        if not line.startswith("|"):
            continue
        cells = [cell.strip() for cell in line.strip("|").split("|")]
        if not header:
            header = cells
            continue
        if all(set(cell) <= {"-", ":"} for cell in cells):
            continue
        rows.append(cells)
    return header, rows


def sections(text: str) -> dict[str, list[str]]:
    out: dict[str, list[str]] = {}
    current = ""
    for line in text.splitlines():
        if line.startswith("## "):
            current = line[3:].strip()
            out.setdefault(current, [])
        elif line.startswith("### "):
            current = line[4:].strip()
            out.setdefault(current, [])
        elif current:
            out[current].append(line)
    return out


def main() -> int:
    sys.stdout.reconfigure(encoding="utf-8")
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    summary = Path(sys.argv[1])
    wanted = sys.argv[2] if len(sys.argv) > 2 else None
    text = summary.read_text(encoding="utf-8")
    blocks = sections(text)

    print("## Descriptive rows\n")
    header, rows = parse_table(blocks.get("Descriptive outcomes (complete runs only)", []))
    index = {name: i for i, name in enumerate(header)}
    rows.sort(key=lambda row: condition_order(row[index["Condition"]]))
    print("| Condition | Mean (s) | SD | Median (s) | IQR (s) | P95 (s) | CV |")
    print("|---|---:|---:|---:|---|---:|---:|")
    for row in rows:
        if wanted and row[index["Scenario"]] != wanted:
            continue
        print(
            f"| {row[index['Condition']]} | {row[index['Mean (s)']]} | {row[index['SD']]} | "
            f"{row[index['Median']]} | {row[index['IQR']]} | {row[index['P95']]} | {row[index['CV']]} |"
        )

    print("\n## Prediction rows\n")
    header, rows = parse_table(blocks.get("Predicted versus measured (complete runs)", []))
    index = {name: i for i, name in enumerate(header)}
    rows.sort(key=lambda row: condition_order(row[index["Condition"]]))
    print("| Condition | Predicted mean (s) | Measured mean (s) | Bias (s) | MAE (s) | RMSE (s) | MAPE (%) | Pearson | Spearman |")
    print("|---|---:|---:|---:|---:|---:|---:|---:|---:|")
    for row in rows:
        if wanted and row[index["Scenario"]] != wanted:
            continue
        if row[index["n"]] in {"0", "-"}:
            continue
        print(
            f"| {row[index['Condition']]} | {row[index['Predicted mean (s)']]} | {row[index['Measured mean (s)']]} | "
            f"{row[index['Bias (s)']]} | {row[index['MAE (s)']]} | {row[index['RMSE (s)']]} | "
            f"{row[index['MAPE (%)']]} | {row[index['Pearson']]} | {row[index['Spearman']]} |"
        )

    print("\n## Contrast rows\n")
    scenario_blocks = [
        (name, lines) for name, lines in blocks.items()
        if name.startswith("S1") or name.startswith("S2")
    ]
    for name, lines in scenario_blocks:
        if wanted and name != wanted:
            continue
        for line in lines:
            if "Friedman" in line:
                print(f"**{name}:** {line.strip()}\n")
        header, rows = parse_table(lines)
        if not header:
            continue
        index = {label: i for i, label in enumerate(header)}
        print("| Condition | Mean difference (s) | % difference | 95% CI | Holm p | Effect size |")
        print("|---|---:|---:|---|---:|---:|")
        for row in rows:
            comparison = row[index["Comparison"]].split(" vs ")[0].strip()
            print(
                f"| {comparison} | {row[index['Mean diff (s)']]} | {row[index['% diff']]} | "
                f"{row[index['95% CI diff']]} | {row[index['Holm p']]} | {row[index['Effect size']]} |"
            )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

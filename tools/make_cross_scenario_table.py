"""Build the cross-scenario results table from two combined exports.

Usage:
    python tools/make_cross_scenario_table.py <S1_dir> <S2_dir> <out.md>

Each directory must contain runs.csv produced by combine_scenario.py or
analyze_export.py. The table is the Chapter 4 summary: mean total time by
condition and scenario, the difference from C0, and the percentage change.
"""
from __future__ import annotations

import csv
import statistics
import sys
from pathlib import Path

LABELS = {
    "baseline": "C0 Logit baseline",
    "nearest": "C1 Nearest",
    "equal_split": "C2 Equal split",
    "greedy": "C3 Greedy capacity",
    "greedy_congestion": "C4 Greedy congestion",
    "local_search": "C5 Local search",
    "aco": "C6 ACO",
    "pso": "C7 PSO",
    "network_flow": "C8 Static flow",
    "time_expanded": "C9 Time-expanded flow",
}


def load(directory: Path) -> dict[str, list[float]]:
    grouped: dict[str, list[float]] = {}
    with (directory / "runs.csv").open(encoding="utf-8", newline="") as handle:
        for row in csv.DictReader(handle):
            if str(row.get("completed", "")).lower() not in {"1", "true", "yes"}:
                continue
            try:
                total = float(row["total_evacuation_time_s"])
            except (KeyError, TypeError, ValueError):
                continue
            grouped.setdefault(row["condition"], []).append(total)
    return grouped


def main() -> int:
    sys.stdout.reconfigure(encoding="utf-8")
    if len(sys.argv) != 4:
        raise SystemExit(__doc__)
    first, second, target = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3])
    scenarios = {"S1": load(first), "S2": load(second)}

    lines = ["| Condition | S1 mean (SD) | S1 Δ vs C0 | S2 mean (SD) | S2 Δ vs C0 |", "|---|---:|---:|---:|---:|"]
    for condition, name in LABELS.items():
        cells = []
        for scenario in ("S1", "S2"):
            values = scenarios[scenario].get(condition, [])
            if not values:
                cells.extend(["-", "-"])
                continue
            mean = statistics.fmean(values)
            sd = statistics.stdev(values) if len(values) > 1 else 0.0
            cells.append(f"{mean:.2f} ({sd:.2f})")
            baseline = scenarios[scenario].get("baseline", [])
            if condition == "baseline" or not baseline:
                cells.append("-")
            else:
                base = statistics.fmean(baseline)
                cells.append(f"{mean - base:+.2f} ({(mean - base) / base * 100:+.1f}%)")
        lines.append(f"| {name} | {cells[0]} | {cells[1]} | {cells[2]} | {cells[3]} |")

    text = "\n".join(lines) + "\n"
    target.write_text(text, encoding="utf-8")
    print(text)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

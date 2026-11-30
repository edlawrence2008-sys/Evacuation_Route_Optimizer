"""Emit the coverage/solve-count table from combined runs.csv files.

Usage:
    python tools/make_coverage_table.py <dir> [<dir> ...]

Each dir must contain runs.csv. One row per scenario and optimized condition.
"""
from __future__ import annotations

import csv
import statistics
import sys
from pathlib import Path

LABELS = {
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


def mean(rows: list[dict[str, str]], key: str) -> float:
    return statistics.fmean(float(row.get(key) or 0.0) for row in rows)


def main() -> int:
    sys.stdout.reconfigure(encoding="utf-8")
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    print("| Scenario | Condition | Assigned fraction | Adopted | Logit fallback | Commitment skipped | Hysteresis held | Solves | First / last assignment (s) |")
    print("|---|---|---:|---:|---:|---:|---:|---:|---|")
    for directory in sys.argv[1:]:
        rows = list(csv.DictReader((Path(directory) / "runs.csv").open(encoding="utf-8")))
        for condition, label in LABELS.items():
            subset = [row for row in rows if row["condition"] == condition]
            if not subset:
                continue
            scenario = subset[0]["scenario"]
            print(
                f"| {scenario} | {label} | {mean(subset, 'coverage_assigned_fraction'):.3f} | "
                f"{mean(subset, 'coverage_adopted_agents'):.1f} | "
                f"{mean(subset, 'coverage_logit_fallback'):.1f} | "
                f"{mean(subset, 'coverage_commitment_skipped'):.1f} | "
                f"{mean(subset, 'coverage_hysteresis_held'):.1f} | "
                f"{mean(subset, 'solver_solves'):.1f} | "
                f"{mean(subset, 'first_assignment_t'):.2f} / {mean(subset, 'last_assignment_t'):.2f} |"
            )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

#!/usr/bin/env python3
"""Descriptive and inferential summary for an ExperimentExporter folder.

Usage:
    python experiments/analyze_export.py user://exports/...
    python experiments/analyze_export.py path/to/experiment --out analysis.md
    python experiments/analyze_export.py path/to/experiment --figures

The descriptive tables and the pre-specified contrasts use only the standard
library. pandas/scipy are optional and enable the Friedman test, paired tests,
confidence intervals, ICC and the minimum detectable difference. matplotlib is
optional and enables the figures.

Primary analysis rule (pre-registered in the paper, section 3.12):
  * one run is one observation;
  * each scenario is analysed separately;
  * complete runs only for the primary test;
  * nine pre-specified contrasts against the behavioural baseline (C0);
  * Holm correction within that family;
  * all other pairwise and secondary outcomes are exploratory.

This script deliberately does NOT treat an exported total of 0 as a fast run.
A run with no evacuation is missing/censored, as the paper specifies.
"""

from __future__ import annotations

import argparse
import csv
import math
import random
import statistics
import sys
from collections import Counter, defaultdict
from pathlib import Path


CONDITION_LABELS = {
    "baseline": "C0 Logit baseline",
    "logit": "C0 Logit baseline",
    "off": "C0 Logit baseline",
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


def read_rows(path: Path) -> list[dict[str, str]]:
    if not path.exists():
        return []
    with path.open(newline="", encoding="utf-8-sig") as handle:
        return list(csv.DictReader(handle))


def as_float(value: str | None) -> float | None:
    if value is None or value == "":
        return None
    try:
        return float(value)
    except ValueError:
        return None


def as_int(value: str | None, default: int = 0) -> int:
    parsed = as_float(value)
    return default if parsed is None else int(parsed)


def is_true(value: str | None) -> bool:
    return str(value).strip().lower() in {"1", "true", "yes"}


def label(condition: str) -> str:
    return CONDITION_LABELS.get(condition, condition or "unknown")


def condition_key(condition: str) -> int:
    order = [
        "baseline", "nearest", "equal_split", "greedy", "greedy_congestion",
        "local_search", "aco", "pso", "network_flow", "time_expanded",
    ]
    return order.index(condition) if condition in order else len(order)


def percentile(values: list[float], fraction: float) -> float:
    if not values:
        return float("nan")
    ordered = sorted(values)
    index = min(len(ordered) - 1, max(0, math.ceil(len(ordered) * fraction) - 1))
    return ordered[index]


def describe(values: list[float]) -> dict[str, float]:
    finite = [value for value in values if math.isfinite(value)]
    if not finite:
        return {
            "n": 0,
            "mean": float("nan"),
            "sd": float("nan"),
            "median": float("nan"),
            "q1": float("nan"),
            "q3": float("nan"),
            "p95": float("nan"),
            "minimum": float("nan"),
            "maximum": float("nan"),
            "cv": float("nan"),
        }
    mean = statistics.fmean(finite)
    sd = statistics.stdev(finite) if len(finite) > 1 else 0.0
    ordered = sorted(finite)
    return {
        "n": len(finite),
        "mean": mean,
        "sd": sd,
        "median": statistics.median(finite),
        "q1": percentile(finite, 0.25),
        "q3": percentile(finite, 0.75),
        "p95": percentile(finite, 0.95),
        "minimum": ordered[0],
        "maximum": ordered[-1],
        "cv": (sd / mean) if mean else float("nan"),
    }


def bootstrap_mean_ci(values: list[float], repeats: int = 2000) -> tuple[float, float]:
    if len(values) < 2:
        value = values[0] if values else float("nan")
        return value, value
    rng = random.Random(20261128)
    means = []
    for _ in range(repeats):
        sample = [rng.choice(values) for _ in values]
        means.append(statistics.fmean(sample))
    means.sort()
    return means[int(0.025 * repeats)], means[int(0.975 * repeats) - 1]


def bootstrap_cv_ci(values: list[float], repeats: int = 2000) -> tuple[float, float]:
    if len(values) < 2:
        return float("nan"), float("nan")
    rng = random.Random(20261128)
    cvs = []
    for _ in range(repeats):
        sample = [rng.choice(values) for _ in values]
        mean = statistics.fmean(sample)
        if mean:
            cvs.append(statistics.stdev(sample) / mean)
    cvs.sort()
    if not cvs:
        return float("nan"), float("nan")
    return cvs[int(0.025 * repeats)], cvs[int(0.975 * repeats) - 1]


def valid_total(row: dict[str, str]) -> float | None:
    """Return a usable total time, or None for an incomplete/censored run.

    The exporter writes 0 when nobody evacuated. The paper treats that as
    missing, not as a fast run. A run is also excluded when ``completed`` is
    explicitly false unless the caller is doing the horizon sensitivity check.
    """
    if "completed" in row and not is_true(row.get("completed")):
        return None
    total = as_float(row.get("total_evacuation_time_s"))
    evacuated = as_int(row.get("agents_evacuated"))
    if total is None or total <= 0.0 or evacuated <= 0:
        return None
    return total


def split_valid(rows: list[dict[str, str]]) -> tuple[list[dict[str, str]], list[dict[str, str]]]:
    good: list[dict[str, str]] = []
    bad: list[dict[str, str]] = []
    for row in rows:
        if valid_total(row) is None:
            bad.append(row)
        else:
            good.append(row)
    return good, bad


def group_rows(rows: list[dict[str, str]], key_fields: tuple[str, str]) -> dict[tuple[str, str], list[dict[str, str]]]:
    grouped: dict[tuple[str, str], list[dict[str, str]]] = defaultdict(list)
    for row in rows:
        grouped[(row.get(key_fields[0], ""), row.get(key_fields[1], ""))].append(row)
    return grouped


def descriptive_table(rows: list[dict[str, str]], all_rows: list[dict[str, str]]) -> str:
    valid, censored = split_valid(rows)
    all_counts = Counter(
        (row.get("scenario", ""), row.get("condition", "")) for row in all_rows
    )
    censored_counts = Counter(
        (row.get("scenario", ""), row.get("condition", "")) for row in censored
    )
    grouped = group_rows(valid, ("scenario", "condition"))

    lines = [
        "## Descriptive outcomes (complete runs only)",
        "",
        "| Scenario | Condition | n valid | n total | incomplete | Mean (s) | SD | 95% CI mean | "
        "Median | IQR | P95 | Max | CV | 95% CI CV |",
        "|---|---|---:|---:|---:|---:|---:|---|---:|---|---:|---:|---:|---|",
    ]
    for (scenario, condition), group in sorted(grouped.items()):
        values = [valid_total(row) for row in group]
        values = [value for value in values if value is not None]
        stats = describe(values)
        ci_low, ci_high = bootstrap_mean_ci(values)
        cv_low, cv_high = bootstrap_cv_ci(values)
        total = all_counts.get((scenario, condition), len(group))
        incomplete = censored_counts.get((scenario, condition), 0)
        lines.append(
            "| {scenario} | {condition} | {n} | {total} | {incomplete} | "
            "{mean:.2f} | {sd:.2f} | {ci_low:.2f}-{ci_high:.2f} | "
            "{median:.2f} | {q1:.2f}-{q3:.2f} | {p95:.2f} | {maximum:.2f} | "
            "{cv:.3f} | {cv_low:.3f}-{cv_high:.3f} |".format(
                scenario=scenario,
                condition=label(condition),
                total=total,
                incomplete=incomplete,
                ci_low=ci_low,
                ci_high=ci_high,
                cv_low=cv_low,
                cv_high=cv_high,
                **stats,
            )
        )

    if censored:
        lines.extend(
            [
                "",
                "Incomplete/censored runs are excluded from the primary table above "
                "and are listed for the horizon sensitivity analysis in the paper. "
                "A total of 0 is treated as missing, not fast.",
            ]
        )
    return "\n".join(lines) + "\n"


def prediction_table(rows: list[dict[str, str]]) -> str:
    valid, _ = split_valid(rows)
    grouped = group_rows(valid, ("scenario", "condition"))
    lines = [
        "## Predicted versus measured (complete runs)",
        "",
        "The aligned error is `measured total - predicted completion from run start`. "
        "A negative value means the optimizer under-predicted the completion time.",
        "",
        "| Scenario | Condition | n | Predicted mean (s) | Measured mean (s) | "
        "Bias (s) | LoA low (s) | LoA high (s) | MAE (s) | RMSE (s) | MAPE (%) | "
        "Pearson | Spearman |",
        "|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|",
    ]
    for (scenario, condition), group in sorted(grouped.items()):
        paired = []
        for row in group:
            # Older exports stored a remaining-time estimate in this column.
            # Only the aligned schema carries first_solve_t_s.
            if "first_solve_t_s" not in row:
                continue
            predicted = as_float(row.get("predicted_completion_s"))
            measured = valid_total(row)
            if predicted is None or predicted <= 0.0 or measured is None:
                continue
            paired.append((predicted, measured))
        if not paired:
            lines.append(
                f"| {scenario} | {label(condition)} | 0 | - | - | - | - | - | - | - | - | - | - |"
            )
            continue
        predicted_values = [item[0] for item in paired]
        measured_values = [item[1] for item in paired]
        errors = [measured - predicted for predicted, measured in paired]
        mae = statistics.fmean(abs(error) for error in errors)
        rmse = math.sqrt(statistics.fmean(error * error for error in errors))
        mape_values = [
            abs(measured - predicted) / measured * 100.0
            for predicted, measured in paired
            if measured
        ]
        mape = statistics.fmean(mape_values) if mape_values else float("nan")
        bias = statistics.fmean(errors)
        error_sd = statistics.stdev(errors) if len(errors) > 1 else float("nan")
        loa_low = bias - 1.96 * error_sd if math.isfinite(error_sd) else float("nan")
        loa_high = bias + 1.96 * error_sd if math.isfinite(error_sd) else float("nan")
        pearson = correlation(predicted_values, measured_values)
        spearman = correlation(rank(predicted_values), rank(measured_values))
        lines.append(
            "| {scenario} | {condition} | {n} | {predicted:.2f} | {measured:.2f} | "
            "{bias:.2f} | {loa_low:.2f} | {loa_high:.2f} | {mae:.2f} | {rmse:.2f} | "
            "{mape:.2f} | {pearson:.3f} | {spearman:.3f} |".format(
                scenario=scenario,
                condition=label(condition),
                n=len(paired),
                predicted=statistics.fmean(predicted_values),
                measured=statistics.fmean(measured_values),
                bias=bias,
                loa_low=loa_low,
                loa_high=loa_high,
                mae=mae,
                rmse=rmse,
                mape=mape,
                pearson=pearson,
                spearman=spearman,
            )
        )
    return "\n".join(lines) + "\n"


def rank(values: list[float]) -> list[float]:
    order = sorted(range(len(values)), key=lambda index: values[index])
    ranks = [0.0] * len(values)
    index = 0
    while index < len(order):
        end = index + 1
        while end < len(order) and values[order[end]] == values[order[index]]:
            end += 1
        average = (index + 1 + end) / 2.0
        for position in range(index, end):
            ranks[order[position]] = average
        index = end
    return ranks


def correlation(left: list[float], right: list[float]) -> float:
    if len(left) != len(right) or len(left) < 3:
        return float("nan")
    mean_left = statistics.fmean(left)
    mean_right = statistics.fmean(right)
    numerator = sum(
        (a - mean_left) * (b - mean_right) for a, b in zip(left, right)
    )
    denominator = math.sqrt(
        sum((a - mean_left) ** 2 for a in left)
        * sum((b - mean_right) ** 2 for b in right)
    )
    return numerator / denominator if denominator else float("nan")


def icc_2_1(matrix: list[list[float]]) -> float:
    """Shrout & Fleiss ICC(2,1): two-way random, absolute agreement, single."""
    n = len(matrix)
    if n < 2:
        return float("nan")
    k = min(len(row) for row in matrix)
    if k < 2:
        return float("nan")
    data = [row[:k] for row in matrix]
    grand = statistics.fmean(value for row in data for value in row)
    row_means = [statistics.fmean(row) for row in data]
    col_means = [statistics.fmean(row[column] for row in data) for column in range(k)]
    ss_rows = k * sum((mean - grand) ** 2 for mean in row_means)
    ss_cols = n * sum((mean - grand) ** 2 for mean in col_means)
    ss_total = sum((value - grand) ** 2 for row in data for value in row)
    ss_error = ss_total - ss_rows - ss_cols
    df_rows = n - 1
    df_cols = k - 1
    df_error = df_rows * df_cols
    if df_error <= 0:
        return float("nan")
    ms_rows = ss_rows / df_rows
    ms_cols = ss_cols / df_cols
    ms_error = ss_error / df_error
    denominator = ms_rows + (k - 1) * ms_error + k * (ms_cols - ms_error) / n
    return (ms_rows - ms_error) / denominator if denominator else float("nan")


def stability_table(rows: list[dict[str, str]]) -> str:
    valid, _ = split_valid(rows)
    grouped = group_rows(valid, ("scenario", "condition"))
    lines = [
        "## Stability and same-seed repeatability",
        "",
        "| Scenario | Condition | n | CV | 95% CI CV | Same-seed repeats | ICC(2,1) |",
        "|---|---|---:|---:|---|---:|---:|",
    ]
    for (scenario, condition), group in sorted(grouped.items()):
        values = [valid_total(row) for row in group]
        values = [value for value in values if value is not None]
        stats = describe(values)
        cv_low, cv_high = bootstrap_cv_ci(values)
        by_seed: dict[int, dict[int, float]] = defaultdict(dict)
        for row in group:
            repeat = as_int(row.get("repeat_index"), 0)
            seed = as_int(row.get("seed"), 0)
            value = valid_total(row)
            if value is not None:
                by_seed[seed][repeat] = value
        repeat_counts = {len(repeats) for repeats in by_seed.values()}
        matrix = []
        if repeat_counts and min(repeat_counts) >= 2:
            common_repeats = sorted(
                set.intersection(*[set(repeats) for repeats in by_seed.values()])
            )
            for repeats in by_seed.values():
                if all(repeat in repeats for repeat in common_repeats):
                    matrix.append([repeats[repeat] for repeat in common_repeats])
        icc = icc_2_1(matrix) if len(matrix) >= 2 else float("nan")
        lines.append(
            "| {scenario} | {condition} | {n} | {cv:.3f} | {low:.3f}-{high:.3f} | "
            "{repeats} | {icc:.3f} |".format(
                scenario=scenario,
                condition=label(condition),
                n=stats["n"],
                cv=stats["cv"],
                low=cv_low,
                high=cv_high,
                repeats=len(matrix) if matrix else 0,
                icc=icc,
            )
        )
    return "\n".join(lines) + "\n"


def inferential(rows: list[dict[str, str]], all_pairs: bool = False) -> str:
    try:
        import pandas as pd
        import numpy as np
        from scipy import stats
    except Exception as exc:  # pragma: no cover - optional dependency
        return (
            "\n## Inferential tests\n\n"
            f"Skipped: pandas/numpy/scipy unavailable ({exc}).\n"
        )

    frame = pd.DataFrame(rows)
    if frame.empty:
        return "\n## Inferential tests\n\nNo rows.\n"
    frame["total"] = pd.to_numeric(frame["total_evacuation_time_s"], errors="coerce")
    frame["completed_bool"] = frame["completed"].astype(str).str.lower().isin(
        ["true", "1", "yes"]
    )
    frame = frame[
        frame["completed_bool"] & (frame["total"] > 0)
    ].copy()
    if frame.empty:
        return "\n## Inferential tests\n\nNo complete, non-zero runs.\n"

    lines = [
        "\n## Inferential tests",
        "",
        "The primary test is Friedman per scenario. The pre-specified family is "
        "each non-baseline condition versus C0, Holm-corrected. Secondary "
        "outcomes and the full pairwise set are exploratory.",
        "",
    ]
    for scenario, group in frame.groupby("scenario"):
        wide = group.pivot_table(
            index=["seed", "repeat_index"],
            columns="condition",
            values="total",
            aggfunc="mean",
        ).dropna(axis=0, how="any")
        conditions = list(wide.columns)
        if len(conditions) < 3 or len(wide) < 2:
            lines.append(
                f"### {scenario}\n\nNot enough complete blocks "
                f"(n={len(wide)}, conditions={len(conditions)}).\n"
            )
            continue
        samples = [wide[condition].to_numpy() for condition in conditions]
        statistic, p_value = stats.friedmanchisquare(*samples)
        kendall_w = statistic / (len(wide) * (len(conditions) - 1))
        lines.append(
            f"### {scenario}\n\n"
            f"Friedman chi2={statistic:.3f}, p={p_value:.4g}, blocks={len(wide)}, "
            f"conditions={len(conditions)}, Kendall's W={kendall_w:.3f}."
        )
        lines.append("")
        lines.append(
            f"| Comparison | Test | n | Raw p | Holm p | Mean diff (s) | % diff | "
            f"95% CI diff | Effect size |"
        )
        lines.append("|---|---|---:|---:|---:|---:|---:|---|---:|")

        baseline = "baseline" if "baseline" in conditions else next(
            (condition for condition in conditions if condition in {"logit", "off"}),
            conditions[0],
        )
        pairs = (
            [(condition, baseline) for condition in conditions if condition != baseline]
            if not all_pairs
            else [
                (left, right)
                for index, left in enumerate(conditions)
                for right in conditions[index + 1:]
            ]
        )
        raw_results = []
        for left, right in pairs:
            if left not in wide.columns or right not in wide.columns:
                continue
            left_values = wide[left].to_numpy()
            right_values = wide[right].to_numpy()
            differences = left_values - right_values
            if np.allclose(differences, 0):
                continue
            shapiro_p = stats.shapiro(differences).pvalue if len(differences) >= 3 else 0.0
            if shapiro_p >= 0.05:
                result = stats.ttest_rel(left_values, right_values)
                test_name = "paired t"
                effect = float(np.mean(differences) / np.std(differences, ddof=1)) if np.std(differences, ddof=1) else 0.0
            else:
                result = stats.wilcoxon(
                    left_values, right_values, zero_method="wilcox"
                )
                test_name = "Wilcoxon"
                effect = rank_biserial(differences)
            mean_diff = float(np.mean(differences))
            raw_results.append(
                {
                    "left": left,
                    "right": right,
                    "test": test_name,
                    "p": float(result.pvalue),
                    "mean": mean_diff,
                    "effect": effect,
                    "differences": differences,
                }
            )

        ordered = sorted(raw_results, key=lambda item: item["p"])
        running = 0.0
        for index, item in enumerate(ordered):
            factor = len(ordered) - index
            corrected = min(1.0, item["p"] * factor)
            running = max(running, corrected)
            low, high = bootstrap_mean_ci(list(item["differences"]))
            baseline_value = float(np.mean(wide[item["right"]].to_numpy()))
            percent = (
                item["mean"] / baseline_value * 100.0 if baseline_value else float("nan")
            )
            lines.append(
                f"| {label(item['left'])} vs {label(item['right'])} | {item['test']} | "
                f"{len(item['differences'])} | {item['p']:.4g} | {running:.4g} | "
                f"{item['mean']:.2f} | {percent:.2f}% | {low:.2f}-{high:.2f} | "
                f"{item['effect']:.3f} |"
            )

        # MDE for the pre-specified family (paired t approximation).
        if not all_pairs and raw_results:
            sd_diff = float(np.std(raw_results[0]["differences"], ddof=1))
            n = len(raw_results[0]["differences"])
            if n > 1 and sd_diff > 0:
                t_crit = stats.t.ppf(0.975, n - 1)
                t_power = stats.t.ppf(0.80, n - 1)
                mde = (t_crit + t_power) * sd_diff / math.sqrt(n)
                lines.append("")
                lines.append(
                    f"Approximate minimum detectable difference (paired t, "
                    f"α=.05 two-sided, power=.80): **{mde:.2f} s** (SD diff "
                    f"{sd_diff:.2f}, n={n})."
                )

        if not all_pairs:
            lines.append("")
            lines.append(
                "All other pairwise comparisons are exploratory and are not "
                "reported as confirmatory. With n=10, the smallest exact "
                "two-sided Wilcoxon p is 0.00195; a 45-test Holm threshold is "
                "0.00111, so the nine-test C0 family is the pre-specified one."
            )
    return "\n".join(lines) + "\n"


def rank_biserial(differences) -> float:
    import numpy as np

    nonzero = differences[differences != 0]
    if nonzero.size == 0:
        return 0.0
    ranks = np.argsort(np.argsort(np.abs(nonzero))) + 1
    positive = ranks[nonzero > 0].sum()
    negative = ranks[nonzero < 0].sum()
    total = positive + negative
    return float((positive - negative) / total) if total else 0.0


def exit_table(exits_path: Path) -> str:
    rows = read_rows(exits_path)
    if not rows:
        return ""
    grouped: dict[tuple[str, str, str], list[float]] = defaultdict(list)
    for row in rows:
        grouped[
            (row.get("run_id", ""), row.get("exit_id", ""), row.get("condition", ""))
        ].append(as_float(row.get("share")) or 0.0)
    by_condition: dict[str, dict[str, list[float]]] = defaultdict(lambda: defaultdict(list))
    for (_run, exit_id, condition), shares in grouped.items():
        by_condition[condition][exit_id].append(statistics.fmean(shares))
    lines = [
        "## Exit distribution (mean share per exit)",
        "",
        "| Condition | " + " | ".join(sorted({exit_id for exits in by_condition.values() for exit_id in exits})) + " |",
        "|---|" + "---:|" * len({exit_id for exits in by_condition.values() for exit_id in exits}),
    ]
    exit_ids = sorted({exit_id for exits in by_condition.values() for exit_id in exits})
    for condition, exits in sorted(by_condition.items()):
        lines.append(
            f"| {label(condition)} | "
            + " | ".join(
                f"{statistics.fmean(exits.get(exit_id, [0.0])) * 100.0:.1f}%"
                for exit_id in exit_ids
            )
            + " |"
        )
    return "\n".join(lines) + "\n"


def _arrival_figures(export_dir: Path, runs: list[dict[str, str]], figures_dir: Path, plt) -> None:
    path = export_dir / "agents.csv"
    if not path.exists():
        return
    run_map = {row.get("run_id", ""): row for row in runs}
    grouped: dict[tuple[str, str], dict[str, object]] = defaultdict(
        lambda: {"times": [], "horizon": 300.0}
    )
    for agent in read_rows(path):
        run = run_map.get(agent.get("run_id", ""))
        if not run:
            continue
        scenario = run.get("scenario", "")
        condition = run.get("condition", "")
        key = (scenario, condition)
        horizon = as_float(run.get("horizon_s"))
        grouped[key]["horizon"] = horizon if horizon is not None else 300.0
        if is_true(agent.get("evacuated")):
            value = as_float(agent.get("evacuation_time_s"))
            if value is not None:
                grouped[key]["times"].append(value)
        else:
            grouped[key]["times"].append(float(grouped[key]["horizon"]))

    for scenario in sorted({key[0] for key in grouped}):
        figure, axis = plt.subplots(figsize=(9, 5))
        drew = False
        for (row_scenario, condition), data in sorted(
            grouped.items(), key=lambda item: (item[0][0], condition_key(item[0][1]))
        ):
            if row_scenario != scenario:
                continue
            times = sorted(float(value) for value in data["times"])
            if not times:
                continue
            fractions = [(index + 1) / len(times) for index in range(len(times))]
            axis.step(times, fractions, where="post", label=label(condition))
            drew = True
        if not drew:
            plt.close(figure)
            continue
        axis.set_xlabel("Time since run start (s)")
        axis.set_ylabel("Fraction evacuated")
        axis.set_ylim(0.0, 1.02)
        axis.set_title(f"{scenario}: arrival / survival curves")
        axis.legend(fontsize=8)
        figure.tight_layout()
        figure.savefig(figures_dir / f"arrival_{scenario}.png", dpi=160)
        plt.close(figure)


def _exit_share_figures(export_dir: Path, runs: list[dict[str, str]], figures_dir: Path, plt) -> None:
    path = export_dir / "exits.csv"
    if not path.exists():
        return
    run_map = {row.get("run_id", ""): row for row in runs}
    grouped: dict[tuple[str, str], Counter] = defaultdict(Counter)
    exit_ids: set[str] = set()
    for exit_row in read_rows(path):
        run = run_map.get(exit_row.get("run_id", ""))
        if not run:
            continue
        key = (run.get("scenario", ""), run.get("condition", ""))
        exit_id = exit_row.get("exit_id", "")
        if not exit_id:
            continue
        exit_ids.add(exit_id)
        grouped[key][exit_id] += as_int(exit_row.get("accepted"))

    ids = sorted(exit_ids)
    for scenario in sorted({key[0] for key in grouped}):
        conditions = sorted(
            (key for key in grouped if key[0] == scenario),
            key=lambda key: condition_key(key[1]),
        )
        labels = [label(key[1]) for key in conditions]
        bottoms = [0] * len(conditions)
        figure, axis = plt.subplots(figsize=(9, 5))
        for exit_id in ids:
            values = [grouped[key][exit_id] for key in conditions]
            axis.bar(labels, values, bottom=bottoms, label=exit_id)
            bottoms = [bottoms[index] + values[index] for index in range(len(values))]
        axis.set_ylabel("Accepted agents")
        axis.set_title(f"{scenario}: exit shares")
        axis.tick_params(axis="x", rotation=25)
        axis.legend(title="Exit", fontsize=8)
        figure.tight_layout()
        figure.savefig(figures_dir / f"exit_shares_{scenario}.png", dpi=160)
        plt.close(figure)


def _convergence_figures(export_dir: Path, figures_dir: Path, plt) -> None:
    path = export_dir / "convergence.csv"
    if not path.exists():
        return
    rows = read_rows(path)
    if not rows:
        return
    grouped: dict[str, dict[int, list[float]]] = defaultdict(lambda: defaultdict(list))
    for row in rows:
        condition = row.get("condition", "")
        iteration = as_int(row.get("iteration"))
        cost = as_float(row.get("best_cost"))
        if condition and iteration > 0 and cost is not None:
            grouped[condition][iteration].append(cost)
    if not grouped:
        return
    figure, axis = plt.subplots(figsize=(9, 5))
    for condition in sorted(grouped, key=condition_key):
        iterations = sorted(grouped[condition])
        values = [statistics.fmean(grouped[condition][iteration]) for iteration in iterations]
        axis.plot(iterations, values, label=label(condition))
    axis.set_xlabel("Iteration")
    axis.set_ylabel("Best objective cost")
    axis.set_title("Convergence of the budgeted search conditions")
    axis.legend(fontsize=8)
    figure.tight_layout()
    figure.savefig(figures_dir / "convergence.png", dpi=160)
    plt.close(figure)


def _density_queue_figures(export_dir: Path, runs: list[dict[str, str]], figures_dir: Path, plt) -> None:
    run_map = {row.get("demo_id", "").lower(): row for row in runs}
    recordings = list(export_dir.rglob("recording.jsonl"))
    if not recordings:
        return
    grouped: dict[tuple[str, str], dict[int, list[float]]] = defaultdict(
        lambda: {"density": defaultdict(list), "queue": defaultdict(list)}
    )
    seen: set[tuple[str, str]] = set()
    for path in sorted(recordings):
        demo_id = path.parent.name.lower()
        run = run_map.get(demo_id)
        if not run:
            continue
        key = (run.get("scenario", ""), run.get("condition", ""))
        if key in seen:
            continue
        seen.add(key)
        with path.open(encoding="utf-8") as handle:
            for line in handle:
                try:
                    record = __import__("json").loads(line)
                except Exception:
                    continue
                if record.get("type") != "tick":
                    continue
                sim = record.get("sim", {})
                second = int(float(sim.get("time", record.get("t", 0.0))))
                density = as_float(str(sim.get("density_mean", 0.0)))
                if density is not None:
                    grouped[key]["density"][second].append(density)
                queue = 0.0
                for exit_row in record.get("exits", []):
                    if isinstance(exit_row, list) and len(exit_row) > 5:
                        queue += float(exit_row[5])
                grouped[key]["queue"][second].append(queue)
    if not grouped:
        return
    for scenario in sorted({key[0] for key in grouped}):
        density_figure, density_axis = plt.subplots(figsize=(9, 5))
        queue_figure, queue_axis = plt.subplots(figsize=(9, 5))
        drew = False
        for (row_scenario, condition), data in sorted(
            grouped.items(), key=lambda item: (item[0][0], condition_key(item[0][1]))
        ):
            if row_scenario != scenario:
                continue
            for axis, field in ((density_axis, "density"), (queue_axis, "queue")):
                bins = sorted(data[field])
                if not bins:
                    continue
                values = [statistics.fmean(data[field][second]) for second in bins]
                axis.plot(bins, values, label=label(condition))
            drew = True
        if not drew:
            plt.close(density_figure)
            plt.close(queue_figure)
            continue
        density_axis.set_xlabel("Time since run start (s)")
        density_axis.set_ylabel("Mean local density (persons/m²)")
        density_axis.set_title(f"{scenario}: mean density")
        density_axis.legend(fontsize=8)
        density_figure.tight_layout()
        density_figure.savefig(figures_dir / f"density_{scenario}.png", dpi=160)
        plt.close(density_figure)
        queue_axis.set_xlabel("Time since run start (s)")
        queue_axis.set_ylabel("Total queued agents")
        queue_axis.set_title(f"{scenario}: exit queues")
        queue_axis.legend(fontsize=8)
        queue_figure.tight_layout()
        queue_figure.savefig(figures_dir / f"queue_{scenario}.png", dpi=160)
        plt.close(queue_figure)


def make_figures(rows: list[dict[str, str]], output_dir: Path) -> str:
    try:
        import matplotlib.pyplot as plt
    except Exception as exc:  # pragma: no cover - optional dependency
        return f"Figures skipped: matplotlib unavailable ({exc}).\n"

    valid, _ = split_valid(rows)
    figures_dir = output_dir / "figures"
    figures_dir.mkdir(parents=True, exist_ok=True)
    scenarios = sorted({row.get("scenario", "") for row in valid})
    for scenario in scenarios:
        scenario_rows = [row for row in valid if row.get("scenario", "") == scenario]
        groups = group_rows(scenario_rows, ("scenario", "condition"))
        labels = []
        data = []
        for (_scenario, condition), group in sorted(
            groups.items(), key=lambda item: condition_key(item[0][1])
        ):
            values = [valid_total(row) for row in group]
            values = [value for value in values if value is not None]
            if values:
                labels.append(label(condition))
                data.append(values)
        if not data:
            continue
        figure, axis = plt.subplots(figsize=(10, 5))
        axis.boxplot(data, tick_labels=labels)
        axis.set_ylabel("Total evacuation time (s)")
        axis.set_title(f"{scenario}: total evacuation time by condition")
        axis.tick_params(axis="x", rotation=25)
        figure.tight_layout()
        figure.savefig(figures_dir / f"box_total_{scenario}.png", dpi=160)
        plt.close(figure)

    paired = [
        (
            as_float(row.get("predicted_completion_s")),
            valid_total(row),
            row.get("scenario", ""),
        )
        for row in valid
    ]
    paired = [item for item in paired if item[0] and item[1]]
    if paired:
        predicted = [item[0] for item in paired]
        measured = [item[1] for item in paired]
        figure, axis = plt.subplots(figsize=(6, 6))
        axis.scatter(predicted, measured, alpha=0.7)
        low = min(predicted + measured)
        high = max(predicted + measured)
        axis.plot([low, high], [low, high], linestyle="--", color="black")
        axis.set_xlabel("Predicted completion (s)")
        axis.set_ylabel("Measured total (s)")
        axis.set_title("Predicted versus measured")
        figure.tight_layout()
        figure.savefig(figures_dir / "predicted_vs_measured.png", dpi=160)
        plt.close(figure)

        errors = [measured_value - predicted_value for predicted_value, measured_value, _ in paired]
        means = [(predicted_value + measured_value) / 2 for predicted_value, measured_value, _ in paired]
        bias = statistics.fmean(errors)
        sd = statistics.stdev(errors) if len(errors) > 1 else 0.0
        figure, axis = plt.subplots(figsize=(7, 4))
        axis.scatter(means, errors, alpha=0.7)
        axis.axhline(bias, color="black", label=f"bias {bias:.2f} s")
        axis.axhline(bias + 1.96 * sd, color="gray", linestyle="--", label="95% limits")
        axis.axhline(bias - 1.96 * sd, color="gray", linestyle="--")
        axis.set_xlabel("Mean of predicted and measured (s)")
        axis.set_ylabel("Measured - predicted (s)")
        axis.set_title("Bland-Altman")
        axis.legend()
        figure.tight_layout()
        figure.savefig(figures_dir / "bland_altman.png", dpi=160)
        plt.close(figure)

    _arrival_figures(output_dir, rows, figures_dir, plt)
    _exit_share_figures(output_dir, rows, figures_dir, plt)
    _convergence_figures(output_dir, figures_dir, plt)
    _density_queue_figures(output_dir, rows, figures_dir, plt)

    return f"Figures written to {figures_dir}.\n"


def main() -> int:
    try:
        sys.stdout.reconfigure(encoding="utf-8")
    except Exception:
        pass
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("export_dir", type=Path)
    parser.add_argument("--out", type=Path, default=None)
    parser.add_argument(
        "--figures",
        action="store_true",
        help="Write box, predicted-vs-measured and Bland-Altman figures.",
    )
    parser.add_argument(
        "--all-pairs",
        action="store_true",
        help="Report all pairwise comparisons as exploratory (not confirmatory).",
    )
    args = parser.parse_args()

    runs_path = args.export_dir / "runs.csv"
    if not runs_path.exists():
        raise SystemExit(f"runs.csv not found in {args.export_dir}")

    rows = read_rows(runs_path)
    exits_path = args.export_dir / "exits.csv"
    sections = [
        "# Analysis summary",
        "",
        f"Source: `{args.export_dir}`  ",
        f"Runs: {len(rows)}  ",
        "Primary rule: each scenario separately; complete runs only; nine "
        "pre-specified contrasts against C0 with Holm correction; secondary "
        "outcomes exploratory.",
        "",
        descriptive_table(rows, rows),
        prediction_table(rows),
        stability_table(rows),
        inferential(rows, args.all_pairs),
    ]
    if exits_path.exists():
        sections.append(exit_table(exits_path))
    if args.figures:
        sections.append(make_figures(rows, args.export_dir))

    text = "\n".join(section for section in sections if section)
    text = text.replace("nan-nan", "-").replace("nan", "-")
    out_path = args.out or (args.export_dir / "analysis_summary.md")
    out_path.write_text(text, encoding="utf-8")
    print(text)
    print(f"\nWrote {out_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

# S2 preliminary analysis

Complete S2 block of `experiments/assignment_150_v1.json`: 150 agents, 30 x 20 m,
four exits at **1.6 / 1.1 / 0.7 / 0.4 persons/s**, ten seeds per condition,
**100/100 cells complete**.

## Result

- Friedman chi2 = 58.233, p = 2.933e-09, Kendall W = 0.647.
- Eight of the nine C1-C9 versus C0 contrasts survive Holm correction. Nearest
  is not significant after correction (Holm p = 0.0528).
- Baseline mean total time: **77.25 s** (SD 12.27).
- Capacity-aware conditions are best: C3 greedy capacity **52.51 s**, C6 ACO
  **52.55 s**, C5 local search **53.12 s**, C4 greedy congestion **54.97 s**.
- Nearest (**94.39 s**, +22.2%) and equal split (**110.60 s**, +43.2%) are
  **worse** than the baseline. Equal split is significantly worse after Holm;
  nearest is descriptively worse but not significant after correction.
- The flow conditions remain better than the baseline (C9 55.86 s, -27.7%;
  C8 56.50 s, -26.9%) but are no longer the best mean.
- Prediction bias is larger than in S1: **+12.87 to +18.56 s** (optimizer
  under-predicts). Nearest and equal split have the largest bias.
- Across-seed CV is 9.6-28.3%; capacity-aware greedy is the most stable (9.6%)
  and equal split the least (28.3%).
- Assignment coverage is 87.3% (mean 131 of 150 agents); 14.6 use the logit
  fallback.

## Files

- `analysis_summary.md` - full descriptive, prediction, stability, inferential
  and exit tables.
- `runs.csv`, `agents.csv`, `exits.csv`, `solves.csv`, `convergence.csv` - tidy
  data used by the analysis.
- `figures/` - box, arrival, exit-share, density, queue, convergence,
  predicted-vs-measured and Bland-Altman figures.
- `data_dictionary.md` - field definitions.

## Reproduce

```text
python experiments/combine_scenario.py <experiment_dir> S2_asymmetric <out_dir>
python experiments/analyze_export.py <out_dir> --figures
python tools/make_results_tables.py <out_dir>/analysis_summary.md S2_asymmetric
python tools/make_coverage_table.py <out_dir>
```

The raw recordings stay in the user data experiment folder; this folder keeps
the tidy tables, analysis and figures.

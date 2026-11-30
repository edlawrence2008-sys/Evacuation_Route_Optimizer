# S1 preliminary analysis

Complete S1 block of `experiments/assignment_150_v1.json`: 150 agents, 30 x 20 m,
four exits at 1.2 persons/s, ten seeds per condition, 100/100 cells complete.
The S2 block is archived separately under `docs/analysis/S2_prelim/`.

## Result

- Friedman chi2 = 29.280, p = 0.000581, Kendall W = 0.325.
- All nine C1-C9 versus C0 contrasts survive Holm correction.
- Mean total time: C0 64.05 s (SD 9.66); optimized conditions 38.77-45.44 s.
- Time-expanded flow is fastest (38.77 s), but confidence intervals overlap;
  the study does not identify a single best optimizer.
- Prediction bias is positive (4.4-11.1 s): the optimizer under-predicts
  measured completion. Nearest is best calibrated; local search is worst.
- CV is 9.6-18.4%; all conditions are below the 20% descriptive instability
  line.

## Files

- `analysis_summary.md` - full descriptive, prediction, stability, inferential
  and exit tables.
- `runs.csv`, `agents.csv`, `exits.csv`, `solves.csv`, `convergence.csv` - tidy
  data used by the analysis.
- `figures/` - box, arrival, exit-share, density, queue, convergence,
  predicted-vs-measured and Bland-Altman figures.
- `data_dictionary.md` - field definitions.

## Reproduce

The combined export was built from the completed cell exports and analysed with:

```text
python experiments/combine_scenario.py <experiment_dir> S1_symmetric <out_dir>
python experiments/analyze_export.py <out_dir> --figures
```

The raw recordings stay in the user data experiment folder; this folder keeps
the tidy tables, analysis and figures.

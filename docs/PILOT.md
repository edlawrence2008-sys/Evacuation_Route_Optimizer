# 300-agent pilot

> **Outcome (2026-11-30).** The 300-agent design was rejected and the reported
> study uses 150 agents. The 200-cell S1/S2 batch is complete (200/200, 0
> failures); the cross-scenario summary and Chapter 4/5 are written. The
> sections below are the chronological pilot record, so early checklists still
> describe the 300-agent gate. See "200-cell batch (started)" for the decision.

> Week 1 gate. Run on the frozen `experiment-v1` build (commit `990103b`) plus
> the pilot harness in `tests/pilot_runner.*`. Do not change game code during
> the pilot.

## Cells

| Cell | Purpose |
|---|---|
| `S1_symmetric\|baseline\|1001\|1` | 300 agents, 4 balanced exits, no optimizer |
| `S1_symmetric\|local_search\|1001\|1` | Same scene, optimized assignment, 2000 ms budget |
| `S2_asymmetric\|baseline\|1001\|1` | 300 agents, unequal exit rates |
| `S3_spawner_scale\|baseline\|1001\|1` | optional 600-spawn scale check |

## Method

```
godot --headless --path . res://tests/pilot_runner.tscn
```

The harness loads `Maps/test.tscn`, builds the scenario fixture through
`ExperimentRunner`, records each cell, exports the tidy tables, and prints:

- wall-clock per cell (includes fixture build, solve, simulation and export);
- `ok`, `complete`, `timed_out`, `agents_spawned`, `agents_evacuated`,
  `solver_solves`;
- the total `user://experiments_pilot` size.

## Acceptance

- [ ] S1/S2 spawn 300/300 agents; `agents_active = 300`.
- [ ] S1/S2 optimized cell reports `solver_solves = 1`.
- [ ] `predicted_remaining_s` / `measured_remaining_s` are aligned and the sign
      is `measured - predicted`.
- [ ] No run-relative field exceeds the horizon.
- [ ] The fixture uses only the expected four exits; no inherited spawners.
- [ ] A cell is complete before the 300 s horizon, or the censoring reason is
      recorded.
- [ ] Wall-clock and raw storage are measured; if a cell exceeds ~6 min or
      ~150 MB, record the mitigation decision.

## Results

_To be filled after the run._

| Cell | Wall s | Spawned | Evacuated | Complete | Solves | Raw size |
|---|---:|---:|---:|---|---:|---:|
| S1 baseline | ~310 | 300 | 185 | false (300 s timeout) | 0 | 61.5 MB |
| S1 local search | ~? (stopped at 182 s sim) | 300 | 165 | false (135 active plateau) | 1 | n/a |
| S2 baseline | not run (blocked) | | | | | |
| S3 baseline (optional) | not run (blocked) | | | | | |

## Go / no-go

- [x] 300/300 spawn works.
- [x] Single-solve holds on the local-search cell (`solver_solves = 1`).
- [ ] Prediction alignment holds; the optimized cell was stopped before export.
- [x] Runtime/storage fit the batch budget: ~73 MB and ~5m10s per 300 s cell;
      200 cells is ~15 GB and ~17 h.
- [ ] No pilot bug requires a code change: **failed**. The crowd jams at
      300 agents; the batch is blocked.

## Findings

_To be filled after the run._

### S1 baseline (seed 1001)

- 300 spawned, 185 evacuated, **115 still active at the 300 s horizon**; run is
  incomplete (`failed_paths=15`, deaths 0).
- Peak density **2.92 p/m²**, mean 1.47; contact exposure is high.
- Exit admissions: E1 59, E2 30, E3 25, E4 71. At the end, 115 agents were still
  assigned across E2 (17), E3 (42) and E4 (56); E1 had cleared.
- The 115 active agents have **436–538 route changes each** but
  `stuck_strikes=0`. They are in a repath/corner/congestion-detour churn loop:
  each new route resets the stuck sample, so the stuck handler never fires and
  the agents never clear the jam.
- `agents.csv` labelled the rows `greedy` although the run was `baseline`; the
  exporter used the last solver algorithm from the summary. Fixed in
  `_agent_rows()` to use the same `optimizer.available`/configuration source as
  `runs.csv`.
- Cell size: 73.1 MB total, 61.5 MB raw; wall-clock ~5m10s for a 300 s cell.
  A 200-cell batch is therefore ~17 h and ~15 GB before compression, which is
  feasible over two nights but leaves no room for a second full run.

The pilot did **not** pass the "complete before horizon" gate. Do not start the
200-cell batch until the baseline can either complete or the paper's primary
outcome is changed to a censored/time-to-event analysis with a pre-registered
rule.

### S1 local search (seed 1001)

- The optimized cell reached 165 evacuated by 91 s, then **plateaued at 135
  active from 91 s to 182 s**. It was stopped early; the same repath/jam
  signature as the baseline, so the problem is not baseline-specific.
- The local search solve itself worked (`solver_solves = 1`); the failure is in
  crowd movement after assignment.

### Root cause: inherited streamed terrain

Raw `tick` data at 300 s shows the 115 active agents are all `seeking_exit`,
at speed 0.001-0.05, with `route_points=1-2` and a remaining path of 2-5 m.
Their y positions are **1.75-2.75 m**, while the exit trigger is a 1 m radius /
2 m tall cylinder at y=1. They are standing on the open save's streamed
terrain, above the fixture floor. The fixture disabled the `ChunkStreamer` but
left its already-built chunk meshes/collision in place. The 436-538 route
changes are a symptom of being stranded above the trigger, not the primary
cause.

Earlier repath-interval tuning and the instant-exit diagnostic are superseded
by this finding.

### Fix applied

`ExperimentFixture._disable_auxiliary_systems()` now clears the streamer's
`_mesher` after disabling it. `tests/pilot_runner.tscn` now instances
`scenes/player.tscn` only (no `Maps/test.tscn`, no save, no streamer), so the
pilot cannot inherit the active save's terrain.

### Clean-scene results

| Cell | Active at 30 s | Note |
|---|---:|---|
| S1 300 baseline, clean scene | 208 | improved from 232; not complete; stopped at 30 s |
| S1 150 baseline, clean scene | **complete** | 150/150 evacuated; 56.8 s simulation; 60.8 s wall; 6.7 MB |
| S1 150 local search, clean scene | 19 at 30 s | stopped at 30 s; likely completes |

The 150-agent fallback is the viable reduced design if the clean 300-agent cell
still jams. The batch stays blocked until a full clean 300 cell completes, or
the paper adopts 150 agents for S1/S2.

### Conclusion

Do not start the 200-cell batch yet. Run the clean 300 baseline and local search
to completion. If they complete, keep 300. If not, switch S1/S2 to 150 agents
and update Chapter 3 / Table 7 before running the batch.

### 200-cell batch (started)

The 300-agent design was rejected after the clean scene still had 202 active at
30 s. The 150-agent design was adopted: `experiments/assignment_150_v1.json`
contains S1/S2, 10 conditions, 10 seeds = **200 cells**. The batch is running
headless from `tests/pilot_runner.tscn` with `PILOT_ALL=1`; resume from
`user://experiments/assignment_150_v1/completed.json`.

| Item | Value |
|---|---|
| Manifest | `experiments/assignment_150_v1.json` |
| Cells | 200 (S1/S2 × 10 conditions × 10 seeds) |
| Agents | 150 per cell |
| Expected wall-clock | ~3-4 h at ~60 s/cell plus solve/export |
| Expected raw size | ~1.3-1.5 GB (6.7 MB/cell) |
| Completeness rule | `require_complete: true`; failures are recorded and resumed |

Chapter 4/5 and the remaining figures wait for this batch.

S1 is complete at 100/100 cells. The S1 analysis gives Friedman
chi2=29.280, p=0.000581, Kendall W=0.325; all nine C0 contrasts survive Holm
correction. Mean total time falls from 64.05 s (C0) to 38.77-45.44 s for the
nine optimized conditions. S2 is complete at 100/100 cells: Friedman
chi2=58.233, p=2.933e-09, Kendall W=0.647; eight of nine contrasts survive
Holm. Capacity-aware conditions remain 26.9-32.0% faster than the baseline,
but nearest (+22.2%) and equal split (+43.2%) are slower under the asymmetric
rates. The S1 and S2 tables and figures are archived under
`docs/analysis/S1_prelim/` and `docs/analysis/S2_prelim/` and written into
Chapter 4.


# 300-agent pilot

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

### Root cause hypothesis

The active agents have very high `route_changes` while `stuck_strikes` stays 0.
Corner/congestion repaths fire every 1-2 s, each new path resets the stuck
sample, and the stuck handler never runs. At high density the agents cycle
between routes instead of yielding or pushing through. This is a
pathing/stuck-detection interaction, not an exit-capacity shortage: exit queues
peak at 4-12, while 115-135 agents are stuck in the room.

### Fix attempt 1: repath intervals (failed)

`CORNER_REPATH_INTERVAL` 1.0 -> 3.0 s and `CONGESTION_REPATH_INTERVAL`
2.0 -> 5.0 s made throughput worse: **248 active at 30 s and 237 at 60 s**,
versus 232 and 179 on the original build. The change was reverted.

### Diagnostic: instant admission

`experiments/pilot_diagnostic.json` repeats S1 with the same 300 agents and
1 m exits but `exit_service_rate = 0` (instant admission). It is a diagnostic,
not the paper design. At 30 s it had **166 active** versus 232 on the finite-rate
baseline, but at 61 s it was still **159 active**; instant admission only
delayed the jam. The bottleneck is **crowd movement/pathing at 300 agents**, not
exit service capacity. The diagnostic was stopped early.

### Conclusion

The 300-agent S1 design is not runnable on the current movement model: both the
baseline and local search plateau with 115-135 active agents, and instant exits
do not clear the crowd. Do not start the 200-cell batch. The next work item is a
movement investigation, not more data collection:

1. Test `use_physics_contact = true` / engine collision for the 300-agent cell.
2. Test a lower density (150 agents) as a fallback design.
3. Only then revisit the exit-rate/trigger-radius assumptions.

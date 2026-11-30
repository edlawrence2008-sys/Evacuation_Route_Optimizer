# Project status

> Single source of truth for what this submission is, what it claims, and what
> is deliberately out of scope. Update this page before README, paper, UI or
> credits when the status changes.

## Product

**Evacuation Route Optimizer** is a research paper plus a reproducible Godot
simulator. The sandbox is the apparatus; the paper is the deliverable.

The optimizer **assigns agents or cohorts to exits**. It does not choose
corridors or waypoint routes. Route Paint is a separate navigation-cost tool,
not part of the experimental treatment.

## Claim

A controlled comparison of multi-exit **exit-assignment** methods under one
pedestrian model, one navigation layer, one objective and one budget rule, with
measured outcomes and a predicted-versus-measured error analysis.

It does **not** claim:

- route-level or corridor-level optimisation;
- hazard-aware, fire-aware or smoke-aware routing;
- safety or injury optimisation;
- real-building validation or empirical calibration;
- that any method is generally best outside the tested scenarios.

## Submission design

| Block | Design | Status |
|---|---|---|
| S1 symmetric | 150 agents, 30 × 20 m, 4 exits at 1.2 p/s, single solve | Complete, 100/100 cells |
| S2 asymmetric | 150 agents, 30 × 20 m, 4 exits at 1.6/1.1/0.7/0.4 p/s, single solve | Running |
| S3 scale | 600 spawned, 40 × 24 m, continuous re-solve, 4 conditions | Omitted |
| S4 disruption | 150 agents, E4 disabled at 20 s, 4 conditions | Omitted |
| Same-seed repeats | C0/C1/C5 × 3 × S1/S2 | Optional |
| 250 ms sensitivity | C5–C7 × 10 seeds × S1/S2 | Optional |

Minimum submission target: **S1 + S2, 10 conditions, 10 seeds = 200 cells.**
If time is short, reduce conditions, not seeds, and state the reduced design in
Chapter 3/5.

## In scope

- Social Force movement, desired-speed distribution, pre-movement delay.
- Weighted A* navigation and optional flow fields.
- Exit admission/service-rate/queue policy.
- Cohorts, per-exit cost fields, objective, baselines, ACO, PSO, local search,
  static and time-expanded flow.
- Recording, demo playback, comparison, tidy export, analysis script.

## Experimental / not claimed

Water, gas/smoke hazards, structural integrity, fire, ragdolls, procgen, and
the sandbox building tools are **not** part of the study. They are allowed in
the build as apparatus, but they must not appear in the paper's claims.

## Current state

- Fonts: Dogica/Dogica Pixel (OFL 1.1), 7:12 Serif (CC BY-SA 3.0); Pixelta and
  the unused commercial/fan fonts removed.
- Music: none bundled; `MusicManager` is a silent stub until replacement tracks
  are added.
- Credits: `resources/credits/credits.json` lists original art/code, addons,
  fonts, research model and method references.
- Tests: `tools/run_tests.ps1` passes **726 checks, 0 failures, 20 harnesses**
  (18 assertion harnesses + 2 benchmarks); see `tests/README.md`.
- Experiment batch: **running**. S1 is complete (**100/100 cells**; Friedman
  p = 0.000581; all nine C0 contrasts significant after Holm). S2 has completed
  its baseline block (**110/200 cells**; S2 baseline 77.25 s, SD 12.27, CV
  15.9%). Resume from `user://experiments/assignment_150_v1/completed.json`.
- Build: version `1.0.0`; export preset in `export_presets.cfg`; export
  templates must be installed locally before building.

## Frozen experiment build

- Commit: `990103b` (code freeze); tag `experiment-v1` points at this commit.
  Documentation commits after the freeze do not change the build.
- Tags: `experiment-v1` (original code freeze), `experiment-v1.1` (pilot
  harness + `agents.csv` condition fix), `experiment-v1.2` (clean-scene fixture
  fix), `experiment-v1.3` (150-agent reduced-density design + 200-cell batch
  manifest + provenance/references).
- Code changes after the freeze require a new tag (`experiment-v1.3` or later)
  and a rerun of the affected cells.

## Known release gaps

- 300-agent design **rejected**: the clean scene still jammed at 202 active at
  30 s; the 150-agent baseline completed 150/150 in 56.8 s simulation / 60.8 s
  wall, 6.7 MB per cell. The 200-cell S1/S2 batch is running from
  `assignment_150_v1`. See `docs/PILOT.md`.
- Chapter 4 now has S1 results (Tables 9a-12a), the evidence-backed discussion
  and the limitations. The cross-scenario summary, S2 rows and Chapter 5 final
  evidence wait for the S2 batch.
- Parameter provenance table (§3.13.8) and the missing empirical references
  are added; the reference audit (`tools/audit_references.py`) passes with 57
  cited entries and no unknown citations; Figure 1 is regenerated
  (`tools/make_figure1.py`). The internal image/anchor check
  (`tools/check_links.py`) also passes.
- Figure pipeline: box, arrival/survival, exit shares, density/queue,
  convergence, predicted-vs-measured and Bland-Altman are implemented. Overlay
  screenshots remain manual.
- `docs/CODEBASE_ANALYSIS.md` is archived; `docs/ARCHITECTURE.md` is the
  current architecture page.
- The local `.godot_broken2/` directory is corrupt at the filesystem level. It
  is git-ignored, untracked and not in the build; delete it with a filesystem
  repair/cleanup tool when possible.
- Sound-effect provenance is still being finalised; do not treat the current
  SFX set as cleared for redistribution.

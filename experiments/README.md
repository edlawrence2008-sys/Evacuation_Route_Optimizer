# Experiments and exports

This folder holds manifest files for the batch runner and saved evacuation plans
are written to the user directory, not here.

## Run a batch

The checked-in manifest uses **self-contained fixture presets**, so it needs no
save:

1. Load any 3D map (for example `Maps/test.tscn`). The runner builds the fixture
   floor/exits/spawners in the current scene.
2. Validate without running:

   ```text
   experiment_dry_run res://experiments/assignment_comparison_v1.json
   ```

3. Run:

   ```text
   experiment_start res://experiments/assignment_comparison_v1.json
   ```

### Full paper batch

The reported study uses the reduced 150-agent manifest. Run it headless so the
run survives a closed editor:

```text
PILOT_ALL=1 PILOT_MANIFEST=res://experiments/assignment_150_v1.json \
  godot --headless --path . res://tests/pilot_runner.tscn
```

On Windows PowerShell, set the environment variables with `$env:PILOT_ALL='1'`
and `$env:PILOT_MANIFEST='res://experiments/assignment_150_v1.json'` before
starting Godot. The runner skips every cell already in `completed.json`, so the
same command resumes.

The in-editor `experiment_paper_plan` / `experiment_paper` commands still refer
to the older 280-cell plan (S1/S2/S3/S4, 300/600 agents). That plan is
superseded: the 300-agent design did not complete, and S3/S4 are omitted.

A fixture scenario is declared with `fixture_preset` (`s1`/`s2`/`s3`/`s4`) or a
custom `fixture` dictionary. To use a hand-made save instead, set `save_slug`
(and `load_save: true` to switch to it) plus the expected exits/rates.

The fixture builds a fresh isolated navigation grid and hides the open save's
grid. It does not mutate the live terrain or depend on water/hazard systems.
`spawn_clearance` and the declared population are checked before a run: S1/S2
use 1.0 m clearance on 30 x 20 m with 150 agents at 0.25 persons/m². A scenario
may override `conditions`, `solve_mode`, `expected_solves`, and
`pre_movement_*`.

The checked-in manifests are:

- `assignment_150_v1.json` - **the reported 200-cell S1/S2 comparison**
  (150 agents, 10 conditions, 10 seeds);
- `pilot_150.json` - single-cell 150-agent pilot;
- `assignment_comparison_v1.json` - legacy 280-cell S1-S4 plan, superseded;
- `repeat_reliability.json` - C0/C1/C5 same-seed repeats;
- `sensitivity_250ms.json` - C5-C7 at a 250 ms budget;
- `smoke_test.json` / `smoke_optimized.json` - tiny runner/export checks;
- `smoke_300.json` - 300-agent fixture/capacity/single-solve check;
- `smoke_complete.json` - complete 300-agent run for prediction/export verification.

The runner skips cells already listed in
`user://experiments/<experiment>/completed.json` when `resume` is true. Use
`only` to run a substring of cell ids and `repeat` for same-seed repeats.

## Output

Each cell writes:

```
user://experiments/<experiment>/cells/<cell_id>/
    runs.csv
    agents.csv
    exits.csv
    solves.csv
    convergence.csv
    data_dictionary.md
    export.json
    raw/<demo_id>/{recording.jsonl,manifest.json,summary.json}
    plans/<demo_id>.json
```

At the end the runner also writes a combined table set to
`user://experiments/<experiment>/` plus `summary.json` and `completed.json`.
`ExperimentExporter` shows the absolute user-directory path in the console and
in the Simulation panel's export status.

`experiments/analyze_export.py` reads a folder's `runs.csv` (and the other tidy
tables) and writes `analysis_summary.md` with descriptive statistics,
predicted-versus-measured error, stability, Friedman and Holm-corrected
contrasts when pandas/scipy are available.

### Combine a finished scenario before the batch ends

```text
python experiments/combine_scenario.py <experiment_dir> S1_symmetric <out_dir>
python experiments/analyze_export.py <out_dir> --figures
```

`combine_scenario.py` reads `completed.json`, concatenates the complete cells of
one scenario, and links the raw recordings so the arrival, density and queue
figures can be produced before the other scenario finishes. `--figures` adds
box, arrival/survival, exit-share, density, queue, convergence,
predicted-vs-measured and Bland-Altman figures.

## Saved plans

The Optimizer panel's **Saved plans** section captures the current assignment
and the routes the agents are walking. **Arm at Start** applies it to the next
run. Plans live at:

```
user://saves/<save_slug>/plans/<plan_id>.json
```

They are plain JSON and are suitable for figures, appendices, or loading into
another run of the same layout. A plan made on a different exit set/layout is
refused by default; the console `plan_apply` reports the mismatch.

## Tidy tables

See the generated `data_dictionary.md` in each export. The tables join on
`run_id`; `demo_id` identifies the source recording. The raw files are copied
beside the tables so an export is self-contained.

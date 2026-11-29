# Tutorial — Building, Simulating, and Running the Paper Experiment

> **Status:** 2026-11-28 — **complete user tutorial**. Consul is now the in-game guide: he explains the controls, sets up a demo, can start a run, enable the optimizer, export a result, and start the full paper batch. He also answers typed keywords in his textbox.
>
> This page is the written version of the same tutorial. Every action below exists in the current build.

---

## 1. What Consul is for

Consul is the small character who appears from the right side of the screen when you ring his bell or press the summon input. He is not a modal tutorial that locks the game. He is a **help assistant with hands**:

- he explains what a control does;
- he can build a small tutorial room for you;
- he can start a run, enable the optimizer, run one solve, and export the result;
- he can start the complete research-paper batch;
- he answers typed keywords in his textbox.

Open the inventory and ring the **bell** in the top-right corner. The first summon shows the tutorial menu; later summons show the same menu with a shorter greeting.

### Consul menu

| Choice | What happens |
|---|---|
| **Set up a demo** | Builds a 24 × 12 m room with two exits, one spawner, 30 agents and a clean navigation grid. Existing exits/spawners and the live crowd are cleared first. |
| **Start the run** | Calls the same Start path as the Simulation panel. Record On Start is enabled. |
| **Enable optimizer** | Enables the optimizer, selects congestion-aware greedy, opens the Optimizer panel and requests one solve. |
| **Export last run** | Writes the tidy tables for the last demo to `user://exports`. |
| **Paper experiment** | Explains and can start the full `experiment_paper` batch. |
| **Ask a question** | Opens the keyword box. Type a word such as `optimizer`, `export`, `seed` or `paper`. |

Consul asks whether you want to do each step yourself or have him do it. When he
explains a control, he moves next to it and points at it; when you choose **You
do it**, he performs the action (build the demo, start the run, enable the
optimizer, solve once, export, or start the paper batch).

Menu choices also accept the number keys **1–5**; **Enter** confirms the focused button. This is useful if the mouse is busy or the dialogue is moving.

### Consul's personality and tips

Consul introduces himself and the project before offering to do anything. He has
an **About the project** option, occasional research tidbits, and a randomized
summon line every time you ring ("You rang?", "Back again?", "I was counting
cohorts."). Some summons add a natural tip; repeated ringing gets progressively
more annoyed and eventually produces an easter egg.

The textbox stretches its middle section horizontally as the line types, keeps
the pixel-art side caps, and slides away from the screen edge when the line would
otherwise be clipped. Its tail follows Consul, so it angles toward him even when
the panel has slid sideways. Choices use a grid that fits as much as possible
inside the box, widening only as far as the labels and the line need. The whole
panel eases to its new size instead of snapping, and the buttons squash in one at
a time from Consul's side of the box. When the conversation ends the panel folds
back to a narrow strip and fades out while Consul leaves.

Consul's eye no longer locks onto the cursor all the time. Most lines are aimed
straight back at the player, with occasional glances at the cursor, the textbox,
or something random, and he looks directly at a control while pointing at it. He
also bounces and blinks on line changes for a little more life.

### Consul in the Demo Player and Demo Comparer

The Demo Player and Demo Comparer each have an **Ask Consul** button in the
top bar. Consul appears beside the window and **points at** the control he is
explaining:

- Demo Player: timeline, play/frame controls, agent inspector, assignment
  overlay, and Export Data.
- Demo Comparer: shared clock, metric rows, difference list, final summary, and
  verdict.

The first time you open each view, Consul offers a short guided tour
automatically. Later, press **Ask Consul** or choose the topic from his menu. He
uses the same textbox and keyword answers as in the main game.

### Asking Consul a question

The textbox has a **Type a keyword...** field when you choose **Ask a question** (or after an answer, **Ask another**). Press Enter or **Ask**. Consul matches the first keyword in his knowledge base and answers. If the answer has a **Do it** button, pressing it performs the action.

Useful keywords:

`inventory`, `build`, `block`, `place`, `route`, `paint`, `simulation`, `start`, `reset`, `seed`, `exit`, `evac`, `spawner`, `optimizer`, `assignment`, `cohort`, `greedy`, `aco`, `pso`, `flow`, `plan`, `save`, `apply`, `export`, `csv`, `analysis`, `experiment`, `paper`, `batch`, `repeat`, `statistics`, `results`, `density`, `queue`, `contact`, `water`, `hazard`, `consul`.

If a word is not recognised, Consul lists the supported topics. He does not invent an answer.

---

## 2. The five-minute tour

1. Open the inventory, ring the bell, and choose **Set up a demo**.
2. Choose **Start the run**. The spawner creates 30 agents and they walk to the two exits.
3. Press **F4** to see total, average, P95 and maximum evacuation time.
4. Summon Consul again and choose **Enable optimizer**. One solve is requested; cohorts change colour and lines show cohort → exit assignments.
5. Choose **Export last run**. The Export button and `user://exports` contain the tidy tables.
6. Open `docs/EXPERIMENTS.md` (or the console `export last`) to find the exact output folder.

This is the same loop the paper experiment automates at scale.

---

## 3. Controls

| Action | Default |
|---|---|
| Open/close inventory | `R` |
| Open console | backquote / the console input action |
| Toggle statistics | `F3` |
| Toggle evacuation results | `F4` |
| Place / remove | left click / right click |
| Rotate placeable | `Q` |
| Use / interact | `E` |
| Noclip | console `noclip` or the configured action |
| Ring for Consul | bell in the top-right of the inventory |

The exact key names are in Settings → Controls. Consul inserts the current key name when he says `{console}`, `{statistics}` or `{results}`.

---

## 4. Building and inventory

The inventory has five categories:

- **Blocks** — full blocks, slabs, stairs and panels, grouped by material.
- **Placeables** — simulation objects, devices and foliage.
- **Useables** — tools such as Route Paint.
- **Simulation** — Start, Reset, seed, quota, cap, recording and export.
- **Agents** — per-agent parameters.

Click a block or placeable to put it in the selected hotbar slot. Left click places; right click removes. Hold and drag to fill a rectangular area. The Property tab shows the selected item's stats and editable exports.

**Route Paint** is a navigation-cost tool, not a block. Hold the tool, left click a start cell, left click a destination to commit the corridor, right click to erase. Painted cells cost less for A*, flow fields and the optimizer. They do not create buildings and they do not force an exit.

---

## 5. Simulation

Open **Simulation**:

- **Seed** — the run seed. The paper design uses seeds 1001–1010.
- **Quota / Cap** — total spawn target and live-agent cap.
- **Start** — applies the seed and limits, clears the pause, and starts the run.
- **Reset** — stops the run and clears the crowd.
- **Pause spawning** — pauses spawning without resetting the run.
- **Record On Start** — records a demo whenever Start is pressed.
- **Start Recording** — starts or stops a recording immediately.
- **Populate / Random Populate** — creates a pre-populated crowd rather than a spawner wave.
- **Export Last Run / Export All / Open Exports** — writes and opens the tidy tables.

A run that does not evacuate everyone is **incomplete**, not fast. Do not use a single best run as a condition's result.

---

## 6. Optimizer

Open **Optimizer** from the Simulation panel.

- **Enable** turns the assignment layer on.
- **Method** selects the condition: nearest, equal split, capacity-aware greedy, congestion-aware greedy, local search, ACO, PSO, static flow or time-expanded flow.
- **Objective** selects balanced, fastest, congestion, safety or disruption weights. The paper uses balanced.
- **Cohort size / max cohorts** control the search granularity.
- **Run once** requests one solve immediately. It does not re-solve every frame.
- **Auto-solve / Keep re-solving / interval** control the run policy. S1/S2 in the paper use a single solve.
- **Hysteresis** prevents a cohort flipping between near-tied exits.
- **Overlay** draws cohort → exit lines, agent colours and exit labels.
- **Saved plans** captures a plan, applies it, arms it for the next Start, shows it, or loads it into Route Paint.

The optimizer chooses **exits**, not corridors. A plan may include the routes the agents were walking, but the decision variable is still the exit assignment.

---

## 7. Plans, routes, and demos

These are different objects:

| Object | What it is |
|---|---|
| **Assignment** | The exit chosen for each cohort/agent. |
| **Plan** | A saved assignment plus recorded route polylines. Reusable after a reset. |
| **Painted route** | A navigation-cost preference. It does not assign exits. |
| **Demo** | The recorded event stream of one run. Source of the measured outcomes. |

A plan made on a different layout is refused. A flow-field run has no stored route polyline; the plan then stores the assignment and the UI draws an "assignment only" stem.

---

## 8. Results, statistics, and exports

- **F4 / Evacuation Results** — total, average, median, P95, maximum, exit shares, queue and density summaries for the current run.
- **F3 / Statistics** — live crowd, path and congestion view.
- **Simulation → Export Last Run** — writes one demo to `user://exports/<demo_id>/`.
- **Simulation → Export All** — writes every demo in the active save to one folder.
- **Open Exports** — opens the folder in the system file browser.

The tidy tables are:

```
runs.csv
agents.csv
exits.csv
solves.csv
convergence.csv
routes.csv
data_dictionary.md
raw/<demo_id>/{recording.jsonl,manifest.json,summary.json}
plans/<demo_id>.json
```

Run-relative times are exported separately from absolute session times. Prediction fields use `measured − predicted`; see the data dictionary and `docs/EXPERIMENTS.md`.

---

## 9. The full paper experiment — one command

The console command is:

```text
experiment_paper
```

It runs, in order:

1. `assignment_comparison_v1.json` — 280 primary/secondary cells:
   - S1 and S2: 10 conditions × 10 seeds each = 200
   - S3 and S4: 4 conditions × 10 seeds each = 80
2. `repeat_reliability.json` — 18 same-seed repeat cells.
3. `sensitivity_250ms.json` — 60 cells for the 250 ms budget check.

Total planned: **358 cells**.

What the command does automatically:

- validates all three manifests before starting;
- builds the isolated fixtures;
- sets the seed, condition and solve policy for every cell;
- records and exports each run;
- resumes completed cells when restarted;
- writes `user://experiments/paper_experiment/paper_run.json` and `ANALYSIS.md`.

Check the plan without running:

```text
experiment_paper_plan
```

Follow or stop it:

```text
experiment_status
experiment_abort
```

`experiment_abort` stops after the current cell; `resume` skips completed cells on the next run.

The command does **not** run Python. It writes `ANALYSIS.md` with the analysis commands. From the project root:

```text
python experiments/analyze_export.py "<export folder>" --figures
```

There are three export folders, one per manifest, under `user://experiments/`.

### What to do if the batch is interrupted

1. Do not delete `completed.json`.
2. Run `experiment_paper` again. Completed cells are skipped.
3. Check `experiment_status` and `paper_run.json`.
4. If a cell failed, fix the cause and run that manifest with `experiment_start <manifest>` and `only` filtering, or rerun the paper command.

---

## 10. Console quick reference

| Command | Purpose |
|---|---|
| `experiment_paper` | Run the full 358-cell paper batch. |
| `experiment_paper_plan` | Validate and count the batch without running. |
| `experiment_start <manifest>` | Run one manifest. |
| `experiment_dry_run <manifest>` | Validate one manifest. |
| `experiment_status` | Show runner/paper state. |
| `experiment_abort` | Stop after the current cell. |
| `fixture_build tutorial` | Build the 24 × 12 m Consul demo room. |
| `fixture_build s1/s2/s3/s4` | Build a paper fixture. |
| `fixture_build clear` | Remove the fixture and restore the previous grid. |
| `export last` / `export all` | Write tidy tables. |
| `plan_save` / `plan_apply` / `plan_render` | Save, apply or draw a plan. |
| `route_paint_clear` | Clear the painted corridor for this layout. |
| `help` | List console commands. |

---

## 11. Troubleshooting

| Symptom | Check |
|---|---|
| Start does nothing | There is no spawner or population. Run `fixture_build tutorial` or place a spawner. |
| Consul does not appear | Open the inventory and press the bell; check the `ConsulDialogue` node is present. |
| Consul's answer is wrong | He matches the first keyword; use a narrower word such as `plan` or `export`. |
| `experiment_paper` says a manifest is invalid | Run `experiment_paper_plan` and fix the reported manifest. |
| A cell fails with “populate spawned 0/N” | The fixture capacity is below the declared population; check the fixture dimensions and clearance. |
| Export is empty | Start a recorded run first; Check `Record On Start` or press `Start Recording`. |
| Plan refuses to apply | The layout/signature changed. Re-solve or use a plan saved on this layout. |
| Results show incomplete | Some agents did not evacuate before the horizon or died. It is not a fast run. |

---

## 12. What the tutorial deliberately does not claim

- It does not replace reading `docs/SIMULATION_MODEL.md`, `docs/OPTIMIZER.md`, `docs/EXPERIMENTS.md`, or the manuscript.
- It does not claim the crowd model is behaviourally validated.
- It does not claim hazard-aware, safety-optimized or real-building evacuation.
- It does not run the paper analysis inside Godot; the analysis script is Python and must be run externally.

---

## 13. Acceptance checklist

- [x] Consul can set up a tutorial room, start a run, enable the optimizer, solve once, and export.
- [x] Consul can start the full paper batch.
- [x] The textbox accepts keywords and returns a supported answer.
- [x] Actions are real: they call the same fixture, simulation, optimizer and export paths as the UI.
- [x] The written tutorial matches the implemented commands.
- [x] The paper batch validates as 358 cells and writes its bundle.

The tutorial is complete when a new user can finish the five-minute tour without opening the source code, and can start the paper batch with one command after reading this page.

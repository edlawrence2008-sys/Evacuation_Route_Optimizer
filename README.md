# Evacuation Route Optimizer

A Godot 4 voxel evacuation simulator and research apparatus: build an
institutional floor plan, place crowd spawners and exits, run a Social Force
Model crowd through it, and measure how the evacuation went.

> **Status: research prototype + submission study.** Building, crowd simulation,
> exits, metrics, per-run recording, demo playback, synchronized demo comparison
> and the experiment harness work end-to-end. The *optimizer* assigns **exits**,
> not routes, and is implemented through phase 3b: spatial cohorts, per-exit cost
> fields, the objective, the baselines, ACO, PSO and two min-cost-flow models, a
> bridge that applies assignments and adopts late spawns, run recording and a
> right-side Optimizer panel. Multi-objective terms and hazard-aware routing are
> still pending. See [`docs/STATUS.md`](docs/STATUS.md) for the submission scope,
> [`docs/OPTIMIZER.md`](docs/OPTIMIZER.md) for the design,
> [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md),
> [`docs/DEMOS.md`](docs/DEMOS.md), and
> [`docs/SIM_MEASUREMENTS.md`](docs/SIM_MEASUREMENTS.md).

## Requirements

- **Godot 4.7.2** (project features `4.7`, `mobile` renderer, Jolt physics).
  `mobile` is a desktop GPU-cost choice, not a phone-port commitment.
- Windows is the tested platform; the input map assumes keyboard + mouse.

## Run it

1. Open the project folder in Godot and press **F5**.
2. The game boots into the 3D main menu.
   - **Saves** -> pick a slot, then **Load Selected**, or **New Map...** for a
	 Blank Platform or Heightmap Terrain. **World Type** opens the shared World
	 Settings dialog (type, size, seed). **Sort** cycles Last Played (default),
	 Date Created, Alphabetically and Date Modified. Loading freezes the player
	 until the saved spawn chunk has collision, so you cannot fall through an
	 unloaded floor.
   - **Extras** -> Credits - **Settings** -> Graphics / Gameplay / Audio.
3. In game, open the inventory (**R**) -> **Placeables** and place a
   `Spawner` and an `Evac Point`. The **Build** tab on the left has a
   **Brushes** toggle (Cuboid/Sphere/Cylinder/Surface/Cluster) plus
   Tool/Placement/Pattern rows. Brushes are one click and disable stretch/drag;
   breaking with a brush removes the same brush shape instead of starting a
   drag, placeable brushes spawn one copy per footprint cell, placeable drags
   use the Pattern filter, and palette brushes/drags roll a random palette
   block for every cell. With brushes off, the same Tool/Placement/Pattern
   settings apply to the normal drag plane. An empty hand draws no ghost; the
   ghost turns white when the click would change nothing. The tab's layout is authored in
   `scenes/inventory/BuildTab.tscn`. Connected blocks also generate slabs and
   stairs with the same dynamic CTM borders, and `_colorbase` autoblocks and CTM
   sources expand into the palette colors from `textures/color_palettes/`; the
   block-group chooser shows color swatches without moving when you click one,
   and clicking a shape assigns it to the active hotbar slot.
4. Open **Simulation** and press **Start**. **F3** shows statistics, **F4**
   opens the evacuation results. **F9** toggles the movement tuning overlay in
   debug builds (see [`docs/PLAYER_MOVEMENT.md`](docs/PLAYER_MOVEMENT.md)).
5. **Esc** opens the pause menu (Settings, Statistics, Saves, Quit).

The main scene itself ships only an 80-cell starter platform plus ambient false
boids, so a fresh boot has no spawners or exit until you place them. Bird
emitters expose per-emitter flock settings and a `flock_group`; emitters in
different groups keep separate particle layers, repel/spook each other, and
will not merge into one flock. The old nine-spawner demo lives in the save slot
`testing_testing_things_just_got_interesting`.

## Controls (defaults)

| Action | Key |
|---|---|
| Move / jump / sprint / crouch | WASD / Space / Ctrl / Shift |
| Look | Mouse |
| Place / break | RMB / LMB (hold and drag for areas; brushes/drags also edit sub-levels) |
| Pick block | Middle mouse |
| Grab (hold) | G (2D line beam) |
| Useables physics gun | LMB grab/hold, RMB freeze, hold Q + mouse to rotate, Sprint snaps, `,`/`.` distance |
| Useables fire tool | LMB ignite any block or sub-level cell; non-fuel surfaces self-extinguish |
| Useables static bodifier | LMB convert an aimed sub-level into permanent world/map blocks |
| Useables nav bodifier | LMB freeze a sub-level and bake an invisible diagonal nav grid; RMB unbakes |
| Useables dupe gun | LMB duplicate the aimed sub-level, cells and attached placeables |
| Rotate held stairs or placeable | Q |
| Toggle build plane (floor/wall) | Alt |
| Toggle inventory | R |
| Hotbar slots | 1 ... 9 |
| Interact | E |
| Console | `/` |
| Statistics / results | F3 / F4 |
| Debug noclip | V |

Bindings are the `project.godot` defaults; the pause menu's Controls page can
rebind them and saves overrides to `user://input_map.cfg`.

## Run recordings

**Simulation -> Record Run** is on by default. Each run becomes a demo in the
active save's library:

`user://saves/<save_slug>/demos/<demo_id>/`

with `recording.jsonl` (snapshots plus route, exit, queue, contact, navigation,
environment and disruption events), `demo.json` (name/description/folder),
`manifest.json` (experiment metadata/schema) and `summary.json` (aggregates).
The **Simulation** panel's Seed box sets the run seed (with **Random** for a new
one); the same seed, layout and parameters reproduce serials, desired speeds and
spawn cells, and the seed is saved with the map. Blocks placed or broken during
a run are recorded as environment events and surfaced in the player (green/red
markers and `placed`/`broke` timeline entries) and in the comparer's per-demo
edit counts.
Open **Esc -> Demos** to rename, describe, folder, duplicate, delete or play a
recording. The in-map player has play/pause, scrubbing, speed, frame stepping,
a free-flight noclip camera (tap `V` to toggle, hold to reset the camera to the overview), agent inspection, route/exit/density/contact views and an event timeline. **Compare** selects 2-6 demos and opens a synchronized comparer: one
timeline over all runs, overlaid agents, a shared free-flight camera, and charts for evacuated/active agents,
global density, exit throughput, peak contact force and route changes, plus
trajectory divergence, exit-assignment and disruption-response differences and
a configuration diff. See
[`docs/DEMOS.md`](docs/DEMOS.md) and
[`docs/SIM_MEASUREMENTS.md`](docs/SIM_MEASUREMENTS.md).

## Tests

Run the maintained suite from the project root:

```
powershell -ExecutionPolicy Bypass -File tools/run_tests.ps1
```

Expected: `total checks=726 failures=0 harnesses=20` - eighteen assertion
harnesses plus two timing-only benchmarks. The runner covers the optimizer,
navigation, crowd/scale, demo player/comparer, recording, procgen, chunk store,
heightmap and PNG worlds, hazard, experiment tools, player movement and the
settings UI. See [`tests/README.md`](tests/README.md) for the individual
commands and expected counts.

## Documentation

- [`docs/README.md`](docs/README.md) - documentation index and conventions.
- [`docs/STATUS.md`](docs/STATUS.md) - product, claim, scope and current state.
- [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) - architecture, systems, data flows, test map and limits.
- [`docs/SIMULATION_MODEL.md`](docs/SIMULATION_MODEL.md) - crowd model and performance.
- [`docs/EVACUATION_POINTS.md`](docs/EVACUATION_POINTS.md) - exit throughput and capacity.
- [`docs/FALSE_BOIDS.md`](docs/FALSE_BOIDS.md) - ambient birds.
- [`docs/SIM_MEASUREMENTS.md`](docs/SIM_MEASUREMENTS.md) - recorded measurements and run files.
- [`docs/DEMOS.md`](docs/DEMOS.md) - per-save demo library, in-map player and comparer.
- [`docs/OPTIMIZER.md`](docs/OPTIMIZER.md) - design for the missing decision layer: contracts, objective, algorithm order, roadmap.
- [`docs/EXPERIMENTS.md`](docs/EXPERIMENTS.md) - reusable saved evacuation plans, the batch runner, tidy CSV export and the new research measurements.
- [`docs/TUTORIAL.md`](docs/TUTORIAL.md) - draft first-run tutorial flow, requirements and copy.
- [`docs/MAIN_MENU_AND_CREDITS.md`](docs/MAIN_MENU_AND_CREDITS.md) - menu, saves, credits and the currently empty music manager.
- [`docs/RENDERER_AND_ENGINE.md`](docs/RENDERER_AND_ENGINE.md) - renderer/engine decision: stay on `mobile`, profiler evidence, godot_voxel and rimworld3d review.
- [`docs/JIGSAW_STRUCTURES.md`](docs/JIGSAW_STRUCTURES.md) - feasibility study for deterministic jigsaw structures and an in-game editor (not implemented).
- [`docs/AUTHORED_EVACUATION_ROUTES.md`](docs/AUTHORED_EVACUATION_ROUTES.md) - investigation into authored routes and optimizer usefulness (route prototype removed; redesign pending).
- [`docs/CONTENT_GENERATORS.md`](docs/CONTENT_GENERATORS.md) - editor-side block/connected-block/foliage/voxel-icon generators and the Project -> Tools menu.
- [`docs/archive/`](docs/archive/) - dated changelog, verification log, earlier analyses.

## Credits and licences

Original project art, models, textures and code are by **Ed Lawrence Zenarosa**.
The project is split-licensed:

- [`LICENSE`](LICENSE) - original source code and project-authored data under
  **MIT-0** (use it freely, no credit required).
- [`ASSETS-LICENSE.md`](ASSETS-LICENSE.md) - original art, models, textures and
  audio under **CC BY 4.0** (free to use, credit required).
- [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) - engine, addons, referenced
  code and audio notices. Third-party components keep their own licences and are
  not relicensed by the project.
- [`textures/NPC/ALL-RIGHTS-RESERVED.md`](textures/NPC/ALL-RIGHTS-RESERVED.md) -
  the realistic NPC sprites depict real people and are **all rights reserved, not
  licensed for reuse**.
- [`font/LICENSES.md`](font/LICENSES.md) and [`font/OFL.txt`](font/OFL.txt) -
  Dogica / Dogica Pixel (SIL OFL 1.1) and 7:12 Serif (CC BY-SA 3.0).
- In-game **Extras -> Credits** (data in
  `resources/credits/credits.json`) - the same credits and research/method
  references.

The CC BY 4.0 asset grant does **not** cover third-party addons, fonts or the
realistic NPC sprites. Some bundled addons (notably `EmacEArtStylizedGrass` and
`stylized_toon_lite`) may not be redistributed as source; see
[`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).

## Repository layout

| Path | Purpose |
|---|---|
| `Maps/`, `scenes/` | Game, UI, menus, placeables, NPC and inventory scenes |
| `scripts/` | World, NPC, building, UI logic, components, autoloads |
| `resources/` | MeshLibrary, block materials, palettes, icons, credits, dialogue |
| `textures/`, `models/`, `shaders/`, `sounds/` | Art and audio |
| `addons/` | Day/night cycle, CRT, toon shading, acoustic raytracer, world generators (see `THIRD_PARTY_NOTICES.md`) |
| `tests/` | Headless checks: optimizer analysis layer, nav API, bridge/recording/UI, 600-agent scale (see [`tests/README.md`](tests/README.md)) |
| `docs/` | Documentation (see above) |

## Known limitations

- No authored level or shipped scenario; the game scene is a starter platform.
- The optimizer is implemented through phase 3b (assignment, baselines, ACO,
  PSO, two min-cost-flow models, recording, side panel, periodic re-solve,
  late-spawn coverage, assignment overlay and saved reusable plans).
  Multi-objective terms, automatic disruption re-solve and hazards are not
  implemented. A manifest batch runner (`ExperimentRunner`) and tidy CSV export
  (`ExperimentExporter`) now automate the 10-condition x 10-seed matrix; a full
  600-agent run still takes real simulation time. Phased plan in
  [`docs/OPTIMIZER.md`](docs/OPTIMIZER.md); harness details in
  [`docs/EXPERIMENTS.md`](docs/EXPERIMENTS.md).
- Kinematic agents do not collide with the world; contact is a soft force.
- Exit throughput/capacity are policy models, not door geometry.
- Procgen: **New Map -> World Type -> World Settings** creates a bounded
  `HeightmapTerrainGenerator` world (128/256/384) in both the main menu and the
  pause menu. The same dialog can import a **PNG Map** (`PngMapGenerator`), using
  the image as a brightness heightmap or a colour-to-block map, with a
  configurable blocks-per-pixel scale, automatic nearest-block mapping for
  photos, a hybrid height-PNG + colour-PNG mode, 90° rotation plus E-W/N-S
  flips, and an N/E/S/W image/block preview. The cell store is packed 3D
  sections and the runtime GridMap mirror
  is dropped. Distance LOD (full <=8 chunks, 2x <=14, 4x beyond) with far-collision
  gating is **opt-in** via `/lod on`, so existing saves keep their full-detail
  look. Generation and the final save flush are still main-thread, so a Large
  (384x384) world takes ~17 s one-time; a 64-chunk generated distance still needs
  worker threads.

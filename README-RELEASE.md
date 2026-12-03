# Evacuation Route Optimizer 1.0.0

A Godot 4 voxel evacuation simulator and research apparatus. Build an indoor
floor plan, place crowd spawners and exits, run a Social Force Model crowd, and
inspect the measured evacuation.

**Scope.** The optimizer assigns agents or cohorts to **exits**. It does not
choose corridors or waypoint routes. The study is simulation-only; it does not
claim real-building validity, hazard awareness, or safety optimisation.

## Run

Start `EvacuationRouteOptimizer.exe`. The build is a Windows x86_64 release and
does not need the Godot editor.

## Quick start

1. Open **Saves -> New Map** (or load the demo save) and build a floor with at
   least one spawner and one evacuation point.
2. Open **Simulation** and press **Start**.
3. **F3** shows live statistics; **F4** opens the evacuation results.
4. **Export Last Run** writes the tidy tables and recording to
   `%APPDATA%\Godot\app_userdata\Evacuation Route Optimizer\`.
5. Open **Demos** to replay a run or compare two to six runs side by side.

## Controls

| Action | Key |
|---|---|
| Move / jump / sprint / crouch | WASD / Space / Ctrl / Shift |
| Look | Mouse |
| Place / break | RMB / LMB |
| Pause menu | Esc |
| Statistics / results | F3 / F4 |
| Toggle noclip | V |

Bindings can be changed in the pause menu; overrides are saved to
`user://input_map.cfg`.

## Experiments and data

The reported study is a 200-cell S1/S2 comparison at 150 agents. The manuscript,
tidy exports, analysis scripts and figures are distributed with the research
package, not inside the game folder. The experiment harness is in
`tests/pilot_runner.tscn` and the manifests are in `experiments/`.

## Licences

- Project code: MIT-0 (`LICENSE`) - no credit required.
- Original art, models, textures and audio: CC BY 4.0 (`ASSETS-LICENSE.md`) -
  credit required.
- Realistic NPC sprites: all rights reserved, not licensed for reuse
  (`textures/NPC/ALL-RIGHTS-RESERVED.md`).
- Third-party addons, fonts and engine: `THIRD_PARTY_NOTICES.md`,
  `font/LICENSES.md`, `font/OFL.txt`.

## Known limits

- The study uses one 30 x 20 m fixture family, 150 agents, ten seeds and
  modelled exit service rates. It is not an empirical calibration.
- Hazard, fire, smoke, water and structural systems are apparatus only; they
  are not coupled to the optimizer's cost model.
- S3 (scale) and S4 (disruption) were omitted from the reported design.
- Music is not bundled.

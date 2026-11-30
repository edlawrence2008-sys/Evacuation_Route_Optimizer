# Release checklist

> Version: 1.0.0. This page covers the build and submission package. It is not
> the paper checklist; see `STATUS.md` and the paper's Definition of Done.
>
> **Status (2026-11-30):** tag `v1.0.0` created; 726 tests pass; Windows build
> exported and smoke-tested headless (exit 0); paper, data and Windows packages
> are in `dist/`.

## 1. Freeze

- [ ] `git status` is clean (the only allowed exception is the local corrupted
  `.godot_broken2/`, which is git-ignored and must not be committed).
- [ ] The experiment build is tagged; the current 150-agent build is
  `experiment-v1.3`. The earlier `experiment-v1` / `v1.1` / `v1.2` tags record
  the superseded 300-agent and pilot stages.
- [ ] No code changes during data collection. A fix requires a new tag
  (`experiment-v1.4` or later) and a rerun of the affected cells.

## 2. Tests

```
powershell -ExecutionPolicy Bypass -File tools/run_tests.ps1
```

Expected: `total checks=726 failures=0 harnesses=20`.

- 18 assertion harnesses + 2 timing-only benchmarks.
- The phase-2 test records and deletes its own demo; restore/recording tests use
  temporary folders.

## 3. Build

Requirements: Godot **4.7.2** and the matching **export templates** installed in
the editor (Editor -> Manage Export Templates). The repository does not vendor
the templates.

```
godot --headless --path . --export-release "Windows Desktop" build/windows/EvacuationRouteOptimizer.exe
```

The preset is `export_presets.cfg` (Windows Desktop, x86_64). The export filter
includes:

- `THIRD_PARTY_NOTICES.md`
- `LICENSE`
- `font/LICENSES.md`
- `font/OFL.txt`
- `README-RELEASE.md`

Verify those files are next to the executable after the build. If the build
uses an embedded PCK, the notices are still in the package; keep a copy beside
the executable for readability.

## 4. Clean-machine smoke test

On a folder/machine without the editor:

- [ ] The main menu opens; the title uses Dogica and does not clip.
- [ ] Credits opens; sections and font/audio notices are present; no music
  credits are shown.
- [ ] Saves/New Map works; load a blank platform.
- [ ] The Consul tutorial can build the demo room and start a run.
- [ ] Simulation Start, F3 statistics, F4 results, Export Last Run work.
- [ ] No missing-resource errors in the log.

## 5. Data package

- [ ] `user://experiments/assignment_150_v1/` exports are copied to the archive.
- [ ] `runs.csv`, `agents.csv`, `exits.csv`, `solves.csv`, `convergence.csv`,
  `routes.csv`, `data_dictionary.md`, raw recordings and plans are retained
  according to the stated retention rule. The manuscript repository keeps the
  aggregate tables and figures; `routes.csv` and raw recordings stay in the
  experiment archive.
- [ ] Commit hash, manifest hash, export hash and hardware/OS/GPU/RAM are
  recorded in the paper's Data Availability section.
- [ ] The analysis script reproduces Tables 9a-12b and the figures.

## 6. Tag and package

- [ ] `config/version = "1.0.0"`.
- [ ] Tag `v1.0.0` after the paper, data and build are final.
- [ ] Zip the executable folder, the paper PDF, the export bundle and a short
  `README-RELEASE.md` with controls and the data-availability link.
- [ ] Do not ship raw experiment data inside the game folder; keep the data
  package separate.

## 7. Known gaps to state in the release notes

- The reported design is S1 + S2 at 150 agents; S3/S4, the same-seed repeats
  and the 250 ms sensitivity check are omitted. State this in the release notes.
- Hazard-aware routing, route-level optimisation, empirical calibration and
  multi-objective terms are future work.
- Music is not bundled.

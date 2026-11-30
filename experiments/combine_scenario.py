"""Combine completed cell exports for one scenario into one analysis folder.

Usage:
    python experiments/combine_scenario.py <experiment_dir> <scenario_id> <output_dir>

The experiment_dir is the per-save experiment folder containing completed.json
and cells/. The output folder gets the six tidy CSVs, the data dictionary and
hard-linked raw recordings so arrival/density/queue figures can be generated
before the full batch finishes.
"""
from __future__ import annotations

import csv
import json
import os
import shutil
import sys
from pathlib import Path

TABLES = [
    "runs.csv",
    "agents.csv",
    "exits.csv",
    "solves.csv",
    "convergence.csv",
    "routes.csv",
]


def main() -> int:
    if len(sys.argv) != 4:
        raise SystemExit(__doc__)
    experiment = Path(sys.argv[1])
    scenario = sys.argv[2]
    output = Path(sys.argv[3])
    completed = json.loads((experiment / "completed.json").read_text(encoding="utf-8"))
    cells = []
    for cell_id, entry in completed.items():
        if not entry.get("complete"):
            continue
        if entry.get("scenario") != scenario:
            continue
        cells.append((cell_id, entry))
    cells.sort()
    if not cells:
        raise SystemExit(f"no complete cells for {scenario}")
    output.mkdir(parents=True, exist_ok=True)
    print(f"scenario={scenario} cells={len(cells)} output={output}")

    for table in TABLES:
        rows = []
        header = None
        for _cell_id, entry in cells:
            cell_dir = Path(os.path.expandvars(r"%APPDATA%\Godot\app_userdata\Evacuation Route Optimizer")) / entry["export_dir"].replace("user://", "")
            path = cell_dir / table
            if not path.exists():
                continue
            with path.open(encoding="utf-8", newline="") as handle:
                reader = csv.reader(handle)
                this_header = next(reader, None)
                if this_header is None:
                    continue
                if header is None:
                    header = this_header
                rows.extend(reader)
        if header is not None:
            with (output / table).open("w", encoding="utf-8", newline="") as handle:
                writer = csv.writer(handle)
                writer.writerow(header)
                writer.writerows(rows)
            print(f"  {table}: {len(rows)} rows")

    for _cell_id, entry in cells:
        cell_dir = Path(os.path.expandvars(r"%APPDATA%\Godot\app_userdata\Evacuation Route Optimizer")) / entry["export_dir"].replace("user://", "")
        for recording in cell_dir.rglob("recording.jsonl"):
            demo_id = recording.parent.name
            target = output / "raw" / demo_id / "recording.jsonl"
            if target.exists():
                continue
            target.parent.mkdir(parents=True, exist_ok=True)
            try:
                os.link(recording, target)
            except OSError:
                shutil.copy2(recording, target)
    dictionary = next((next(cell_dir.glob("data_dictionary.md")) for _cid, entry in cells
                       for cell_dir in [Path(os.path.expandvars(r"%APPDATA%\Godot\app_userdata\Evacuation Route Optimizer")) / entry["export_dir"].replace("user://", "")]
                       if (cell_dir / "data_dictionary.md").exists()), None)
    if dictionary and not (output / "data_dictionary.md").exists():
        shutil.copy2(dictionary, output / "data_dictionary.md")
    print("done")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

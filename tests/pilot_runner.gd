extends Node

## Week 1 pilot harness. Loads the normal map, runs a small set of experiment
## cells through the real ExperimentRunner, and prints wall-clock/storage.
##
## Headless:
##   PILOT_CELLS="S1_symmetric|baseline|1001|1,S1_symmetric|local_search|1001|1,S2_asymmetric|baseline|1001|1" \
##   godot --headless --path . res://tests/pilot_runner.tscn

const MANIFEST := "res://experiments/assignment_comparison_v1.json"
const DEFAULT_CELLS := "S1_symmetric|baseline|1001|1,S1_symmetric|local_search|1001|1,S2_asymmetric|baseline|1001|1"


func _ready() -> void:
	await get_tree().process_frame
	await get_tree().process_frame

	var manifest := OS.get_environment("PILOT_MANIFEST").strip_edges()
	if manifest.is_empty():
		manifest = MANIFEST

	if OS.get_environment("PILOT_ALL").strip_edges() == "1":
		var started := Time.get_ticks_msec()
		print("PILOT batch start %s" % manifest)
		var result: Dictionary = await ExperimentRunner.start_from_file(manifest, {})
		var wall_s := (Time.get_ticks_msec() - started) / 1000.0
		print("PILOT batch result wall_s=%.1f ok=%s" % [
			wall_s,
			str(result.get("ok", false)),
		])
		print("PILOT batch summary %s" % JSON.stringify(result))
		var root := "user://experiments"
		print("PILOT batch storage_bytes=%d root=%s" % [
			_tree_size(root),
			ProjectSettings.globalize_path(root),
		])
		print("PILOT batch done")
		get_tree().quit(0)
		return

	var configured := OS.get_environment("PILOT_CELLS").strip_edges()
	if configured.is_empty():
		configured = DEFAULT_CELLS

	var cells: Array[String] = []
	for value: String in configured.split(",", false):
		var cell := value.strip_edges()
		if not cell.is_empty():
			cells.append(cell)

	print("PILOT cells=%d" % cells.size())
	for cell: String in cells:
		var started := Time.get_ticks_msec()
		print("PILOT start %s" % cell)
		var result: Dictionary = await ExperimentRunner.start_from_file(manifest, {
			"only": cell,
			"output_root": "user://experiments_pilot",
			"resume": false,
			"abort_on_failure": false,
			"require_complete": false,
		})
		var wall_s := (Time.get_ticks_msec() - started) / 1000.0
		var summary: Dictionary = result.get("summary", {})
		var first: Variant = null
		var completed: Array = summary.get("completed", [])
		if not completed.is_empty():
			first = completed[0]
		print("PILOT result %s wall_s=%.1f ok=%s" % [
			cell,
			wall_s,
			str(result.get("ok", false)),
		])
		print("PILOT summary %s" % JSON.stringify({
			"cell": cell,
			"wall_s": wall_s,
			"result": result,
			"completed": first,
		}))

	var root := "user://experiments_pilot"
	print("PILOT storage_bytes=%d root=%s" % [_tree_size(root), ProjectSettings.globalize_path(root)])
	print("PILOT done")
	get_tree().quit(0)


func _tree_size(path: String) -> int:
	var total := 0
	var dir := DirAccess.open(path)
	if dir == null:
		return 0
	dir.list_dir_begin()
	var name := dir.get_next()
	while not name.is_empty():
		if name != "." and name != "..":
			var child := path.path_join(name)
			if dir.current_is_dir():
				total += _tree_size(child)
			else:
				var file := FileAccess.open(child, FileAccess.READ)
				if file != null:
					total += file.get_length()
					file.close()
		name = dir.get_next()
	dir.list_dir_end()
	return total

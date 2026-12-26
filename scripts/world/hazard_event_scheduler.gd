class_name HazardEventScheduler
extends Node

## Shared deterministic timeline scheduler for hazard scenarios.
## Used identically by the interactive Scenarios panel and headless batch
## experiments in ExperimentRunner.

signal event_triggered(event: Dictionary, sim_time: float)
signal schedule_changed
signal schedule_state_changed(running: bool)

const SCENARIOS_DIR := "user://hazard_scenarios/"
const HAZARD_WORLD_SCRIPT := preload("res://scripts/world/hazard_world.gd")
const WATER_WORLD_SCRIPT := preload("res://scripts/world/water_world.gd")
const EARTHQUAKE_SYSTEM_SCRIPT := preload("res://scripts/world/earthquake_system.gd")
const SEISMIC_PROFILE_SCRIPT := preload("res://scripts/world/seismic_profile.gd")
const WORLD_FIRE_SCRIPT := preload("res://scripts/world/world_fire.gd")

const EVENT_TYPES := [
	"earthquake",
	"fire",
	"gas",
	"smoke",
	"water",
	"explosion",
	"exit_jam",
]

@export var arm_on_start: bool = true

var _events: Array[Dictionary] = []
var _fired: Dictionary = {}
var _running: bool = false
var _run_start_sim: float = 0.0
var _next_id_counter: int = 1


func _ready() -> void:
	add_to_group("hazard_scheduler")
	var gd := _get_global_data()
	if gd != null:
		if gd.has_signal("spawning_started") and not gd.is_connected("spawning_started", _on_spawning_started):
			gd.connect("spawning_started", _on_spawning_started)
		if gd.has_signal("spawning_reset") and not gd.is_connected("spawning_reset", _on_spawning_reset):
			gd.connect("spawning_reset", _on_spawning_reset)


func _get_global_data() -> Node:
	if not is_inside_tree():
		return null
	return get_node_or_null("/root/GlobalData")


func _sim_now() -> float:
	var gd := _get_global_data()
	if gd != null and gd.has_method("sim_now"):
		return float(gd.call("sim_now"))
	return float(Time.get_ticks_msec()) / 1000.0


func _on_spawning_started() -> void:
	if arm_on_start and not _events.is_empty():
		start_schedule(_sim_now())


func _on_spawning_reset() -> void:
	stop_schedule()


func set_schedule(events: Array) -> void:
	_events.clear()
	_fired.clear()
	for ev_val: Variant in events:
		if ev_val is Dictionary:
			_events.append(_normalize_event(ev_val as Dictionary))
	_sort_events()
	schedule_changed.emit()


func add_event(event: Dictionary) -> String:
	var norm := _normalize_event(event)
	_events.append(norm)
	_sort_events()
	schedule_changed.emit()
	return String(norm["id"])


func update_event(event_id: String, event: Dictionary) -> bool:
	for i in _events.size():
		if String(_events[i].get("id", "")) == event_id:
			var norm := _normalize_event(event)
			norm["id"] = event_id
			_events[i] = norm
			_fired.erase(event_id)
			_sort_events()
			schedule_changed.emit()
			return true
	return false


func remove_event(event_id: String) -> bool:
	for i in range(_events.size() - 1, -1, -1):
		if String(_events[i].get("id", "")) == event_id:
			_events.remove_at(i)
			_fired.erase(event_id)
			schedule_changed.emit()
			return true
	return false


func get_schedule() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for ev: Dictionary in _events:
		out.append(ev.duplicate(true))
	return out


func clear_schedule() -> void:
	_events.clear()
	_fired.clear()
	_running = false
	schedule_changed.emit()
	schedule_state_changed.emit(false)


func start_schedule(base_sim_time: float = -1.0) -> void:
	_fired.clear()
	_run_start_sim = base_sim_time if base_sim_time >= 0.0 else _sim_now()
	_running = true
	schedule_state_changed.emit(true)


func stop_schedule() -> void:
	_running = false
	_fired.clear()
	schedule_state_changed.emit(false)


func is_running() -> bool:
	return _running


func get_elapsed_s() -> float:
	if not _running:
		return 0.0
	return maxf(0.0, _sim_now() - _run_start_sim)


func get_fired_count() -> int:
	return _fired.size()


func _physics_process(_delta: float) -> void:
	if not _running or _events.is_empty():
		return
	var elapsed := get_elapsed_s()
	for ev: Dictionary in _events:
		if not bool(ev.get("enabled", true)):
			continue
		var ev_id := String(ev.get("id", ""))
		if _fired.has(ev_id):
			continue
		var trigger_t := float(ev.get("trigger_time_s", 0.0))
		if elapsed >= trigger_t:
			_fired[ev_id] = true
			trigger_event_now(ev)


func trigger_event_now(event: Dictionary) -> void:
	var ev_type := String(event.get("type", "")).to_lower()
	var pos := _to_vec3(event.get("position", [0.0, 1.0, 0.0]))
	var params: Dictionary = event.get("params", {}) if event.get("params") is Dictionary else {}
	var tree := get_tree()
	if tree == null:
		return
	var host := tree.current_scene if tree.current_scene != null else tree.root

	match ev_type:
		"earthquake":
			var quake := _ensure_earthquake_system(host)
			var profile_data := params.duplicate(true)
			profile_data["epicenter"] = [pos.x, pos.y, pos.z]
			var profile := SEISMIC_PROFILE_SCRIPT.from_dict(profile_data)
			quake.call("trigger_quake", profile)

		"fire":
			_ensure_hazard_world(host)
			var world_fire := _ensure_world_fire(host)
			if world_fire != null:
				var radius := maxf(0.5, float(params.get("radius", 2.0)))
				var grid := tree.get_first_node_in_group("grid_map") as NavGridMap
				if grid != null:
					var center_cell := grid.world_to_cell(pos)
					var r_cells := mini(int(ceil(radius)), 5)
					var ignited := false
					for dz in range(-r_cells, r_cells + 1):
						for dy in range(-1, 2):
							for dx in range(-r_cells, r_cells + 1):
								if Vector3(dx, dy, dz).length() <= radius:
									if bool(world_fire.call("ignite_cell", center_cell + Vector3i(dx, dy, dz))):
										ignited = true
					if not ignited:
						world_fire.call("ignite_at_world", pos)
				else:
					world_fire.call("ignite_at_world", pos)

		"gas":
			var hw := _ensure_hazard_world(host)
			if params.has("buoyancy"):
				hw.call("set_gas_buoyancy", float(params["buoyancy"]))
			hw.call("add_gas", pos, float(params.get("amount", 1.5)), float(params.get("radius", 2.5)))

		"smoke":
			var hw := _ensure_hazard_world(host)
			if params.has("buoyancy"):
				hw.call("set_smoke_buoyancy", float(params["buoyancy"]))
			hw.call("add_smoke", pos, float(params.get("amount", 1.5)), float(params.get("radius", 2.5)))

		"water":
			var ww := _ensure_water_world(host)
			ww.call("add_water_height", pos, float(params.get("amount", 1.2)), float(params.get("radius", 2.0)))

		"explosion":
			_ensure_hazard_world(host)
			var blast_r := maxf(0.5, float(params.get("radius", 4.5)))
			var terrain_r := maxf(0.0, float(params.get("terrain_radius", 2.0)))
			var dmg := maxf(0.0, float(params.get("damage", 120.0)))
			var fx_script := load("res://scripts/components/actions/explosion_effect.gd")
			if fx_script != null and host != null:
				var fx := Node3D.new()
				fx.set_script(fx_script)
				fx.set("blast_radius", blast_r)
				host.add_child(fx)
				fx.global_position = pos
			Explosion.explode(self, pos, blast_r, dmg, terrain_r, "explosion")

		"exit_jam":
			var target_id := String(params.get("exit_id", ""))
			var dur := maxf(0.0, float(params.get("duration_jam_s", 0.0)))
			for node in tree.get_nodes_in_group("EvacPoint"):
				if not is_instance_valid(node):
					continue
				var ex_id := String(node.get("exit_id")) if "exit_id" in node else ""
				if target_id.is_empty() or ex_id == target_id or node.name == target_id:
					if node.has_method("apply_scenario_jam"):
						node.call("apply_scenario_jam", dur)
					else:
						node.set("operational", false)
					if not target_id.is_empty():
						break

	event_triggered.emit(event.duplicate(true), _sim_now())


func clear_all_active_hazards() -> void:
	stop_schedule()
	var tree := get_tree()
	if tree == null:
		return
	var hw := tree.get_first_node_in_group("hazard_world")
	if hw != null and hw.has_method("clear_all"):
		hw.call("clear_all")
	var ww := tree.get_first_node_in_group("water_world")
	if ww != null and ww.has_method("clear_all"):
		ww.call("clear_all")
	var quake := tree.get_first_node_in_group("earthquake_system")
	if quake != null and quake.has_method("stop_quake"):
		quake.call("stop_quake", false)
	for wf in tree.get_nodes_in_group("voxel_fire"):
		if is_instance_valid(wf) and wf.has_method("extinguish_all"):
			wf.call("extinguish_all")
	var grid := tree.get_first_node_in_group("grid_map")
	if grid != null:
		if grid.has_method("clear_hazard_cells"):
			grid.call("clear_hazard_cells")
		if grid.has_method("clear_rubble_blocked_cells"):
			grid.call("clear_rubble_blocked_cells")
	for exit_node in tree.get_nodes_in_group("EvacPoint"):
		if is_instance_valid(exit_node) and exit_node.has_method("_reset_state"):
			exit_node.set("_hazard_compromised", false)
			exit_node.set("_scenario_jammed", false)
			exit_node.set("_scenario_jam_until_sim", -1.0)
			exit_node.set("operational", true)


func save_scenario_file(file_name: String) -> bool:
	var clean := file_name.strip_edges()
	if clean.is_empty():
		return false
	if not clean.ends_with(".json"):
		clean += ".json"
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(SCENARIOS_DIR))
	var full_path := SCENARIOS_DIR.path_join(clean)
	var f := FileAccess.open(full_path, FileAccess.WRITE)
	if f == null:
		return false
	f.store_string(JSON.stringify({
		"version": 1,
		"arm_on_start": arm_on_start,
		"hazard_events": _events,
	}, "\t"))
	f.close()
	return true


func load_scenario_file(file_name: String) -> bool:
	var clean := file_name.strip_edges()
	if not clean.ends_with(".json"):
		clean += ".json"
	var full_path := SCENARIOS_DIR.path_join(clean)
	if not FileAccess.file_exists(full_path):
		return false
	var f := FileAccess.open(full_path, FileAccess.READ)
	if f == null:
		return false
	var parsed: Variant = JSON.parse_string(f.get_as_text())
	f.close()
	if not (parsed is Dictionary):
		return false
	var d := parsed as Dictionary
	if d.has("arm_on_start"):
		arm_on_start = bool(d["arm_on_start"])
	var arr: Variant = d.get("hazard_events", [])
	if arr is Array:
		set_schedule(arr as Array)
		return true
	return false


func list_scenario_files() -> Array[String]:
	var out: Array[String] = []
	var global_dir := ProjectSettings.globalize_path(SCENARIOS_DIR)
	if not DirAccess.dir_exists_absolute(global_dir):
		return out
	var files := DirAccess.get_files_at(global_dir)
	files.sort()
	for fn: String in files:
		if fn.ends_with(".json"):
			out.append(fn.get_basename())
	return out


func _normalize_event(raw: Dictionary) -> Dictionary:
	var ev_id := String(raw.get("id", ""))
	if ev_id.is_empty():
		ev_id = "evt_%d" % _next_id_counter
		_next_id_counter += 1
	var pos := _to_vec3(raw.get("position", [0.0, 1.0, 0.0]))
	var params: Dictionary = {}
	if raw.get("params") is Dictionary:
		params = (raw["params"] as Dictionary).duplicate(true)
	return {
		"id": ev_id,
		"enabled": bool(raw.get("enabled", true)),
		"type": String(raw.get("type", "earthquake")).to_lower(),
		"trigger_time_s": maxf(0.0, float(raw.get("trigger_time_s", 0.0))),
		"position": [pos.x, pos.y, pos.z],
		"params": params,
	}


func _sort_events() -> void:
	_events.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var ta := float(a.get("trigger_time_s", 0.0))
		var tb := float(b.get("trigger_time_s", 0.0))
		if not is_equal_approx(ta, tb):
			return ta < tb
		return String(a.get("id", "")) < String(b.get("id", ""))
	)


func _to_vec3(val: Variant) -> Vector3:
	if val is Vector3:
		return val as Vector3
	if val is Array and (val as Array).size() >= 3:
		var a := val as Array
		return Vector3(float(a[0]), float(a[1]), float(a[2]))
	return Vector3.ZERO


func _ensure_hazard_world(host: Node) -> Node:
	var hw := get_tree().get_first_node_in_group("hazard_world")
	if hw != null:
		return hw
	hw = HAZARD_WORLD_SCRIPT.new()
	hw.name = "HazardWorld"
	host.add_child(hw)
	return hw


func _ensure_water_world(host: Node) -> Node:
	var ww := get_tree().get_first_node_in_group("water_world")
	if ww != null:
		return ww
	ww = WATER_WORLD_SCRIPT.new()
	ww.name = "WaterWorld"
	host.add_child(ww)
	return ww


func _ensure_earthquake_system(host: Node) -> Node:
	var eq := get_tree().get_first_node_in_group("earthquake_system")
	if eq != null:
		return eq
	eq = EARTHQUAKE_SYSTEM_SCRIPT.new()
	eq.name = "EarthquakeSystem"
	host.add_child(eq)
	return eq


func _ensure_world_fire(host: Node) -> Node:
	var wf := get_tree().get_first_node_in_group("world_fire")
	if wf != null:
		return wf
	var grid := get_tree().get_first_node_in_group("grid_map") as NavGridMap
	if grid == null:
		return null
	wf = WORLD_FIRE_SCRIPT.new()
	wf.name = "WorldFire"
	host.add_child(wf)
	wf.call("setup", grid)
	return wf

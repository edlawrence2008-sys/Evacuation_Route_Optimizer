class_name EarthquakeSystem
extends Node

## Deterministic, physics-coupled semi-realistic earthquake simulator.
##
## Features:
## - Two-phase ground motion waveform (P-wave vertical pulse -> S-wave/surface
##   mainshock -> exponential coda decay -> optional aftershocks).
## - Tiered fatigue structural damage solver (4 Hz fixed tick) with height
##   amplification, material durability/reach thresholds, and configurable block
##   filtering (bedrock, natural ground, minimum stability reach).
## - Routes structural failures through NavGridMap.remove_blocks() so
##   StructuralStability cascades unsupported structures into SubLevel debris
##   and injects dust into HazardWorld.
## - Optional secondary cascading hazards (electrical sparks -> WorldFire,
##   utility gas ruptures -> HazardWorld, exit jamming).
## - Synthesized procedural low-frequency rumble audio (non-headless only).

signal quake_started(profile: Dictionary)
signal quake_phase_changed(phase: String)
signal quake_ended(summary: Dictionary)
signal structural_failure_triggered(cells: Array[Vector3i], tier: String)

const SEISMIC_PROFILE = preload("res://scripts/world/seismic_profile.gd")
const BLOCK_MATERIALS = preload("res://scripts/block_materials.gd")

const GRAVITY_MPS2: float = 9.81
const DAMAGE_TICK_INTERVAL: float = 0.25
const MAX_CANDIDATE_CELLS: int = 4096
const MAX_SCAN_TIME_USEC: int = 6000
const MAX_SCAN_CELLS_CHECKED: int = 16000
const MAX_DAMAGE_EVAL_PER_TICK: int = 512
const MAX_FAILURES_PER_TICK: int = 6
const NATURAL_GROUND_TOKENS := ["dirt", "grass", "soil", "sand", "water", "mud", "gravel"]

var _active: bool = false
var _profile: Resource = null
var _elapsed: float = 0.0
var _wave_scale: float = 1.0
var _phase: String = "idle"
var _ground_accel: Vector3 = Vector3.ZERO
var _current_pga_g: float = 0.0
var _peak_pga_g: float = 0.0
var _damage_accum: float = 0.0
var _rng := RandomNumberGenerator.new()
var _item_meta_cache: Dictionary = {}
var _damage_cursor: int = 0
var _candidate_keys: Array[Vector3i] = []

## Candidate cell fatigue state: Vector3i -> { "damage": float, "yield": float, "amp": float, "tier": String, "pos": Vector3 }
var _candidates: Dictionary = {}
var _total_failed_cells: int = 0
var _total_tier1_failed: int = 0
var _total_tier2_failed: int = 0
var _secondary_events: int = 0
var _aftershocks_remaining: int = 0
var _next_aftershock_at: float = -1.0
var _secondary_checked_nodes: Dictionary = {}
var _saved_collapse_enabled: bool = false
var _saved_collapse_style: int = 1
var _overrode_collapse: bool = false
var _rumble_player: AudioStreamPlayer = null
var _rumble_stream: AudioStreamWAV = null


func _ready() -> void:
	add_to_group("earthquake_system")
	var gd := _get_global_data()
	reset_determinism(int(gd.get("rng_seed")) if gd != null else 12345)
	if gd != null and gd.has_signal("spawning_reset") and not gd.is_connected("spawning_reset", _on_spawning_reset):
		gd.connect("spawning_reset", _on_spawning_reset)


func _on_spawning_reset() -> void:
	var gd := _get_global_data()
	reset_for_run(int(gd.get("rng_seed")) if gd != null else -1)


func _get_global_data() -> Node:
	if not is_inside_tree():
		return null
	return get_node_or_null("/root/GlobalData")


func _sim_now() -> float:
	var gd := _get_global_data()
	if gd != null and gd.has_method("sim_now"):
		return float(gd.call("sim_now"))
	return float(Time.get_ticks_msec()) / 1000.0


func reset_determinism(seed_value: int) -> void:
	_rng.seed = int(seed_value) ^ 0x5E1531C


func reset_for_run(seed_value: int = -1) -> void:
	stop_quake(false)
	if seed_value >= 0:
		reset_determinism(seed_value)
	_peak_pga_g = 0.0
	_total_failed_cells = 0
	_total_tier1_failed = 0
	_total_tier2_failed = 0
	_secondary_events = 0
	_aftershocks_remaining = 0
	_next_aftershock_at = -1.0
	_secondary_checked_nodes.clear()


func trigger_quake(profile_or_dict: Variant) -> void:
	var profile: Resource = null
	if profile_or_dict is Resource and profile_or_dict.has_method("to_dict"):
		profile = profile_or_dict as Resource
	elif profile_or_dict is Dictionary:
		profile = SEISMIC_PROFILE.from_dict(profile_or_dict as Dictionary)
	elif profile_or_dict is String:
		profile = SEISMIC_PROFILE.from_preset(String(profile_or_dict))
	else:
		profile = SEISMIC_PROFILE.new()

	_profile = profile
	_active = true
	_elapsed = 0.0
	_wave_scale = 1.0
	_damage_accum = 0.0
	_peak_pga_g = 0.0
	_total_failed_cells = 0
	_total_tier1_failed = 0
	_total_tier2_failed = 0
	_secondary_events = 0
	_secondary_checked_nodes.clear()
	_aftershocks_remaining = maxi(0, int(profile.get("aftershock_count")))
	_next_aftershock_at = -1.0
	_damage_cursor = 0
	_candidate_keys.clear()
	_item_meta_cache.clear()

	var gd := _get_global_data()
	reset_determinism(int(gd.get("rng_seed")) if gd != null else 12345)
	_scan_candidate_cells()
	_set_phase("p_wave" if float(profile.get("p_wave_duration_s")) > 0.0 else "s_wave")
	_ensure_rumble_audio()
	quake_started.emit(profile.call("to_dict"))

	# Only enable COLLAPSE_SUBLEVEL if structural damage is on AND the quake
	# is scoped or the grid already allows collapse (prevents giant map stalls).
	var grid := _get_grid()
	if grid != null and bool(profile.get("enable_structural_damage")):
		var already_collapse := bool(grid.get("collapse_enabled"))
		if already_collapse or float(profile.get("damage_radius")) > 0.0:
			_saved_collapse_enabled = already_collapse
			_saved_collapse_style = int(grid.get("collapse_style"))
			_overrode_collapse = true
			grid.set("stability_enabled", true)
			grid.set("collapse_enabled", true)
			grid.set("collapse_style", 3) # COLLAPSE_SUBLEVEL


func stop_quake(emit_end: bool = true) -> void:
	if not _active and _aftershocks_remaining <= 0:
		return
	var was_active := _active
	_active = false
	_ground_accel = Vector3.ZERO
	_current_pga_g = 0.0
	_aftershocks_remaining = 0
	_next_aftershock_at = -1.0
	_candidates.clear()
	_restore_collapse_settings()
	if _rumble_player != null and is_instance_valid(_rumble_player):
		_rumble_player.stop()
	_set_phase("idle")
	if was_active and emit_end:
		quake_ended.emit(get_stats())


func is_shaking() -> bool:
	return _active and _current_pga_g > 0.005


func get_ground_acceleration() -> Vector3:
	return _ground_accel


func get_intensity_g() -> float:
	return _current_pga_g


func get_intensity_at(world_pos: Vector3) -> float:
	if not _active or _profile == null:
		return 0.0
	var atten := 1.0
	if _profile.use_distance_attenuation:
		var dist := world_pos.distance_to(_profile.epicenter)
		atten = 1.0 / (1.0 + pow(dist / maxf(_profile.attenuation_ref_m, 1.0), 2.0))
	elif _profile.damage_radius > 0.0:
		var dist := world_pos.distance_to(_profile.epicenter)
		if dist > _profile.damage_radius * 2.0:
			return 0.0
		atten = clampf(1.0 - maxf(0.0, dist - _profile.damage_radius) / _profile.damage_radius, 0.0, 1.0)
	return _current_pga_g * atten


func get_phase() -> String:
	return _phase


func get_stats() -> Dictionary:
	return {
		"active": _active,
		"phase": _phase,
		"current_pga_g": _current_pga_g,
		"peak_pga_g": _peak_pga_g,
		"candidate_cells": _candidates.size(),
		"failed_cells": _total_failed_cells,
		"tier1_failed": _total_tier1_failed,
		"tier2_failed": _total_tier2_failed,
		"secondary_events": _secondary_events,
	}


func _physics_process(delta: float) -> void:
	if not _active:
		if _aftershocks_remaining > 0 and _next_aftershock_at >= 0.0:
			if _sim_now() >= _next_aftershock_at:
				_trigger_aftershock()
		return

	if _profile == null:
		stop_quake(false)
		return

	_elapsed += delta
	var total: float = float(_profile.call("total_wave_duration"))
	if _elapsed >= total:
		_active = false
		_ground_accel = Vector3.ZERO
		_current_pga_g = 0.0
		_restore_collapse_settings()
		if _rumble_player != null and is_instance_valid(_rumble_player):
			_rumble_player.stop()
		_set_phase("idle")
		quake_ended.emit(get_stats())
		if _aftershocks_remaining > 0:
			_next_aftershock_at = _sim_now() + _profile.aftershock_delay_s
		return

	_update_waveform()
	_nudge_sublevels(delta)
	_update_rumble_audio()

	if _profile.enable_structural_damage or _profile.enable_secondary_hazards:
		_damage_accum += delta
		while _damage_accum >= DAMAGE_TICK_INTERVAL:
			_damage_accum -= DAMAGE_TICK_INTERVAL
			if bool(_profile.get("enable_structural_damage")):
				_step_structural_damage(DAMAGE_TICK_INTERVAL)
			if bool(_profile.get("enable_sublevel_damage")):
				_step_sublevel_damage(DAMAGE_TICK_INTERVAL)
			if bool(_profile.get("enable_secondary_hazards")):
				_step_secondary_hazards()


func _trigger_aftershock() -> void:
	if _profile == null:
		return
	_aftershocks_remaining -= 1
	_next_aftershock_at = -1.0
	_active = true
	_elapsed = 0.0
	_wave_scale = _profile.aftershock_pga_scale
	_damage_accum = 0.0
	_set_phase("aftershock")
	_ensure_rumble_audio()


func _update_waveform() -> void:
	var p_dur: float = float(_profile.get("p_wave_duration_s"))
	var s_dur: float = float(_profile.get("strong_motion_duration_s"))
	var c_dur: float = float(_profile.get("coda_duration_s"))
	var base_pga: float = float(_profile.get("pga_g")) * _wave_scale
	var f0: float = float(_profile.get("dominant_freq_hz"))
	var t := _elapsed

	var envelope := 0.0
	var vertical_bias := 0.35
	var freq: float = f0

	if t < p_dur:
		if _wave_scale >= 0.99:
			_set_phase("p_wave")
		var pt: float = t / maxf(p_dur, 0.01)
		envelope = sin(pt * PI * 0.5) * 0.28
		vertical_bias = 0.85
		freq = f0 * 1.9
	elif t < p_dur + s_dur:
		if _wave_scale >= 0.99:
			_set_phase("s_wave")
		var st: float = (t - p_dur) / maxf(s_dur, 0.01)
		# Saragoni-Hart-inspired ramp up and sustained plateau with gentle taper.
		var ramp := clampf(st / 0.15, 0.0, 1.0)
		var taper := 1.0 - 0.35 * maxf(0.0, (st - 0.65) / 0.35)
		envelope = ramp * taper
		vertical_bias = 0.32
		freq = f0
	else:
		if _wave_scale >= 0.99:
			_set_phase("coda")
		var ct: float = (t - p_dur - s_dur) / maxf(c_dur, 0.01)
		envelope = 0.65 * exp(-ct * 3.8)
		vertical_bias = 0.25
		freq = f0 * 0.85

	var w := TAU * freq
	var ax := sin(w * t) * 0.72 + sin(w * 2.13 * t + 1.1) * 0.28
	var az := cos(w * 0.89 * t + 0.5) * 0.68 + sin(w * 1.77 * t + 2.3) * 0.32
	var ay := sin(w * 1.55 * t + 0.9) * vertical_bias

	var unit_vec := Vector3(ax, ay, az)
	var mag := clampf(unit_vec.length(), 0.0, 1.4)
	_current_pga_g = base_pga * envelope * clampf(mag, 0.2, 1.0)
	_peak_pga_g = maxf(_peak_pga_g, _current_pga_g)
	_ground_accel = unit_vec * (base_pga * envelope * GRAVITY_MPS2)


func _scan_candidate_cells() -> void:
	_candidates.clear()
	_candidate_keys.clear()
	_damage_cursor = 0
	var grid := _get_grid()
	if grid == null or grid.mesh_library == null or not bool(_profile.get("enable_structural_damage")):
		return

	var start_usec := Time.get_ticks_usec()
	var library: MeshLibrary = grid.mesh_library
	var valid_items: Dictionary = {}
	for iid: int in library.get_item_list():
		valid_items[iid] = true

	var used: Array[Vector3i] = []
	if grid.has_method("get_used_block_cells"):
		used = grid.get_used_block_cells()
	if used.is_empty():
		used = grid.get_used_cells()

	var radius: float = float(_profile.get("damage_radius"))
	var radius_sq: float = radius * radius
	var ep: Vector3 = _profile.get("epicenter")
	var cell_size: Vector3 = grid.cell_size
	var ep_local := grid.to_local(ep)
	var ep_cell := Vector3(ep_local.x / maxf(cell_size.x, 0.01), ep_local.y / maxf(cell_size.y, 0.01), ep_local.z / maxf(cell_size.z, 0.01))
	var cell_radius := radius / maxf(minf(cell_size.x, minf(cell_size.y, cell_size.z)), 0.01)
	var cell_radius_sq := cell_radius * cell_radius
	var max_cands: int = mini(MAX_CANDIDATE_CELLS, maxi(128, int(_profile.get("max_candidate_cells"))))
	var height_k: float = float(_profile.get("height_amplification_k"))

	# First pass: strictly bounded cheap spatial filter + cached per-item metadata.
	var checked := 0
	var col_min_y: Dictionary = {}
	var step := maxi(1, int(ceil(float(used.size()) / float(MAX_SCAN_CELLS_CHECKED)))) if radius <= 0.0 else 1

	var idx := 0
	while idx < used.size():
		if _candidates.size() >= max_cands:
			break
		if (checked & 127) == 0 and (Time.get_ticks_usec() - start_usec) >= MAX_SCAN_TIME_USEC:
			break
		var cell: Vector3i = used[idx]
		idx += step
		checked += 1

		if radius > 0.0:
			var dx := float(cell.x) - ep_cell.x
			var dy := float(cell.y) - ep_cell.y
			var dz := float(cell.z) - ep_cell.z
			if dx * dx + dy * dy + dz * dz > cell_radius_sq:
				continue

		var item: int = grid.get_block_item(cell)
		if item < 0 or not valid_items.has(item):
			continue

		var meta: Variant = _item_meta_cache.get(item, null)
		if meta == null:
			var item_name := String(library.get_item_name(item))
			if not _passes_block_filters(item_name):
				meta = {"skip": true}
			else:
				var props: Dictionary = BLOCK_MATERIALS.properties_for_item(item_name)
				var durability: float = float(props.get("base_durability", 0.5))
				var reach: int = BLOCK_MATERIALS.stability_reach_for_item(item_name)
				var lower: String = item_name.to_lower()
				var is_fragile: bool = lower.contains("window") or lower.contains("glass") or durability <= 0.25
				var yield_g: float = 0.14 if is_fragile else lerpf(0.22, 0.58, clampf(durability, 0.0, 1.0))
				if reach <= 2 and not is_fragile:
					yield_g *= 0.85
				meta = {
					"skip": false,
					"yield": yield_g,
					"tier": "tier1_nonstructural" if is_fragile else "tier2_structural",
				}
			_item_meta_cache[item] = meta

		var m := meta as Dictionary
		if bool(m["skip"]):
			continue

		var world_pos: Vector3 = grid.to_global(grid.map_to_local(cell))
		if radius > 0.0 and world_pos.distance_squared_to(ep) > radius_sq:
			continue

		var col := Vector2i(cell.x, cell.z)
		var min_y: int = int(col_min_y.get(col, cell.y))
		if cell.y < min_y:
			min_y = cell.y
			col_min_y[col] = min_y
		var h: float = maxf(0.0, float(cell.y - min_y))

		_candidates[cell] = {
			"damage": 0.0,
			"yield": float(m["yield"]),
			"amp": 1.0 + height_k * h,
			"tier": String(m["tier"]),
			"pos": world_pos,
		}
		_candidate_keys.append(cell)


func _passes_block_filters(item_name: String) -> bool:
	if _profile == null:
		return true
	if _profile.filter_bedrock and BLOCK_MATERIALS.is_anchored(item_name):
		return false
	if _profile.filter_natural_ground:
		var lower := item_name.to_lower()
		for tok: String in NATURAL_GROUND_TOKENS:
			if lower.contains(tok):
				return false
	if _profile.filter_low_reach:
		var reach := BLOCK_MATERIALS.stability_reach_for_item(item_name)
		if reach < _profile.min_stability_reach:
			return false
	return true


func _step_structural_damage(dt: float) -> void:
	if _candidate_keys.is_empty() or _current_pga_g <= 0.05:
		return
	var grid := _get_grid()
	if grid == null:
		return

	var start_usec := Time.get_ticks_usec()
	var tier1_failed: Array[Vector3i] = []
	var tier2_failed: Array[Vector3i] = []
	var failed_positions: Array[Vector3] = []
	var crack_positions: Array[Vector3] = []
	var mult: float = float(_profile.get("damage_multiplier"))
	var max_fail: int = mini(MAX_FAILURES_PER_TICK, maxi(1, int(_profile.get("max_failures_per_tick"))))
	var bypass_yield: bool = bool(_profile.get("bypass_yield_threshold"))
	var crack_dust: bool = bool(_profile.get("crack_dust_enabled"))

	var total_keys := _candidate_keys.size()
	var to_eval := mini(total_keys, MAX_DAMAGE_EVAL_PER_TICK)
	var eval_scale := float(total_keys) / float(maxi(1, to_eval))

	for _n in to_eval:
		if _candidate_keys.is_empty():
			break
		if (_n & 63) == 0 and (Time.get_ticks_usec() - start_usec) >= 3500:
			break
		if _damage_cursor >= _candidate_keys.size():
			_damage_cursor = 0
		var cell: Vector3i = _candidate_keys[_damage_cursor]
		if not _candidates.has(cell):
			_candidate_keys.remove_at(_damage_cursor)
			continue
		var data: Dictionary = _candidates[cell]
		var world_pos: Vector3 = data["pos"]
		var local_pga: float = get_intensity_at(world_pos) * float(data["amp"])
		var yield_g: float = 0.0 if bypass_yield else float(data["yield"])
		if local_pga <= yield_g:
			_damage_cursor += 1
			continue
		var delta_dmg: float = (local_pga - yield_g) * 1.45 * mult * dt * eval_scale
		var prev_dmg: float = float(data["damage"])
		var new_dmg: float = prev_dmg + delta_dmg
		data["damage"] = new_dmg
		if crack_dust and prev_dmg < 0.5 and new_dmg >= 0.5 and crack_positions.size() < 4:
			crack_positions.append(world_pos)
		if new_dmg >= 1.0 and (tier1_failed.size() + tier2_failed.size()) < max_fail:
			var is_t1 := String(data["tier"]) == "tier1_nonstructural"
			if is_t1:
				tier1_failed.append(cell)
			else:
				tier2_failed.append(cell)
			failed_positions.append(world_pos)
			_candidates.erase(cell)
			_candidate_keys.remove_at(_damage_cursor)
		else:
			_damage_cursor += 1

	if not tier1_failed.is_empty():
		_total_tier1_failed += tier1_failed.size()
		_total_failed_cells += tier1_failed.size()
		grid.remove_blocks(tier1_failed)
		structural_failure_triggered.emit(tier1_failed, "tier1_nonstructural")

	if not tier2_failed.is_empty():
		_total_tier2_failed += tier2_failed.size()
		_total_failed_cells += tier2_failed.size()
		grid.remove_blocks(tier2_failed)
		structural_failure_triggered.emit(tier2_failed, "tier2_structural")

	var dust_list := failed_positions
	if dust_list.is_empty():
		dust_list = crack_positions
	if not dust_list.is_empty():
		var hazard_world := get_tree().get_first_node_in_group("hazard_world") if is_inside_tree() else null
		if hazard_world != null and hazard_world.has_method("add_dust"):
			var dust_count := mini(dust_list.size(), 6)
			for i in dust_count:
				hazard_world.call("add_dust", dust_list[i], 0.85, 2.5)


func _step_sublevel_damage(dt: float) -> void:
	if SubLevel.live_count <= 0 or _current_pga_g <= 0.14 or not is_inside_tree():
		return
	var tree := get_tree()
	if tree == null:
		return
	var mult: float = float(_profile.get("damage_multiplier")) * float(_profile.get("sublevel_damage_rate"))
	var bypass_yield: bool = bool(_profile.get("bypass_yield_threshold"))
	var max_fail: int = maxi(1, int(_profile.get("max_failures_per_tick")))
	var failed_total := 0
	for node in tree.get_nodes_in_group("sublevels"):
		if failed_total >= max_fail:
			break
		if not is_instance_valid(node) or not (node is SubLevel):
			continue
		var sl := node as SubLevel
		if sl.cells.is_empty() or sl.nav_baked:
			continue
		var pga := get_intensity_at(sl.global_position)
		var eff_threshold := 0.0 if bypass_yield else 0.22
		if pga <= eff_threshold:
			continue
		var chance := clampf((pga - eff_threshold) * 0.65 * mult * dt, 0.0, 0.65)
		if chance <= 0.0 or _rng.randf() >= chance:
			continue
		var cell_keys := sl.cells.keys()
		if cell_keys.is_empty():
			continue
		var pick_cell: Vector3i = cell_keys[_rng.randi() % cell_keys.size()] as Vector3i
		var world_pos: Vector3 = sl.cell_center_world(pick_cell)
		if sl.remove_cell(pick_cell):
			failed_total += 1
			_total_tier2_failed += 1
			_total_failed_cells += 1
			if sl.stability_enabled:
				sl.apply_stability_now()
			var hw := tree.get_first_node_in_group("hazard_world")
			if hw != null and hw.has_method("add_dust"):
				hw.call("add_dust", world_pos, 0.8, 2.2)


func _step_secondary_hazards() -> void:
	if _current_pga_g < 0.28 or not is_inside_tree():
		return
	var tree := get_tree()
	if tree == null:
		return

	var sec_chance: float = clampf(float(_profile.get("secondary_hazard_chance")), 0.0, 1.0)
	for node in tree.get_nodes_in_group("device"):
		if not is_instance_valid(node) or not (node is Node3D):
			continue
		var id := node.get_instance_id()
		if _secondary_checked_nodes.has(id):
			continue
		var n3d := node as Node3D
		var pga := get_intensity_at(n3d.global_position)
		if pga < 0.25:
			continue
		var name_lower := node.name.to_lower()
		var path_lower := node.scene_file_path.to_lower()
		if path_lower.contains("device_outlet") or name_lower.contains("outlet"):
			_secondary_checked_nodes[id] = true
			if _rng.randf() < sec_chance:
				var world_fire := tree.get_first_node_in_group("world_fire")
				if world_fire != null and world_fire.has_method("ignite_at_world"):
					world_fire.call("ignite_at_world", n3d.global_position)
					_secondary_events += 1
		elif path_lower.contains("device_tnt") or name_lower.contains("tnt"):
			_secondary_checked_nodes[id] = true
			if pga >= 0.35 and _rng.randf() < sec_chance:
				var exp_comp := ComponentLookup.find_explosive(node)
				if exp_comp != null:
					exp_comp.arm()
					_secondary_events += 1
		elif node.has_meta("seismic_gas_rupture") and pga >= 0.28:
			_secondary_checked_nodes[id] = true
			var hw := tree.get_first_node_in_group("hazard_world")
			if hw != null and hw.has_method("add_gas"):
				hw.call("add_gas", n3d.global_position, 1.4, 2.5)
				_secondary_events += 1


func _nudge_sublevels(_delta: float) -> void:
	if SubLevel.live_count <= 0 or _ground_accel.length_squared() < 0.05:
		return
	var tree := get_tree()
	if tree == null:
		return
	var shake_mult: float = maxf(0.0, float(_profile.get("sublevel_shake_multiplier"))) if _profile != null else 2.5
	if shake_mult <= 0.001:
		return
	for node in tree.get_nodes_in_group("sublevels"):
		if node is RigidBody3D:
			var rb := node as RigidBody3D
			if not rb.freeze:
				rb.sleeping = false
				var local_scale := clampf(get_intensity_at(rb.global_position) / maxf(_current_pga_g, 0.01), 0.0, 1.0)
				var force_vec := Vector3(
					_ground_accel.x * shake_mult,
					maxf(0.0, _ground_accel.y) * shake_mult * 0.65,
					_ground_accel.z * shake_mult
				) * rb.mass * local_scale
				rb.apply_central_force(force_vec)
				# Rocking torque so tall unanchored structures visibly sway/tip.
				var torque := Vector3(-_ground_accel.z, 0.0, _ground_accel.x) * rb.mass * shake_mult * 0.35 * local_scale
				rb.apply_torque(torque)


func _restore_collapse_settings() -> void:
	if not _overrode_collapse:
		return
	_overrode_collapse = false
	var grid := _get_grid()
	if grid != null:
		grid.set("collapse_enabled", _saved_collapse_enabled)
		grid.set("collapse_style", _saved_collapse_style)


func _set_phase(new_phase: String) -> void:
	if _phase == new_phase:
		return
	_phase = new_phase
	quake_phase_changed.emit(new_phase)


func _get_grid() -> NavGridMap:
	if not is_inside_tree():
		return null
	var tree := get_tree()
	if tree == null:
		return null
	return tree.get_first_node_in_group("grid_map") as NavGridMap


func _ensure_rumble_audio() -> void:
	if DisplayServer.get_name() == "headless":
		return
	if _rumble_player == null:
		_rumble_player = AudioStreamPlayer.new()
		_rumble_stream = _build_rumble_stream()
		_rumble_player.stream = _rumble_stream
		_rumble_player.volume_db = -24.0
		add_child(_rumble_player)
	if not _rumble_player.playing:
		_rumble_player.play()


func _update_rumble_audio() -> void:
	if _rumble_player == null or not is_instance_valid(_rumble_player):
		return
	var norm := clampf(_current_pga_g / 0.6, 0.0, 1.0)
	_rumble_player.volume_db = lerpf(-32.0, -3.0, norm)
	_rumble_player.pitch_scale = lerpf(0.7, 1.25, norm)


func _build_rumble_stream() -> AudioStreamWAV:
	var sample_rate := 16000
	var count := sample_rate # 1 second loop
	var data := PackedByteArray()
	data.resize(count * 2)
	var rng := RandomNumberGenerator.new()
	rng.seed = 1906
	var lp := 0.0
	var phase := 0.0
	for i in count:
		var t := float(i) / float(sample_rate)
		phase += TAU * 36.0 / float(sample_rate)
		var white := rng.randf_range(-1.0, 1.0)
		lp = lp + 0.035 * (white - lp)
		var sample := clampf((sin(phase) * 0.45 + lp * 2.2) * 0.65, -1.0, 1.0)
		var pcm := int(round(sample * 32767.0))
		data[i * 2] = pcm & 0xFF
		data[i * 2 + 1] = (pcm >> 8) & 0xFF
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = sample_rate
	wav.stereo = false
	wav.loop_mode = AudioStreamWAV.LOOP_FORWARD
	wav.loop_begin = 0
	wav.loop_end = count
	wav.data = data
	return wav

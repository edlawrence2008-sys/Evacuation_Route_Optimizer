class_name HazardWorld
extends Node

## Cheap block-based gas and smoke cellular automata.
##
## Buoyancy is signed and per-field, because "does it rise?" is a property of the
## substance, not of a generic hazard:
##   - LPG / propane / butane is 1.5-2x denser than air and sinks (`-0.55`).
##   - Natural gas / methane is ~0.55x air density and rises (`+0.45`).
##   - Hot smoke rises (`+0.55`); cold smoke or heavy vapour can be configured to
##     sink with a negative value.
## Experiments can change either value at runtime with `set_gas_buoyancy()` /
## `set_smoke_buoyancy()`. Both fields use sparse 1 m cells, a low update rate, a
## cell cap, and a MultiMesh of translucent cubes so they are actually visible.
## Water is only read through WaterWorld.sample_water() for the shared
## sample_hazard() contract.

signal hazard_changed(version: int)

const DEFAULT_CELL := 1.0
const DEFAULT_STEP := 0.2
const DEFAULT_MAX_CELLS := 1024
const DEFAULT_MAX_VISUAL := 768
const FIRE_BUCKET_SIZE := 4.0
const DIFFUSION_VERSION_INTERVAL := 2.0
## Propane/butane vapour and hot smoke, relative to air.
const LPG_BUOYANCY := -0.55
const METHANE_BUOYANCY := 0.45
const HOT_SMOKE_BUOYANCY := 0.55
const HAZARD_THRESHOLD := 0.02
const NAV_WATER_MIN_DEPTH := 0.45
const NAV_SMOKE_WEIGHT := 0.7
const NAV_GAS_WEIGHT := 1.0
const NAV_HEAT_WEIGHT := 1.0
const NAV_WATER_WEIGHT := 0.85
const NAV_RUBBLE_WEIGHT := 1.0
const IGNITION_GAS_THRESHOLD := 0.25
const IGNITION_BLAST_RADIUS := 4.0
const IGNITION_TERRAIN_RADIUS := 1.2
const IGNITION_DAMAGE := 95.0

@export var gas_cell_size: float = DEFAULT_CELL
@export var field_step_interval: float = DEFAULT_STEP
@export_range(0.01, 0.45, 0.01) var gas_diffusion: float = 0.16
## Signed: negative sinks (LPG), positive rises (methane/hydrogen).
@export_range(-1.0, 1.0, 0.01) var gas_buoyancy: float = LPG_BUOYANCY
@export_range(0.0, 0.2, 0.005) var gas_decay: float = 0.02
@export_range(0.01, 0.45, 0.01) var smoke_diffusion: float = 0.12
## Signed: positive rises (hot smoke), negative sinks (cold smoke).
@export_range(-1.0, 1.0, 0.01) var smoke_buoyancy: float = HOT_SMOKE_BUOYANCY
@export_range(0.0, 0.2, 0.005) var smoke_decay: float = 0.035
@export var max_active_cells: int = DEFAULT_MAX_CELLS
@export var max_visual_cells: int = DEFAULT_MAX_VISUAL
@export var visual_interval: float = 0.2
## Automatically pushes the nav hazard map to NavGridMap whenever hazards change,
## keeping baseline (non-optimizer) and optimizer runs fairly informed.
@export var auto_sync_nav_grid: bool = true
## Enables vapor-cloud ignition when flammable gas contacts burning fire.
@export var gas_ignition_enabled: bool = true

var _gas: Dictionary = {}
var _smoke: Dictionary = {}
var _field_accum: float = 0.0
var _visual_accum: float = 0.0
var _gas_multimesh: MultiMesh = null
var _smoke_multimesh: MultiMesh = null
var _gas_instance: MultiMeshInstance3D = null
var _smoke_instance: MultiMeshInstance3D = null
var _grid: NavGridMap = null
## gas-cell -> bool, rebuilt every field step so wall lookups stay cheap.
var _air_cache: Dictionary = {}
var _hazard_version: int = 0
var _last_fire_signature: String = ""
var _diffusion_version_accum: float = 0.0

## Cached fire sources & spatial hash so per-agent sample_heat() is O(1).
var _fire_sources_cache: Array[Dictionary] = []
var _fire_spatial_hash: Dictionary = {}
var _fire_cache_dirty: bool = true
var _fire_cache_frame: int = -1

## Single-frame breakdown cache so get_nav_hazard_map + get_hazard_entries
## don't recompute the entire grid twice in a row.
var _breakdown_cache: Dictionary = {}
var _breakdown_cache_grid_id: int = 0
var _breakdown_cache_version: int = -1
var _breakdown_cache_frame: int = -1


func _ready() -> void:
	add_to_group("hazard_world")
	_create_visuals()
	_resolve_grid()


func _resolve_grid() -> void:
	var tree := get_tree()
	if tree == null:
		return
	var found := tree.get_first_node_in_group("grid_map") as NavGridMap
	if found == _grid:
		return
	_grid = found
	_air_cache.clear()
	if _grid != null and is_instance_valid(_grid):
		if _grid.has_signal("blocks_placed") and not _grid.is_connected("blocks_placed", _on_grid_blocks_changed):
			_grid.connect("blocks_placed", _on_grid_blocks_changed)
		if _grid.has_signal("blocks_removed") and not _grid.is_connected("blocks_removed", _on_grid_blocks_changed):
			_grid.connect("blocks_removed", _on_grid_blocks_changed)


func _on_grid_blocks_changed(cells: Array[Vector3i], _item: int = 0) -> void:
	if _air_cache.is_empty():
		return
	if is_equal_approx(gas_cell_size, 1.0):
		for cell: Vector3i in cells:
			_air_cache.erase(cell)
	else:
		_air_cache.clear()


func get_hazard_version() -> int:
	return _hazard_version


func _bump_hazard_version() -> void:
	_hazard_version += 1
	_sync_nav_grid()
	hazard_changed.emit(_hazard_version)


func _sync_nav_grid() -> void:
	if not auto_sync_nav_grid:
		return
	if _grid == null or not is_instance_valid(_grid):
		_resolve_grid()
	if _grid == null or not is_instance_valid(_grid):
		return
	if _grid.has_method("set_hazard_cells"):
		_grid.set_hazard_cells(get_nav_hazard_map(_grid))


func reset_for_run(_seed_value: int = -1) -> void:
	_gas.clear()
	_smoke.clear()
	_air_cache.clear()
	_field_accum = 0.0
	_visual_accum = 0.0
	_diffusion_version_accum = 0.0
	_last_fire_signature = ""
	_fire_cache_dirty = true
	_fire_cache_frame = -1
	_fire_sources_cache.clear()
	_fire_spatial_hash.clear()
	_breakdown_cache.clear()
	_breakdown_cache_version = -1
	_hazard_version = 0
	if _grid != null and is_instance_valid(_grid) and _grid.has_method("clear_hazard_cells"):
		_grid.clear_hazard_cells()
	_refresh_visuals()


func _physics_process(delta: float) -> void:
	_field_accum += delta
	while _field_accum >= field_step_interval:
		_field_accum -= field_step_interval
		var had_fields := not _gas.is_empty() or not _smoke.is_empty()
		_inject_fire_smoke()
		_step_gas(field_step_interval)
		_step_smoke(field_step_interval)
		if gas_ignition_enabled and not _gas.is_empty():
			_check_gas_ignition()
		var has_fields := not _gas.is_empty() or not _smoke.is_empty()
		var fire_sig := _fire_signature()
		_diffusion_version_accum += field_step_interval
		if (
			had_fields != has_fields
			or fire_sig != _last_fire_signature
			or (has_fields and _diffusion_version_accum >= DIFFUSION_VERSION_INTERVAL)
		):
			_last_fire_signature = fire_sig
			_diffusion_version_accum = 0.0
			_bump_hazard_version()


func _process(delta: float) -> void:
	_visual_accum += delta
	if _visual_accum >= visual_interval:
		_visual_accum = 0.0
		_refresh_visuals()


## Adds gas around a world position. With the default LPG buoyancy it sinks and
## pools; switch to `METHANE_BUOYANCY` for a rising fuel gas.
func add_gas(world_pos: Vector3, amount: float, radius: float = 2.0) -> void:
	if _add_field(_gas, world_pos, amount, radius):
		_trim_cells(_gas)
		_bump_hazard_version()


## Adds smoke around a world position. Hot smoke rises by default.
func add_smoke(world_pos: Vector3, amount: float, radius: float = 2.0) -> void:
	if _add_field(_smoke, world_pos, amount, radius):
		_trim_cells(_smoke)
		_bump_hazard_version()


## Adds structural-collapse or explosion dust (routed into the smoke visibility
## channel so agents slow down and lose exit visibility without toxic gas damage).
func add_dust(world_pos: Vector3, amount: float = 0.85, radius: float = 2.5) -> void:
	add_smoke(world_pos, amount, radius)


## Checks whether burning fire sources overlap flammable gas above the ignition
## threshold; consumes nearby gas and triggers a vapor-cloud blast.
func _check_gas_ignition() -> void:
	_ensure_fire_cache()
	if _fire_sources_cache.is_empty():
		return
	var ignition_pos := Vector3.ZERO
	var ignited := false
	for source: Dictionary in _fire_sources_cache:
		var pos: Vector3 = source["position"]
		var gas_here := maxf(sample_gas(pos), sample_gas(pos + Vector3.UP * 0.5))
		if gas_here >= IGNITION_GAS_THRESHOLD:
			ignition_pos = pos
			ignited = true
			break
	if not ignited:
		return

	# Consume gas cells within blast radius to prevent infinite chain loops.
	var r_sq := IGNITION_BLAST_RADIUS * IGNITION_BLAST_RADIUS
	var size := maxf(gas_cell_size, 0.01)
	for cell_key: Variant in _gas.keys():
		var c := cell_key as Vector3i
		var c_pos := (Vector3(c) + Vector3.ONE * 0.5) * size
		if c_pos.distance_squared_to(ignition_pos) <= r_sq:
			_gas.erase(c)

	if is_inside_tree() and get_tree().current_scene != null:
		var fx_script := load("res://scripts/components/actions/explosion_effect.gd")
		if fx_script != null:
			var fx := Node3D.new()
			fx.set_script(fx_script)
			fx.set("blast_radius", IGNITION_BLAST_RADIUS)
			get_tree().current_scene.add_child(fx)
			fx.global_position = ignition_pos

	Explosion.explode(
		self,
		ignition_pos,
		IGNITION_BLAST_RADIUS,
		IGNITION_DAMAGE,
		IGNITION_TERRAIN_RADIUS,
		"explosion"
	)
	_bump_hazard_version()


## Batched smoke injection so multiple fire cells only trim and emit once.
func add_smoke_batch(
	positions: Array,
	amount: float,
	radius: float = 2.0
) -> void:
	var added := false
	for pos_value: Variant in positions:
		if pos_value is Vector3:
			if _add_field(_smoke, pos_value as Vector3, amount, radius):
				added = true
	if added:
		_trim_cells(_smoke)
		_bump_hazard_version()


func mark_fire_dirty() -> void:
	_fire_cache_dirty = true


## Experiment-facing buoyancy controls. Negative sinks, positive rises, zero is
## neutral diffusion. Values are clamped to [-1, 1].
func set_gas_buoyancy(value: float) -> void:
	gas_buoyancy = clampf(value, -1.0, 1.0)


func set_smoke_buoyancy(value: float) -> void:
	smoke_buoyancy = clampf(value, -1.0, 1.0)


func get_buoyancy() -> Dictionary:
	return {"gas": gas_buoyancy, "smoke": smoke_buoyancy}


func sample_gas(world_pos: Vector3) -> float:
	if _gas.is_empty():
		return 0.0
	var cell := _cell_for(world_pos)
	if not is_air_cell(cell):
		return 0.0
	return float(_gas.get(cell, 0.0))


func sample_smoke(world_pos: Vector3) -> float:
	if _smoke.is_empty():
		return 0.0
	var cell := _cell_for(world_pos)
	if not is_air_cell(cell):
		return 0.0
	return float(_smoke.get(cell, 0.0))


## True when this hazard cell is not inside a solid world block or live SubLevel.
## Hazard fields only occupy air and never diffuse into geometry.
func is_air_cell(cell: Vector3i) -> bool:
	if _grid == null or not is_instance_valid(_grid):
		_resolve_grid()
	if _grid == null:
		return true
	var center := (
		(Vector3(cell) + Vector3.ONE * 0.5) * maxf(gas_cell_size, 0.01)
	)
	var static_air: bool
	var cached: Variant = _air_cache.get(cell, null)
	if cached != null:
		static_air = bool(cached)
	else:
		var grid_cell: Vector3i = _grid.world_to_cell(center)
		static_air = not _grid.has_block(grid_cell)
		_air_cache[cell] = static_air
	if not static_air:
		return false
	if SubLevel.live_count > 0 and is_inside_tree():
		if VoxelCellHost.is_world_point_in_sublevel(get_tree(), center):
			return false
	return true


func is_air_at(world_pos: Vector3) -> bool:
	return is_air_cell(_cell_for(world_pos))


## Experiment-facing copies of the sparse fields (cell -> amount).
func get_gas_cells() -> Dictionary:
	return _gas.duplicate()


func get_smoke_cells() -> Dictionary:
	return _smoke.duplicate()


func sample_water(world_pos: Vector3) -> Dictionary:
	var water_world := get_tree().get_first_node_in_group("water_world")
	if water_world == null or not water_world.has_method("sample_water"):
		return {}
	var result: Variant = water_world.call("sample_water", world_pos)
	return result if result is Dictionary else {}


func sample_heat(world_pos: Vector3) -> float:
	_ensure_fire_cache()
	if _fire_sources_cache.is_empty():
		return 0.0
	var bucket := Vector3i(
		floori(world_pos.x / FIRE_BUCKET_SIZE),
		floori(world_pos.y / FIRE_BUCKET_SIZE),
		floori(world_pos.z / FIRE_BUCKET_SIZE)
	)
	var list: Variant = _fire_spatial_hash.get(bucket, null)
	if list == null:
		return 0.0
	var heat := 0.0
	for source: Dictionary in (list as Array):
		var pos: Vector3 = source["position"]
		var radius: float = float(source["radius"])
		var dist_sq := pos.distance_squared_to(world_pos)
		if dist_sq > radius * radius:
			continue
		var distance := sqrt(dist_sq)
		heat = maxf(heat, clampf(1.0 - distance / radius, 0.0, 1.0))
	return heat


## Unified agent sensor entry point.
func sample_hazard(world_pos: Vector3) -> Dictionary:
	var water: Dictionary = {}
	var water_world := get_tree().get_first_node_in_group("water_world")
	if water_world != null and water_world.has_method("sample_water"):
		var result: Variant = water_world.call("sample_water", world_pos)
		if result is Dictionary:
			water = result
	var heat := sample_heat(world_pos)
	var low := world_pos - Vector3.UP * 0.8
	var gas := maxf(sample_gas(world_pos), sample_gas(low))
	var smoke := maxf(sample_smoke(world_pos), sample_smoke(low))
	return {
		"water": water,
		"gas": gas,
		"heat": heat,
		"smoke": smoke,
	}


## Sparse navigation-cell hazard severity in (0, 1] combining gas, smoke,
## fire heat (`fire`, `world_fire`, `sublevels`), and deep water.
## Returns {} immediately when no hazards are present.
func get_nav_hazard_map(grid: NavGridMap) -> Dictionary:
	var breakdown := _collect_hazard_breakdown(grid)
	if breakdown.is_empty():
		return {}
	var result: Dictionary = {}
	for cell: Vector3i in breakdown.keys():
		var entry: Dictionary = breakdown[cell]
		result[cell] = float(entry.get("level", 0.0))
	return result


## Detailed per-cell hazard entries for snapshot/recording inspection.
func get_hazard_entries(grid: NavGridMap) -> Array[Dictionary]:
	var breakdown := _collect_hazard_breakdown(grid)
	var entries: Array[Dictionary] = []
	for cell: Vector3i in breakdown.keys():
		entries.append(breakdown[cell])
	return entries


func clear_gas() -> void:
	var had := not _gas.is_empty()
	_gas.clear()
	_refresh_visuals()
	if had:
		_bump_hazard_version()


func clear_smoke() -> void:
	var had := not _smoke.is_empty()
	_smoke.clear()
	_refresh_visuals()
	if had:
		_bump_hazard_version()


func clear_all() -> void:
	var had := not _gas.is_empty() or not _smoke.is_empty()
	_gas.clear()
	_smoke.clear()
	_breakdown_cache.clear()
	_refresh_visuals()
	if had or auto_sync_nav_grid:
		_bump_hazard_version()


func get_stats() -> Dictionary:
	return {"gas_cells": _gas.size(), "smoke_cells": _smoke.size()}


func get_peak_nav_hazard_level() -> float:
	if _grid == null or not is_instance_valid(_grid):
		_resolve_grid()
	if _grid == null or not is_instance_valid(_grid):
		return 0.0
	var breakdown := _collect_hazard_breakdown(_grid)
	var peak := 0.0
	for cell_key: Variant in breakdown.keys():
		var entry: Dictionary = breakdown[cell_key]
		peak = maxf(peak, float(entry.get("level", 0.0)))
	return peak


func get_active_nav_hazard_count() -> int:
	if _grid == null or not is_instance_valid(_grid):
		_resolve_grid()
	if _grid == null or not is_instance_valid(_grid):
		return 0
	return _collect_hazard_breakdown(_grid).size()


# ---------------------------------------------------------------------------
# Fields
# ---------------------------------------------------------------------------

func _collect_fire_sources() -> Array[Dictionary]:
	var sources: Array[Dictionary] = []
	var tree := get_tree()
	if tree == null:
		return sources

	for node in tree.get_nodes_in_group("fire"):
		if not is_instance_valid(node):
			continue
		var burning_value: Variant = node.get("burning")
		if burning_value == null or not bool(burning_value):
			continue
		var owner_node := node.get_parent()
		if not (owner_node is Node3D):
			continue
		var radius_value: Variant = node.get("damage_radius")
		var radius := maxf(float(radius_value) if radius_value != null else 2.5, 0.5)
		sources.append({
			"position": (owner_node as Node3D).global_position,
			"radius": radius,
		})

	for node in tree.get_nodes_in_group("voxel_fire"):
		if not is_instance_valid(node) or not node.has_method("get_burning_world_positions"):
			continue
		var radius := 2.0
		if node.has_method("get_damage_radius"):
			radius = maxf(float(node.call("get_damage_radius")), 0.5)
		var positions: Variant = node.call("get_burning_world_positions")
		if positions is Array:
			for pos: Variant in positions:
				if pos is Vector3:
					sources.append({"position": pos, "radius": radius})

	return sources


func _ensure_fire_cache() -> void:
	var frame := Engine.get_physics_frames()
	if not _fire_cache_dirty and _fire_cache_frame == frame:
		return
	_fire_cache_dirty = false
	_fire_cache_frame = frame
	_fire_sources_cache = _collect_fire_sources()
	_fire_spatial_hash.clear()
	for source: Dictionary in _fire_sources_cache:
		var pos: Vector3 = source["position"]
		var r := Vector3.ONE * float(source["radius"])
		var min_b := Vector3i(
			floori((pos.x - r.x) / FIRE_BUCKET_SIZE),
			floori((pos.y - r.y) / FIRE_BUCKET_SIZE),
			floori((pos.z - r.z) / FIRE_BUCKET_SIZE)
		)
		var max_b := Vector3i(
			floori((pos.x + r.x) / FIRE_BUCKET_SIZE),
			floori((pos.y + r.y) / FIRE_BUCKET_SIZE),
			floori((pos.z + r.z) / FIRE_BUCKET_SIZE)
		)
		for bz in range(min_b.z, max_b.z + 1):
			for by in range(min_b.y, max_b.y + 1):
				for bx in range(min_b.x, max_b.x + 1):
					var key := Vector3i(bx, by, bz)
					var bucket: Array = _fire_spatial_hash.get(key, [])
					bucket.append(source)
					_fire_spatial_hash[key] = bucket


func _fire_signature() -> String:
	_ensure_fire_cache()
	if _fire_sources_cache.is_empty():
		return ""
	var count := _fire_sources_cache.size()
	var first: Vector3 = _fire_sources_cache[0]["position"]
	var last: Vector3 = _fire_sources_cache[count - 1]["position"]
	return "%d|%d,%d,%d|%d,%d,%d" % [
		count,
		roundi(first.x), roundi(first.y), roundi(first.z),
		roundi(last.x), roundi(last.y), roundi(last.z),
	]


func _collect_hazard_breakdown(grid: NavGridMap) -> Dictionary:
	if grid == null or not is_instance_valid(grid):
		return {}

	var grid_id := grid.get_instance_id()
	var frame := Engine.get_physics_frames()
	if (
		_breakdown_cache_grid_id == grid_id
		and _breakdown_cache_version == _hazard_version
		and _breakdown_cache_frame == frame
	):
		return _breakdown_cache

	_ensure_fire_cache()
	var fire_sources := _fire_sources_cache
	var water_cells: Array[Dictionary] = []
	var tree := get_tree()
	if tree != null:
		var water_world := tree.get_first_node_in_group("water_world")
		if water_world != null and water_world.has_method("get_wet_hazard_cells"):
			var wet: Variant = water_world.call("get_wet_hazard_cells", NAV_WATER_MIN_DEPTH)
			if wet is Array:
				for item: Variant in wet:
					if item is Dictionary:
						water_cells.append(item)

	var rubble_cells: Dictionary = {}
	if grid.has_method("get_rubble_blocked_cells"):
		var raw_rubble: Variant = grid.call("get_rubble_blocked_cells")
		if raw_rubble is Dictionary:
			rubble_cells = raw_rubble

	if _gas.is_empty() and _smoke.is_empty() and fire_sources.is_empty() and water_cells.is_empty() and rubble_cells.is_empty():
		return {}

	var breakdown: Dictionary = {}
	var cell_size := maxf(gas_cell_size, 0.01)

	for cell_key: Variant in _gas.keys():
		var amount := float(_gas[cell_key])
		if amount <= HAZARD_THRESHOLD:
			continue
		var cell := cell_key as Vector3i
		if not is_air_cell(cell):
			continue
		var world_pos := (Vector3(cell) + Vector3.ONE * 0.5) * cell_size
		var nav_cell := grid.resolve_nav_cell(world_pos)
		if nav_cell == grid.NO_CELL:
			continue
		_accumulate_nav_hazard(breakdown, nav_cell, "gas", clampf(amount, 0.0, 1.0))

	for cell_key: Variant in _smoke.keys():
		var amount := float(_smoke[cell_key])
		if amount <= HAZARD_THRESHOLD:
			continue
		var cell := cell_key as Vector3i
		if not is_air_cell(cell):
			continue
		var world_pos := (Vector3(cell) + Vector3.ONE * 0.5) * cell_size
		var nav_cell := grid.resolve_nav_cell(world_pos)
		if nav_cell == grid.NO_CELL:
			continue
		_accumulate_nav_hazard(breakdown, nav_cell, "smoke", clampf(amount, 0.0, 1.0))

	var nav_step := maxf(grid.cell_size.x, 0.5)
	var nav_y := maxf(grid.cell_size.y, 0.5)
	for source: Dictionary in fire_sources:
		var pos: Vector3 = source["position"]
		var radius: float = float(source["radius"])
		var r_cells := maxi(1, int(ceil(radius / nav_step)))
		for dz in range(-r_cells, r_cells + 1):
			for dx in range(-r_cells, r_cells + 1):
				for dy in [-1, 0, 1]:
					var probe := pos + Vector3(float(dx) * nav_step, float(dy) * nav_y, float(dz) * nav_step)
					var nav_cell := grid.resolve_nav_cell(probe)
					if nav_cell == grid.NO_CELL:
						continue
					var nav_world := grid.to_global(grid.map_to_local(nav_cell))
					var dist := pos.distance_to(nav_world)
					if dist > radius:
						continue
					var heat := clampf(1.0 - dist / radius, 0.0, 1.0)
					if heat > HAZARD_THRESHOLD:
						_accumulate_nav_hazard(breakdown, nav_cell, "heat", heat)

	for wet: Dictionary in water_cells:
		var pos: Vector3 = wet.get("position", Vector3.ZERO)
		var depth := float(wet.get("depth", 0.0))
		var w_size := maxf(float(wet.get("cell_size", nav_step)), nav_step)
		var level := clampf(depth / 1.5, 0.0, 1.0)
		if level <= HAZARD_THRESHOLD:
			continue
		var half := w_size * 0.5
		var samples := maxi(1, int(ceil(w_size / nav_step)))
		for sz in range(samples):
			for sx in range(samples):
				var ox := -half + (float(sx) + 0.5) * (w_size / float(samples))
				var oz := -half + (float(sz) + 0.5) * (w_size / float(samples))
				var nav_cell := grid.resolve_nav_cell(pos + Vector3(ox, 0.0, oz))
				if nav_cell != grid.NO_CELL:
					_accumulate_nav_hazard(breakdown, nav_cell, "water", level)

	for rubble_key: Variant in rubble_cells.keys():
		if rubble_key is Vector3i:
			_accumulate_nav_hazard(breakdown, rubble_key as Vector3i, "rubble", 1.0)

	for cell: Vector3i in breakdown.keys():
		var entry: Dictionary = breakdown[cell]
		var combined := maxf(
			maxf(float(entry["heat"]) * NAV_HEAT_WEIGHT, float(entry["gas"]) * NAV_GAS_WEIGHT),
			maxf(
				maxf(float(entry["smoke"]) * NAV_SMOKE_WEIGHT, float(entry["water"]) * NAV_WATER_WEIGHT),
				float(entry.get("rubble", 0.0)) * NAV_RUBBLE_WEIGHT
			)
		)
		combined = clampf(combined, 0.0, 1.0)
		if combined <= HAZARD_THRESHOLD:
			breakdown.erase(cell)
		else:
			entry["level"] = combined

	_breakdown_cache = breakdown
	_breakdown_cache_grid_id = grid_id
	_breakdown_cache_version = _hazard_version
	_breakdown_cache_frame = frame
	return breakdown


func _accumulate_nav_hazard(
	breakdown: Dictionary,
	nav_cell: Vector3i,
	kind: String,
	value: float
) -> void:
	var entry: Dictionary = breakdown.get(nav_cell, {})
	if entry.is_empty():
		entry = {
			"cell": nav_cell,
			"level": 0.0,
			"heat": 0.0,
			"smoke": 0.0,
			"gas": 0.0,
			"water": 0.0,
			"rubble": 0.0,
		}
		breakdown[nav_cell] = entry
	entry[kind] = maxf(float(entry.get(kind, 0.0)), value)


func _add_field(field: Dictionary, world_pos: Vector3, amount: float, radius: float) -> bool:
	if amount <= 0.0:
		return false
	var added := false
	var cell := _cell_for(world_pos)
	var range_cells := maxi(1, int(ceil(radius / maxf(gas_cell_size, 0.01))))
	for dz in range(-range_cells, range_cells + 1):
		for dy in range(-range_cells, range_cells + 1):
			for dx in range(-range_cells, range_cells + 1):
				var offset := Vector3(float(dx), float(dy), float(dz)) * gas_cell_size
				var distance := offset.length()
				if distance > radius:
					continue
				var falloff := clampf(1.0 - distance / maxf(radius, 0.01), 0.0, 1.0)
				var key := cell + Vector3i(dx, dy, dz)
				if not is_air_cell(key):
					continue
				var inc := amount * falloff
				if inc > 0.0:
					field[key] = float(field.get(key, 0.0)) + inc
					added = true
	return added


func _step_gas(delta: float) -> void:
	if _gas.is_empty():
		return
	_gas = _step_field(_gas, delta, gas_diffusion, gas_buoyancy, gas_decay)
	_prune(_gas)


func _step_smoke(delta: float) -> void:
	if _smoke.is_empty():
		return
	_smoke = _step_field(_smoke, delta, smoke_diffusion, smoke_buoyancy, smoke_decay)
	_prune(_smoke)


## One sparse field step. Horizontal diffusion is always symmetric; the signed
## buoyancy decides whether the extra vertical share goes up or down. A floor or
## ceiling redirects that share sideways instead of letting it pass through.
func _step_field(
	field: Dictionary,
	delta: float,
	diffusion: float,
	buoyancy: float,
	decay: float
) -> Dictionary:
	var next: Dictionary = {}
	var side_dirs: Array[Vector3i] = [
		Vector3i.RIGHT,
		Vector3i.LEFT,
		Vector3i.FORWARD,
		Vector3i.BACK,
	]

	for key: Vector3i in field.keys():
		if not is_air_cell(key):
			continue

		var value := float(field[key])

		if value <= 0.00001:
			continue

		var spread := value * diffusion
		var decayed := value * maxf(0.0, 1.0 - decay * delta * 10.0)
		var share := spread * 0.15
		_add(next, key, decayed - spread)

		for dir: Vector3i in side_dirs:
			_add_air(next, key + dir, share)

		# A small neutral vertical component keeps trace amounts diffusing both
		# ways even when buoyancy is zero.
		_add_air(next, key + Vector3i.UP, share * 0.2)
		_add_air(next, key + Vector3i.DOWN, share * 0.2)

		var strength := absf(buoyancy)

		if strength <= 0.001:
			continue

		var vertical := spread * strength
		var target: Vector3i = (
			key + (Vector3i.UP if buoyancy > 0.0 else Vector3i.DOWN)
		)

		if is_air_cell(target):
			_add(next, target, vertical)
			continue

		# The vertical path is blocked. Pool along the surface instead of
		# teleporting through it.
		var side_share := vertical * 0.25

		for dir: Vector3i in side_dirs:
			_add_air(next, key + dir, side_share)

	return next


func _add_air(field: Dictionary, key: Vector3i, amount: float) -> void:
	if not is_air_cell(key):
		return
	_add(field, key, amount)


func _inject_fire_smoke() -> void:
	var positions: Array = []
	for node in get_tree().get_nodes_in_group("fire"):
		if not is_instance_valid(node):
			continue
		var burning_value: Variant = node.get("burning")
		if burning_value == null or not bool(burning_value):
			continue
		var owner_node := node.get_parent()
		if owner_node is Node3D:
			positions.append((owner_node as Node3D).global_position + Vector3.UP * 1.0)
	if not positions.is_empty():
		add_smoke_batch(positions, 0.35, 1.2)


func _add(field: Dictionary, key: Vector3i, amount: float) -> void:
	if absf(amount) <= 0.0000001:
		return
	field[key] = float(field.get(key, 0.0)) + amount


func _prune(field: Dictionary) -> void:
	for key: Vector3i in field.keys():
		if float(field[key]) <= 0.00001:
			field.erase(key)
	_trim_cells(field)


func _trim_cells(field: Dictionary) -> void:
	if field.size() <= max_active_cells:
		return
	var keys: Array = field.keys()
	keys.sort_custom(func(a: Vector3i, b: Vector3i) -> bool:
		return float(field[a]) > float(field[b])
	)
	while keys.size() > max_active_cells:
		field.erase(keys.pop_back())


func _cell_for(world_pos: Vector3) -> Vector3i:
	var size := maxf(gas_cell_size, 0.01)
	return Vector3i(
		floori(world_pos.x / size),
		floori(world_pos.y / size),
		floori(world_pos.z / size)
	)


# ---------------------------------------------------------------------------
# Block visuals
# ---------------------------------------------------------------------------

func _create_visuals() -> void:
	_gas_multimesh = _make_multimesh(Color(0.95, 0.78, 0.24, 0.28))
	_smoke_multimesh = _make_multimesh(Color(0.48, 0.48, 0.52, 0.24))
	_gas_instance = MultiMeshInstance3D.new()
	_gas_instance.name = "GasBlocks"
	_gas_instance.multimesh = _gas_multimesh
	_gas_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_gas_instance.physics_interpolation_mode = (
		Node.PHYSICS_INTERPOLATION_MODE_OFF
	)
	add_child(_gas_instance)
	_smoke_instance = MultiMeshInstance3D.new()
	_smoke_instance.name = "SmokeBlocks"
	_smoke_instance.multimesh = _smoke_multimesh
	_smoke_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_smoke_instance.physics_interpolation_mode = (
		Node.PHYSICS_INTERPOLATION_MODE_OFF
	)
	add_child(_smoke_instance)


func _make_multimesh(color: Color) -> MultiMesh:
	var box := BoxMesh.new()
	var size := maxf(gas_cell_size * 0.9, 0.05)
	box.size = Vector3(size, size, size)
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material.render_priority = RenderOrder.WORLD_TRANSPARENT
	material.vertex_color_use_as_albedo = true
	material.albedo_color = color
	box.material = material
	var multimesh := MultiMesh.new()
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	multimesh.use_colors = true
	multimesh.mesh = box
	multimesh.instance_count = max_visual_cells
	multimesh.visible_instance_count = 0
	return multimesh


func _refresh_visuals() -> void:
	_refresh_field_visual(
		_gas_instance,
		_gas_multimesh,
		_gas,
		Color(0.95, 0.78, 0.24, 0.28)
	)
	_refresh_field_visual(
		_smoke_instance,
		_smoke_multimesh,
		_smoke,
		Color(0.48, 0.48, 0.52, 0.24)
	)


func _refresh_field_visual(
	instance: MultiMeshInstance3D,
	multimesh: MultiMesh,
	field: Dictionary,
	base_color: Color
) -> void:
	if multimesh == null:
		return
	if field.is_empty():
		multimesh.visible_instance_count = 0
		if is_instance_valid(instance):
			instance.visible = false
		return
	var keys: Array = []
	for key: Vector3i in field.keys():
		if float(field[key]) > 0.02:
			keys.append(key)
	var cap := maxi(max_visual_cells, 0)
	if multimesh.instance_count < cap:
		multimesh.instance_count = cap
	var count := mini(keys.size(), cap)
	multimesh.visible_instance_count = count
	if count == 0:
		if is_instance_valid(instance):
			instance.visible = false
		return
	var minimum := Vector3.INF
	var maximum := -Vector3.INF
	for index in count:
		var key: Vector3i = keys[index]
		var value := clampf(float(field[key]), 0.0, 1.0)
		var center := (Vector3(key) + Vector3.ONE * 0.5) * gas_cell_size
		minimum = minimum.min(center)
		maximum = maximum.max(center)
		multimesh.set_instance_transform(
			index,
			Transform3D(Basis.IDENTITY, center)
		)
		var color := base_color
		color.a = clampf(base_color.a * (0.45 + value * 0.9), 0.03, 0.65)
		multimesh.set_instance_color(index, color)
	if is_instance_valid(instance):
		instance.visible = true
		var pad := Vector3.ONE * maxf(gas_cell_size, 1.0)
		instance.custom_aabb = AABB(
			minimum - pad,
			(maximum - minimum) + pad * 2.0
		)

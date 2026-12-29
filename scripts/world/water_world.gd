class_name WaterWorld
extends Node3D

## Discrete Event-Driven Voxel Water System (mc-fluid-physics inspired).
##
## Tier 1 (Ocean): Optional large-scale camera-following ocean plane at
## `ocean_level` with procedural pixel-snapped waves, depth bands, caustics,
## shore foam, and distance haze.
##
## Tier 2 (Voxel Flow): 1-byte-per-cell 16x16x16 chunked discrete fluid
## (levels 0..8 + falling/spring flags). Zero idle CPU cost for static lakes
## and worldgen water — only cells in the event-driven tick queue update.
## Source blocks fall under gravity and drain finite pools via a bounded
## FluidSourceFinder BFS, while bodies larger than `infinite_source_threshold`
## (or at/below `infinite_sea_level`) behave as infinite lakes/oceans.
## Flat source surfaces are greedy-meshed into large merged quads.
##
## Both tiers share `shaders/water_surface.gdshader` and a 96x96 local 2D
## wake/ripple buffer uploaded as `wake_texture` for GPU pixel-dithered wakes.

const SHADER_PATH := "res://shaders/water_surface.gdshader"
const SPLASH_3D_SHADER_PATH := "res://shaders/water_splash_3d.gdshader"
const UNDERWATER_SHADER_PATH := "res://shaders/underwater_overlay.gdshader"
const UNDERWATER_CAUSTICS_SHADER_PATH := "res://shaders/underwater_caustics.gdshader"
const EDGE_SHADER_PATH := "res://scripts/world/water_edge.gdshader"
const EDGE_FOAM_TEXTURE_PATH := "res://textures/particles/sea_foam.png"
const SPLASH_TEXTURE_PATH := "res://textures/particles/splash_small.png"
const MIST_TEXTURE_PATH := "res://textures/particles/smoke_large.png"
const EDGE_FOAM_WIDTH := 5.0 / 16.0
const EDGE_FOAM_TEXTURE_WIDTH := 64.0
const EDGE_SURFACE_OFFSET := 0.008

const CHUNK_SIZE := 16
const CHUNK_MASK := 15
const CHUNK_VOLUME := 4096 # 16 * 16 * 16
const DEFAULT_CELL_SIZE := 1.0

# Discrete fluid state byte encoding:
#   bits 0..3 : level (0 = empty, 1..7 = flowing, 8 = source)
#   bit  4    : falling (vertical stream / waterfall)
#   bit  5    : spring (never drains or gets pulled as a donor source)
const LEVEL_MASK := 0x0F
const LEVEL_EMPTY := 0
const LEVEL_FLOW_MAX := 7
const LEVEL_SOURCE := 8
const FLAG_FALLING := 0x10
const FLAG_SPRING := 0x20

const SURFACE_HEIGHT := 0.875 # 7/8 block height for exposed level-8 surface
const TICK_INTERVAL := 0.12
const WAVE_STEP_INTERVAL := 0.05
const MESH_BUDGET_USEC := 2500
const SPLASH_POOL_SIZE := 24
const SPLASH_3D_POOL_SIZE := 16
const MIST_POOL_SIZE := 12
const FALL_KILL_Y := -32.0

const WAKE_GRID_SIZE := 128
const WAKE_CELL_SIZE := 0.125 # 16m x 16m high-res (1/8 block) Wakes-style active zone

const CARDINAL_DIRS: Array[Vector3i] = [
	Vector3i(1, 0, 0),
	Vector3i(-1, 0, 0),
	Vector3i(0, 0, 1),
	Vector3i(0, 0, -1),
]
const NEIGHBOR_6: Array[Vector3i] = [
	Vector3i(1, 0, 0),
	Vector3i(-1, 0, 0),
	Vector3i(0, 1, 0),
	Vector3i(0, -1, 0),
	Vector3i(0, 0, 1),
	Vector3i(0, 0, -1),
]

@export var cell_size: float = DEFAULT_CELL_SIZE
@export var tick_interval: float = TICK_INTERVAL
@export var max_updates_per_tick: int = 256
@export var splash_particles_enabled: bool = true

@export_group("Fluid Physics")
## Source blocks with air/non-source below fall downward like mc-fluid-physics.
@export var source_gravity_enabled: bool = true
## Finite source blocks adjacent to a drop-off spill over the edge.
@export var flow_over_edges: bool = true
## Connected source count above which a body is treated as an infinite ocean/lake
## (prevents draining huge worldgen bodies or running large BFS searches).
@export var infinite_source_threshold: int = 128
## Optional world-Y sea level below/at which sources are always treated as infinite.
@export var infinite_sea_level_enabled: bool = false
@export var infinite_sea_level: int = 0
## Vanilla-style 2-source infinite water creation (off by default, like mc-fluid-physics).
@export var allow_infinite_source_creation: bool = false

@export_group("Ocean")
@export var ocean_enabled: bool = false
@export var ocean_level: float = 0.0
@export var ocean_radius: float = 220.0
@export var ocean_flow: Vector2 = Vector2(0.18, 0.08)

@export_group("Wakes & Ripples")
@export var wakes_enabled: bool = true
@export var splash_3d_enabled: bool = true
@export var waterfall_mist_enabled: bool = true
@export var wave_speed: float = 1.65
@export_range(0.85, 0.999, 0.001) var wave_damping: float = 0.978
@export var auto_create_demo: bool = false
@export var demo_radius: float = 8.0
@export var demo_depth: float = 1.2


class FluidChunk:
	var key: Vector3i = Vector3i.ZERO
	## 1 byte per cell: (level 0..8) | FLAG_FALLING | FLAG_SPRING
	var state: PackedByteArray = PackedByteArray()
	var wet_count: int = 0
	var min_ly: int = CHUNK_SIZE - 1
	var max_ly: int = 0
	var dirty_mesh: bool = false
	var mesh_instance: MeshInstance3D = null
	var edge_mesh_instance: MeshInstance3D = null
	## World positions where falling water hits a floor or pool (waterfall mist/spray).
	var cascade_points: PackedVector3Array = PackedVector3Array()

	func _init(p_key: Vector3i) -> void:
		key = p_key
		state.resize(CHUNK_VOLUME)


var _grid: Node = null
var _material: ShaderMaterial = null
var _edge_material: ShaderMaterial = null
var _chunks: Dictionary = {} # Vector3i -> FluidChunk
var _column_chunks: Dictionary = {} # Vector2i(cx, cz) -> Array[Vector3i]
var _dirty_chunks: Array[Vector3i] = []
var _baked_flow: Dictionary = {} # Vector2i(wx, wz) -> Vector2 downstream river current

# Event-driven scheduled tick queue (O(1) head pointer + dedup set)
var _tick_queue: Array[Vector3i] = []
var _tick_head: int = 0
var _tick_queued: Dictionary = {} # Vector3i -> bool
var _sim_accum: float = 0.0
var _wave_accum: float = 0.0

# Ocean mesh
var _ocean_mesh: MeshInstance3D = null
var _ocean_last_snap: Vector2 = Vector2(INF, INF)

# Local 2D wake/ripple simulation (Wakes-mod style)
var _wake_origin: Vector2 = Vector2.ZERO
var _wake_initialized: bool = false
var _wave_curr: PackedFloat32Array = PackedFloat32Array()
var _wave_prev: PackedFloat32Array = PackedFloat32Array()
var _wave_next: PackedFloat32Array = PackedFloat32Array()
var _wake_solid: PackedByteArray = PackedByteArray()
var _wake_solid_y: int = -99999
var _wake_solids_dirty: bool = false
var _wake_bytes: PackedByteArray = PackedByteArray()
var _wake_image: Image = null
var _wake_texture: ImageTexture = null
var _entity_last_pos: Dictionary = {}
var _entity_air_y: Dictionary = {}
var _entity_shape_cache: Dictionary = {} # instance_id -> {footprint: Vector2, squareness: float, mass: float}
var _ambient_accum: float = 0.0
var _cascade_accum: float = 0.0
var _wave_active: bool = false
var _wake_needs_clear_upload: bool = false

# Splash particle pool (splash_small.png billboards)
var _splash_pool: Array[CPUParticles3D] = []
var _splash_cursor: int = 0

# Semi-3D Particular-style splash crown pool
var _splash_3d_mesh: ArrayMesh = null
var _splash_3d_pool: Array[Dictionary] = []
var _splash_3d_cursor: int = 0

# Waterfall mist pool (smoke_small.png billboards)
var _mist_pool: Array[CPUParticles3D] = []
var _mist_cursor: int = 0

# Underwater / half-underwater overlay & seafloor caustics
var _underwater_layer: CanvasLayer = null
var _underwater_rect: ColorRect = null
var _underwater_material: ShaderMaterial = null
var _caustics_quad: MeshInstance3D = null
var _caustics_material: ShaderMaterial = null


func _ready() -> void:
	add_to_group("water_world")
	_material = _make_material()
	_edge_material = _make_edge_material()
	_init_wake_buffer()
	_init_underwater_overlay()
	if splash_particles_enabled:
		_create_splash_pool()
	if splash_3d_enabled:
		_create_splash_3d_pool()
	if waterfall_mist_enabled:
		_create_mist_pool()

	_grid = get_tree().get_first_node_in_group("grid_map")
	if _grid != null:
		if _grid.has_signal("blocks_placed") and not _grid.blocks_placed.is_connected(_on_blocks_changed):
			_grid.blocks_placed.connect(_on_blocks_changed)
		if _grid.has_signal("blocks_removed") and not _grid.blocks_removed.is_connected(_on_blocks_changed):
			_grid.blocks_removed.connect(_on_blocks_changed)

	if ocean_enabled:
		_ensure_ocean_mesh()

	if auto_create_demo:
		var player := get_tree().get_first_node_in_group("player") as Node3D
		var center := player.global_position if player != null else Vector3.ZERO
		create_lake_at(center, demo_radius, demo_depth)


func _process(delta: float) -> void:
	if ocean_enabled:
		_ensure_ocean_mesh()
		_update_ocean_position()
	elif _ocean_mesh != null:
		_ocean_mesh.visible = false

	if _tick_head < _tick_queue.size():
		_sim_accum += delta
		var step_dt := maxf(tick_interval, 0.02)
		var steps := 0
		while _sim_accum >= step_dt and steps < 2 and _tick_head < _tick_queue.size():
			_sim_accum -= step_dt
			_step_tick_queue()
			steps += 1
	else:
		_sim_accum = 0.0

	if not _dirty_chunks.is_empty():
		_update_meshes()

	if wakes_enabled and (ocean_enabled or not _chunks.is_empty()):
		_ambient_accum += delta
		if _ambient_accum >= 0.9:
			_ambient_accum = 0.0
			_inject_ambient_ripple()
		_wave_accum += delta
		if _wave_accum >= WAVE_STEP_INTERVAL:
			_wave_accum = fmod(_wave_accum, WAVE_STEP_INTERVAL)
			_recenter_wake_grid()
			if _wake_solids_dirty:
				_wake_solids_dirty = false
				_refresh_wake_solids(_wake_solid_y)
			_inject_entity_wakes()
			_step_waves()
			_upload_wake_texture()

	_update_splash_3d(delta)
	if waterfall_mist_enabled and not _chunks.is_empty():
		_update_waterfall_cascades(delta)

	_update_underwater_overlay()


func _physics_process(delta: float) -> void:
	if not ocean_enabled and _chunks.is_empty():
		return
	var bodies := _collect_water_bodies()
	for node in bodies:
		if not is_instance_valid(node):
			continue
		if node is RigidBody3D:
			var rb := node as RigidBody3D
			if rb.freeze:
				continue
			var sample := sample_water(rb.global_position)
			if sample.is_empty():
				sample = sample_water(rb.global_position - Vector3.UP * 0.5)
			if sample.is_empty():
				continue
			var raw_sub := float(sample.get("submerged", 0.0))
			if raw_sub <= 0.01:
				continue
			rb.sleeping = false
			var submerged := clampf(raw_sub, 0.0, 1.6)
			var flow: Vector2 = sample.get("flow", Vector2.ZERO)
			var mass_val := maxf(rb.mass, 0.1)
			var buoyancy := Vector3.UP * (mass_val * 9.8 * submerged * 1.45)
			var current_push := Vector3(flow.x, 0.0, flow.y) * (mass_val * 6.0)
			var drag := -rb.linear_velocity * (mass_val * 2.2)
			rb.apply_central_force(buoyancy + current_push + drag)
		elif node is CharacterBody3D:
			var cb := node as CharacterBody3D
			var sample := sample_water(cb.global_position + Vector3.UP * 0.25)
			if sample.is_empty():
				continue
			var flow: Vector2 = sample.get("flow", Vector2.ZERO)
			var submerged := float(sample.get("submerged", 0.0))
			cb.velocity.x += flow.x * 4.5 * delta
			cb.velocity.z += flow.y * 4.5 * delta
			if submerged > 0.35:
				cb.velocity.y = maxf(cb.velocity.y, -2.5)
				cb.velocity.y += minf(submerged * 8.0, 11.0) * delta


# ---------------------------------------------------------------------------
# Public API
# ---------------------------------------------------------------------------

func set_ocean_enabled(enabled: bool, level: float = 0.0) -> void:
	ocean_enabled = enabled
	ocean_level = level
	if ocean_enabled:
		_ensure_ocean_mesh()
		_ocean_mesh.visible = true
		_ocean_last_snap = Vector2(INF, INF)
		_update_ocean_position()
	elif _ocean_mesh != null:
		_ocean_mesh.visible = false


func get_stats() -> Dictionary:
	var wet := 0
	for chunk: FluidChunk in _chunks.values():
		wet += chunk.wet_count
	var queued := _tick_queue.size() - _tick_head
	return {
		"chunks": _chunks.size(),
		"tiles": _chunks.size(),
		"cells": _chunks.size() * CHUNK_VOLUME,
		"wet_cells": wet,
		"active_chunks": 1 if queued > 0 else 0,
		"active_tiles": 1 if queued > 0 else 0,
		"queued_ticks": queued,
		"ocean_enabled": ocean_enabled,
	}


func get_wet_hazard_cells(min_depth: float = 0.45) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	if _chunks.is_empty():
		return result
	for chunk: FluidChunk in _chunks.values():
		if chunk.wet_count <= 0:
			continue
		var base := chunk.key * CHUNK_SIZE
		for ly in range(chunk.min_ly, chunk.max_ly + 1):
			var wy := base.y + ly
			var row_y := ly << 8
			for lz in CHUNK_SIZE:
				var wz := base.z + lz
				var row_yz := row_y | (lz << 4)
				for lx in CHUNK_SIZE:
					var st := chunk.state[row_yz | lx]
					if st == 0:
						continue
					var lvl := st & LEVEL_MASK
					var depth_m := _level_height(lvl, false) * cell_size
					if depth_m < min_depth:
						continue
					var center := Vector3(
						(float(base.x + lx) + 0.5) * cell_size,
						(float(wy) + _level_height(lvl, false) * 0.5) * cell_size,
						(float(wz) + 0.5) * cell_size
					)
					result.append({
						"position": center,
						"depth": depth_m,
						"cell_size": cell_size,
					})
	return result


func clear_all() -> void:
	for chunk: FluidChunk in _chunks.values():
		if chunk.mesh_instance != null and is_instance_valid(chunk.mesh_instance):
			chunk.mesh_instance.queue_free()
		if chunk.edge_mesh_instance != null and is_instance_valid(chunk.edge_mesh_instance):
			chunk.edge_mesh_instance.queue_free()
	_chunks.clear()
	_column_chunks.clear()
	_dirty_chunks.clear()
	_baked_flow.clear()
	_tick_queue.clear()
	_tick_head = 0
	_tick_queued.clear()


func _register_chunk(ck: Vector3i, chunk: FluidChunk) -> void:
	_chunks[ck] = chunk
	var col_key := Vector2i(ck.x, ck.z)
	var list: Variant = _column_chunks.get(col_key, null)
	if list == null:
		var new_list: Array[Vector3i] = [ck]
		_column_chunks[col_key] = new_list
	else:
		var arr := list as Array[Vector3i]
		if not arr.has(ck):
			arr.append(ck)


## Returns true when any fluid chunk in the (cx, cz) terrain column already holds water.
func has_chunk_column(cx: int, cz: int) -> bool:
	var list: Variant = _column_chunks.get(Vector2i(cx, cz), null)
	if list == null:
		return false
	for key: Vector3i in (list as Array[Vector3i]):
		var chunk: FluidChunk = _chunks.get(key)
		if chunk != null and chunk.wet_count > 0:
			return true
	return false


## Unloads all fluid chunks in the given 2D (cx, cz) terrain chunk column so
## WaterWorld stays in lockstep with ChunkStreamer unloads and never leaks.
func unload_chunk_column(cx: int, cz: int) -> int:
	var col_key := Vector2i(cx, cz)
	var list: Variant = _column_chunks.get(col_key, null)
	var removed_count: int = 0
	if list != null:
		for key: Vector3i in (list as Array[Vector3i]):
			var chunk: FluidChunk = _chunks.get(key)
			if chunk != null:
				if chunk.mesh_instance != null and is_instance_valid(chunk.mesh_instance):
					chunk.mesh_instance.queue_free()
				if chunk.edge_mesh_instance != null and is_instance_valid(chunk.edge_mesh_instance):
					chunk.edge_mesh_instance.queue_free()
			_chunks.erase(key)
			removed_count += 1
		_column_chunks.erase(col_key)
	if not _baked_flow.is_empty():
		var ox: int = cx * CHUNK_SIZE
		var oz: int = cz * CHUNK_SIZE
		for lz in CHUNK_SIZE:
			for lx in CHUNK_SIZE:
				_baked_flow.erase(Vector2i(ox + lx, oz + lz))
	return removed_count


func _wake_sleeping_bodies() -> void:
	for node in _collect_water_bodies():
		if is_instance_valid(node) and node is RigidBody3D:
			var rb := node as RigidBody3D
			if not rb.freeze:
				rb.sleeping = false


func save_to_file(path: String) -> bool:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return false
	f.store_buffer("WATR".to_ascii_buffer())
	f.store_32(1) # format version
	f.store_float(cell_size)
	f.store_8(1 if ocean_enabled else 0)
	f.store_float(ocean_level)

	var non_empty: Array[FluidChunk] = []
	for chunk: FluidChunk in _chunks.values():
		if chunk.wet_count > 0:
			non_empty.append(chunk)

	f.store_32(non_empty.size())
	for chunk: FluidChunk in non_empty:
		f.store_32(chunk.key.x)
		f.store_32(chunk.key.y)
		f.store_32(chunk.key.z)
		f.store_8(chunk.min_ly)
		f.store_8(chunk.max_ly)
		f.store_16(chunk.wet_count)
		var comp := chunk.state.compress(FileAccess.COMPRESSION_FASTLZ)
		f.store_32(comp.size())
		f.store_buffer(comp)
	return true


func load_from_file(path: String) -> bool:
	if not FileAccess.file_exists(path):
		return false
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return false
	var magic := f.get_buffer(4).get_string_from_ascii()
	if magic != "WATR":
		return false
	var ver := f.get_32()
	if ver != 1:
		return false

	clear_all()
	cell_size = f.get_float()
	var oc_en := f.get_8() == 1
	var oc_lvl := f.get_float()
	set_ocean_enabled(oc_en, oc_lvl)

	var count := f.get_32()
	for _i in count:
		var kx := f.get_32()
		var ky := f.get_32()
		var kz := f.get_32()
		var min_y := f.get_8()
		var max_y := f.get_8()
		var wet := f.get_16()
		var comp_len := f.get_32()
		var comp := f.get_buffer(comp_len)
		var raw := comp.decompress(CHUNK_VOLUME, FileAccess.COMPRESSION_FASTLZ)
		if raw.size() != CHUNK_VOLUME:
			continue
		var ck := Vector3i(kx, ky, kz)
		var chunk := FluidChunk.new(ck)
		chunk.state = raw
		chunk.min_ly = min_y
		chunk.max_ly = max_y
		chunk.wet_count = wet
		_register_chunk(ck, chunk)
		_queue_mesh_rebuild(ck)
	return true


func create_lake_at(
	world_pos: Vector3,
	radius: float = 8.0,
	depth: float = 1.0,
	_simulated: bool = true,
	_cell_size: float = -1.0
) -> int:
	if _cell_size > 0.0:
		cell_size = _cell_size
	if radius <= 0.0:
		return 0
	var layers := maxi(1, int(ceil(maxf(depth, 0.05) / cell_size)))
	var min_cell := _world_to_cell(world_pos - Vector3(radius, 0.0, radius))
	var max_cell := _world_to_cell(world_pos + Vector3(radius, 0.0, radius))
	var base_y := int(floor(world_pos.y / cell_size))
	var r_sq := radius * radius
	var placed := 0

	for cz in range(min_cell.z, max_cell.z + 1):
		var dz := (float(cz) + 0.5) * cell_size - world_pos.z
		var dz_sq := dz * dz
		for cx in range(min_cell.x, max_cell.x + 1):
			var dx := (float(cx) + 0.5) * cell_size - world_pos.x
			if dx * dx + dz_sq > r_sq:
				continue
			var y_start := base_y
			while _is_solid_cell(Vector3i(cx, y_start, cz)) and y_start < base_y + 4:
				y_start += 1
			for dy in layers:
				var wy := y_start + dy
				var c := Vector3i(cx, wy, cz)
				if _is_solid_cell(c):
					break
				if _set_state(cx, wy, cz, LEVEL_SOURCE, false):
					placed += 1
					# Only wake border cells if simulated, so interior lake cells stay sleeping (0 CPU)
					if _simulated and dx * dx + dz_sq >= (radius - cell_size * 1.5) * (radius - cell_size * 1.5):
						_schedule_cell(c)
	return placed


## Fast bulk worldgen stamper: fills all non-solid cells in [min_cell, max_cell]
## with static source water (0 scheduled ticks by default).
func fill_water_region(
	min_cell: Vector3i,
	max_cell: Vector3i,
	as_spring: bool = false,
	wake_edges: bool = false
) -> int:
	var lo := Vector3i(
		mini(min_cell.x, max_cell.x),
		mini(min_cell.y, max_cell.y),
		mini(min_cell.z, max_cell.z)
	)
	var hi := Vector3i(
		maxi(min_cell.x, max_cell.x),
		maxi(min_cell.y, max_cell.y),
		maxi(min_cell.z, max_cell.z)
	)
	var st := LEVEL_SOURCE | (FLAG_SPRING if as_spring else 0)
	var placed := 0
	for wy in range(lo.y, hi.y + 1):
		for wz in range(lo.z, hi.z + 1):
			var z_edge := (wz == lo.z or wz == hi.z)
			for wx in range(lo.x, hi.x + 1):
				var c := Vector3i(wx, wy, wz)
				if _is_solid_cell(c):
					continue
				if _set_state(wx, wy, wz, st, false):
					placed += 1
					if wake_edges and (z_edge or wx == lo.x or wx == hi.x or wy == lo.y):
						_schedule_cell(c)
	return placed


## Fast column stamper for heightmap/chunk worldgen: fills [y_min..y_max] at (wx, wz).
func stamp_water_column(
	wx: int,
	y_min: int,
	y_max: int,
	wz: int,
	as_spring: bool = false,
	wake: bool = false
) -> int:
	if y_max < y_min:
		return 0
	var st := LEVEL_SOURCE | (FLAG_SPRING if as_spring else 0)
	var placed := 0
	for wy in range(y_min, y_max + 1):
		var c := Vector3i(wx, wy, wz)
		if _is_solid_cell(c):
			continue
		if _set_state(wx, wy, wz, st, false):
			placed += 1
			if wake:
				_schedule_cell(c)
	return placed


## Records a persistent downstream current vector for worldgen river columns.
func set_baked_flow(wx: int, wz: int, flow: Vector2) -> void:
	_baked_flow[Vector2i(wx, wz)] = flow


## Stamps a packed worldgen water bundle (`{columns, surface_levels,
## falling_columns, sloped_cells, flow_coords, flow_vecs}`) without waking simulation ticks.
func stamp_worldgen_water(bundle: Dictionary) -> int:
	if bundle.is_empty():
		return 0
	var cols: PackedInt32Array = bundle.get("columns", PackedInt32Array())
	var placed: int = 0
	var i: int = 0
	var n: int = cols.size()
	while i + 3 < n:
		placed += stamp_water_column(cols[i], cols[i + 1], cols[i + 2], cols[i + 3], false, false)
		i += 4

	var surf: PackedInt32Array = bundle.get("surface_levels", PackedInt32Array())
	var ui: int = 0
	var un: int = surf.size()
	while ui + 3 < un:
		var sx: int = surf[ui]
		var sy: int = surf[ui + 1]
		var sz: int = surf[ui + 2]
		var slvl: int = clampi(surf[ui + 3], 1, LEVEL_SOURCE)
		if not _is_solid_cell(Vector3i(sx, sy, sz)):
			if _set_state(sx, sy, sz, slvl, false):
				placed += 1
		ui += 4

	var fall_cols: PackedInt32Array = bundle.get("falling_columns", PackedInt32Array())
	var fi: int = 0
	var fn: int = fall_cols.size()
	var fall_state: int = LEVEL_FLOW_MAX | FLAG_FALLING
	while fi + 3 < fn:
		var fx: int = fall_cols[fi]
		var fy0: int = fall_cols[fi + 1]
		var fy1: int = fall_cols[fi + 2]
		var fz: int = fall_cols[fi + 3]
		for wy in range(fy0, fy1 + 1):
			var c := Vector3i(fx, wy, fz)
			if _is_solid_cell(c):
				continue
			if _set_state(fx, wy, fz, fall_state, false):
				placed += 1
		fi += 4

	var sloped: PackedInt32Array = bundle.get("sloped_cells", PackedInt32Array())
	var si: int = 0
	var sn: int = sloped.size()
	while si + 2 < sn:
		var sx: int = sloped[si]
		var sy: int = sloped[si + 1]
		var sz: int = sloped[si + 2]
		if not _is_solid_cell(Vector3i(sx, sy, sz)):
			_set_state(sx, sy, sz, LEVEL_FLOW_MAX, false)
		si += 3

	var spring_lips: PackedInt32Array = bundle.get("spring_lips", PackedInt32Array())
	var sli: int = 0
	var sln: int = spring_lips.size()
	var spring_state: int = LEVEL_SOURCE | FLAG_SPRING
	while sli + 2 < sln:
		var lx: int = spring_lips[sli]
		var ly: int = spring_lips[sli + 1]
		var lz: int = spring_lips[sli + 2]
		if not _is_solid_cell(Vector3i(lx, ly, lz)):
			if _set_state(lx, ly, lz, spring_state, true):
				placed += 1
		sli += 3

	var spill_cells: PackedInt32Array = bundle.get("spill_cells", PackedInt32Array())
	var spi: int = 0
	var spn: int = spill_cells.size()
	while spi + 2 < spn:
		var px: int = spill_cells[spi]
		var py: int = spill_cells[spi + 1]
		var pz: int = spill_cells[spi + 2]
		if not _is_solid_cell(Vector3i(px, py, pz)):
			if _set_state(px, py, pz, fall_state, true):
				placed += 1
		spi += 3

	var fcoords: PackedInt32Array = bundle.get("flow_coords", PackedInt32Array())
	var fvecs: PackedVector2Array = bundle.get("flow_vecs", PackedVector2Array())
	var fcount: int = mini(fcoords.size() >> 1, fvecs.size())
	for j in fcount:
		_baked_flow[Vector2i(fcoords[j * 2], fcoords[j * 2 + 1])] = fvecs[j]

	return placed


## Place a single spring block (infinite waterfall/river emitter).
func set_spring_at(world_pos: Vector3, enabled: bool = true) -> void:
	var c := _world_to_cell(world_pos)
	if enabled:
		if not _is_solid_cell(c):
			_set_state(c.x, c.y, c.z, LEVEL_SOURCE | FLAG_SPRING, true)
	else:
		if _get_level(c.x, c.y, c.z) == LEVEL_SOURCE:
			_set_state(c.x, c.y, c.z, LEVEL_SOURCE, true)


func add_water_height(world_pos: Vector3, radius: float, height_delta: float) -> int:
	return _change_height(world_pos, radius, height_delta)


func remove_water_height(world_pos: Vector3, radius: float, height_delta: float) -> int:
	return _change_height(world_pos, radius, -absf(height_delta))


func add_water_area(world_pos: Vector3, radius: float, amount_per_cell: float) -> int:
	if amount_per_cell <= 0.0:
		return 0
	return _change_height(world_pos, radius, amount_per_cell / maxf(cell_size * cell_size, 0.01))


func remove_water_area(world_pos: Vector3, radius: float, amount_per_cell: float) -> int:
	if amount_per_cell <= 0.0:
		return 0
	return _change_height(world_pos, radius, -amount_per_cell / maxf(cell_size * cell_size, 0.01))


## Flattens and fills water within `radius` to the exact Y level of `world_pos`.
## Fills dips below `target_y` down to the floor with static sources and trims
## any water above `target_y` so lakes level out cleanly in one click.
func flatten_water_at(
	world_pos: Vector3,
	radius: float = 6.0,
	max_depth_below: int = 16,
	trim_above: int = 8
) -> int:
	if radius <= 0.0:
		return 0
	var target_y := int(floor(world_pos.y / cell_size))
	var center_cell := _world_to_cell(world_pos)
	if _is_solid_cell(Vector3i(center_cell.x, target_y, center_cell.z)):
		target_y += 1

	var min_cell := _world_to_cell(world_pos - Vector3(radius, 0.0, radius))
	var max_cell := _world_to_cell(world_pos + Vector3(radius, 0.0, radius))
	var r_sq := radius * radius
	var rim_r := maxf(0.0, radius - cell_size * 1.25)
	var rim_r_sq := rim_r * rim_r
	var changed := 0

	for cz in range(min_cell.z, max_cell.z + 1):
		var dz := (float(cz) + 0.5) * cell_size - world_pos.z
		var dz_sq := dz * dz
		for cx in range(min_cell.x, max_cell.x + 1):
			var dx := (float(cx) + 0.5) * cell_size - world_pos.x
			var dist_sq := dx * dx + dz_sq
			if dist_sq > r_sq:
				continue

			# Trim any water above target_y
			for dy in range(1, trim_above + 1):
				var wy := target_y + dy
				if _get_level(cx, wy, cz) > 0:
					if _set_state(cx, wy, cz, LEVEL_EMPTY, false):
						changed += 1

			# Fill from target_y down to the solid floor
			if _is_solid_cell(Vector3i(cx, target_y, cz)):
				continue
			var is_rim := dist_sq >= rim_r_sq
			for dy in range(0, max_depth_below + 1):
				var wy := target_y - dy
				var c := Vector3i(cx, wy, cz)
				if _is_solid_cell(c):
					break
				if _set_state(cx, wy, cz, LEVEL_SOURCE, false):
					changed += 1
				if is_rim and dy == 0:
					_schedule_cell(c)
	return changed


## Flood-fills an enclosed basin/lake at the exact Y level of `world_pos`.
## Expands horizontally through non-solid cells at `target_y` (bounded by
## `max_radius` and `max_cells`), filling each column down to the floor and
## trimming any water above `target_y`.
func flood_fill_lake_at(
	world_pos: Vector3,
	max_radius: float = 32.0,
	max_cells: int = 4096,
	max_depth_below: int = 24,
	trim_above: int = 8
) -> int:
	var start := _world_to_cell(world_pos)
	var target_y := start.y
	if _is_solid_cell(Vector3i(start.x, target_y, start.z)):
		target_y += 1
		if _is_solid_cell(Vector3i(start.x, target_y, start.z)):
			return 0

	var start_xz := Vector2i(start.x, start.z)
	var visited: Dictionary = {start_xz: true}
	var queue: Array[Vector2i] = [start_xz]
	var head := 0
	var max_r_cells := maxi(1, int(ceil(max_radius / cell_size)))
	var max_r_sq := max_r_cells * max_r_cells
	var changed := 0

	while head < queue.size():
		var cur := queue[head]
		head += 1
		var cx := cur.x
		var cz := cur.y

		# Trim water above target_y
		for dy in range(1, trim_above + 1):
			var wy := target_y + dy
			if _get_level(cx, wy, cz) > 0:
				if _set_state(cx, wy, cz, LEVEL_EMPTY, false):
					changed += 1

		# Fill column down to solid floor
		var hit_floor := false
		for dy in range(0, max_depth_below + 1):
			var wy := target_y - dy
			var c := Vector3i(cx, wy, cz)
			if _is_solid_cell(c):
				hit_floor = true
				break
			if _set_state(cx, wy, cz, LEVEL_SOURCE, false):
				changed += 1

		# Expand 4-connected horizontally at target_y
		if visited.size() >= max_cells:
			if not hit_floor:
				_schedule_cell(Vector3i(cx, target_y, cz))
			continue

		for d: Vector2i in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]:
			var nxt := cur + d
			if visited.has(nxt):
				continue
			var dx := nxt.x - start_xz.x
			var dz := nxt.y - start_xz.y
			if dx * dx + dz * dz > max_r_sq:
				continue
			if _is_solid_cell(Vector3i(nxt.x, target_y, nxt.y)):
				continue
			visited[nxt] = true
			queue.append(nxt)
			if visited.size() >= max_cells:
				break

	return changed


func sample_water(world_pos: Vector3) -> Dictionary:
	if is_wall_at(world_pos):
		return {}

	var cell := _world_to_cell(world_pos)
	var st := _get_state(cell.x, cell.y, cell.z)
	var lvl := st & LEVEL_MASK
	if lvl > 0:
		var floor_y := float(cell.y) * cell_size
		var is_fall := (st & FLAG_FALLING) != 0
		var above_lvl := _get_level(cell.x, cell.y + 1, cell.z)
		var depth_m := _level_height(lvl, above_lvl > 0 or is_fall) * cell_size

		# Accumulate stacked water above if covered
		var top_y := cell.y
		var scan := 0
		while above_lvl > 0 and scan < 16:
			top_y += 1
			var a_st := _get_state(cell.x, top_y, cell.z)
			var a_fall := (a_st & FLAG_FALLING) != 0
			var next_above := _get_level(cell.x, top_y + 1, cell.z)
			depth_m += _level_height(above_lvl, next_above > 0 or a_fall) * cell_size
			above_lvl = next_above
			scan += 1

		var surface_y := floor_y + depth_m
		if world_pos.y <= surface_y + 0.05 and world_pos.y >= floor_y - 0.2:
			return {
				"in_water": true,
				"floor_y": floor_y,
				"surface_y": surface_y,
				"depth": depth_m,
				"submerged": maxf(0.0, surface_y - world_pos.y),
				"flow": _compute_flow_vector(cell.x, cell.y, cell.z, lvl),
				"falling": is_fall,
				"level": lvl,
				"cell_size": cell_size,
			}

	# Fallback to Tier 1 Ocean if enabled
	if ocean_enabled and world_pos.y <= ocean_level + 0.05:
		var depth_m := maxf(0.25, ocean_level - world_pos.y + 1.0)
		return {
			"in_water": true,
			"floor_y": ocean_level - depth_m,
			"surface_y": ocean_level,
			"depth": depth_m,
			"submerged": maxf(0.0, ocean_level - world_pos.y),
			"flow": ocean_flow,
			"falling": false,
			"level": LEVEL_SOURCE,
			"cell_size": cell_size,
		}

	return {}


func water_depth_at(world_pos: Vector3) -> float:
	var sample := sample_water(world_pos)
	return float(sample.get("depth", 0.0)) if not sample.is_empty() else 0.0


func is_wall_at(world_pos: Vector3) -> bool:
	return (
		_grid != null
		and is_instance_valid(_grid)
		and _grid.has_block(_grid.world_to_cell(world_pos))
	)


func get_water_surface(world_pos: Vector3) -> float:
	var sample := sample_water(world_pos)
	return float(sample.get("surface_y", -INF)) if not sample.is_empty() else -INF


func get_water_height(world_pos: Vector3) -> float:
	return get_water_surface(world_pos)


func add_impulse(world_pos: Vector3, radius: float, strength: float) -> void:
	if wakes_enabled:
		_inject_wake_ring(world_pos, maxf(radius, 0.35), clampf(strength, -0.5, 0.5))
	spawn_splash(world_pos, clampf(absf(strength) * 2.5, 0.4, 2.2), maxf(radius * 0.85, 0.35))


func spawn_splash(
	world_pos: Vector3,
	strength: float = 1.0,
	radius: float = 0.45,
	options: Dictionary = {}
) -> void:
	var sample := sample_water(world_pos)
	var surface_y := float(sample.get("surface_y", -INF)) if not sample.is_empty() else -INF
	var water_depth := float(options.get("depth", float(sample.get("depth", 1.0)) if not sample.is_empty() else 1.0))
	var splash_pos := Vector3(
		world_pos.x,
		surface_y if surface_y > -1e10 else world_pos.y,
		world_pos.z
	)
	var footprint: Vector2 = options.get("footprint", Vector2(radius, radius))
	var squareness: float = float(options.get("squareness", 0.0))
	var yaw: float = float(options.get("yaw", randf() * TAU))
	var entry_lean: Vector2 = options.get("entry_lean", Vector2.ZERO)
	var mass_factor: float = float(options.get("mass_factor", 1.0))

	if splash_3d_enabled:
		_spawn_splash_3d(splash_pos, strength, footprint, squareness, yaw, entry_lean, water_depth, mass_factor)
	if _splash_pool.is_empty():
		return
	var particles: CPUParticles3D = null
	var pool_len: int = _splash_pool.size()
	for i in pool_len:
		var idx: int = (_splash_cursor + i) % pool_len
		if not _splash_pool[idx].emitting:
			particles = _splash_pool[idx]
			_splash_cursor = (idx + 1) % pool_len
			break
	if particles == null:
		particles = _splash_pool[_splash_cursor]
		_splash_cursor = (_splash_cursor + 1) % pool_len
	var fp_scale := clampf((footprint.x + footprint.y) * 0.5 / 0.45, 0.6, 3.0)
	particles.global_position = splash_pos + Vector3.UP * 0.08
	particles.emission_shape = CPUParticles3D.EMISSION_SHAPE_BOX
	particles.emission_box_extents = Vector3(footprint.x * 0.75, 0.04, footprint.y * 0.75)
	particles.amount = clampi(int((6.0 + strength * 10.0) * sqrt(fp_scale)), 4, 36)
	particles.initial_velocity_min = clampf(1.5 + strength * 0.9 * mass_factor, 1.3, 5.0)
	particles.initial_velocity_max = clampf(3.0 + strength * 1.9 * mass_factor, 2.5, 8.5)
	particles.restart()
	particles.emitting = true


# ---------------------------------------------------------------------------
# Tier 2: Discrete Event-Driven Fluid Solver (mc-fluid-physics)
# ---------------------------------------------------------------------------

func _change_height(world_pos: Vector3, radius: float, height_delta: float) -> int:
	if radius <= 0.0 or absf(height_delta) <= 0.0001:
		return 0

	var min_cell := _world_to_cell(world_pos - Vector3(radius, 0.5, radius))
	var max_cell := _world_to_cell(world_pos + Vector3(radius, 0.5, radius))
	var base_y := int(floor(world_pos.y / cell_size))
	var r_sq := radius * radius
	var changed := 0

	for cz in range(min_cell.z, max_cell.z + 1):
		var dz := (float(cz) + 0.5) * cell_size - world_pos.z
		var dz_sq := dz * dz
		for cx in range(min_cell.x, max_cell.x + 1):
			var dx := (float(cx) + 0.5) * cell_size - world_pos.x
			var dist_sq := dx * dx + dz_sq
			if dist_sq > r_sq:
				continue

			if height_delta > 0.0:
				var layers := maxi(1, int(ceil((height_delta * (1.0 - dist_sq / maxf(r_sq, 0.001))) / cell_size)))
				var y := base_y
				while _is_solid_cell(Vector3i(cx, y, cz)) and y < base_y + 4:
					y += 1
				# Settle down onto nearest floor or existing source surface
				while y > base_y - 16 and not _is_solid_cell(Vector3i(cx, y - 1, cz)) and _get_level(cx, y - 1, cz) < LEVEL_SOURCE:
					y -= 1
				# Stack above existing sources if spraying into an existing pool
				while _get_level(cx, y, cz) == LEVEL_SOURCE and y < base_y + 16:
					y += 1
				for _i in layers:
					var c := Vector3i(cx, y, cz)
					if _is_solid_cell(c) or y >= base_y + 16:
						break
					if _set_state(cx, y, cz, LEVEL_SOURCE, true):
						changed += 1
					y += 1
			else:
				var layers := maxi(1, int(ceil((absf(height_delta)) / cell_size)))
				var y := base_y + 8
				var removed_here := 0
				while y >= base_y - 4 and removed_here < layers:
					if _get_level(cx, y, cz) > 0:
						if _set_state(cx, y, cz, LEVEL_EMPTY, true):
							changed += 1
							removed_here += 1
					y -= 1
	return changed


func _step_all(_dt: float = TICK_INTERVAL) -> void:
	_step_tick_queue()


func _step_tick_queue() -> void:
	var budget := max_updates_per_tick
	var processed := 0
	var queue_end := _tick_queue.size()
	while _tick_head < queue_end and processed < budget:
		var cell := _tick_queue[_tick_head]
		_tick_head += 1
		_tick_queued.erase(cell)
		_tick_cell(cell)
		processed += 1

	# Compact queue once consumed or head grows large
	if _tick_head >= _tick_queue.size():
		_tick_queue.clear()
		_tick_head = 0
	elif _tick_head > 1024:
		_tick_queue = _tick_queue.slice(_tick_head)
		_tick_head = 0


func _tick_cell(cell: Vector3i) -> void:
	var wx := cell.x
	var wy := cell.y
	var wz := cell.z

	var st := _get_state(wx, wy, wz)
	var lvl := st & LEVEL_MASK
	if lvl == LEVEL_EMPTY:
		return

	if float(wy) * cell_size < FALL_KILL_Y or _is_solid_cell(cell):
		_set_state(wx, wy, wz, LEVEL_EMPTY, true)
		return

	if lvl == LEVEL_SOURCE:
		_tick_source_cell(cell, st)
	else:
		_tick_flowing_cell(cell, st)


func _tick_source_cell(cell: Vector3i, st: int) -> void:
	var wx := cell.x
	var wy := cell.y
	var wz := cell.z
	var is_spring := (st & FLAG_SPRING) != 0
	var is_falling := (st & FLAG_FALLING) != 0

	var below := Vector3i(wx, wy - 1, wz)
	var below_solid := _is_solid_cell(below)
	var below_st := 0 if below_solid else _get_state(wx, wy - 1, wz)
	var below_lvl := below_st & LEVEL_MASK

	# 1. Vertical downward flow / source gravity (mc-fluid-physics)
	if not below_solid and below_lvl < LEVEL_SOURCE:
		if source_gravity_enabled and not is_spring:
			var drain := _find_drain_source(cell)
			if not drain["infinite"]:
				var donor: Vector3i = drain["donor"]
				# Move source down into `below`
				var below2_solid := _is_solid_cell(Vector3i(wx, wy - 2, wz))
				var below2_src := _get_level(wx, wy - 2, wz) == LEVEL_SOURCE
				var dst_flag := 0 if (below2_solid or below2_src) else FLAG_FALLING
				_set_state(wx, wy - 1, wz, LEVEL_SOURCE | dst_flag, true)
				# Remove donor source (either distant surface edge or self)
				if donor != cell:
					_set_state(donor.x, donor.y, donor.z, LEVEL_EMPTY, true)
					# Re-schedule self so it continues draining next tick if still open below
					_schedule_cell(cell)
				else:
					_set_state(wx, wy, wz, LEVEL_EMPTY, true)
				return

		# Infinite body or spring: stay source and emit falling stream below
		var target_below := LEVEL_FLOW_MAX | FLAG_FALLING
		if below_st != target_below:
			_set_state(wx, wy - 1, wz, target_below, true)
		if is_falling:
			_set_state(wx, wy, wz, st & ~FLAG_FALLING, false)
		return

	# Supported below (solid or source) — clear falling flag if set
	if is_falling:
		_set_state(wx, wy, wz, st & ~FLAG_FALLING, false)

	# 2. Horizontal spill over edge for finite sources (drains through side breaches)
	if flow_over_edges and source_gravity_enabled and not is_spring:
		var drop_dir := Vector3i.ZERO
		for d: Vector3i in CARDINAL_DIRS:
			var nx := wx + d.x
			var nz := wz + d.z
			var ncell := Vector3i(nx, wy, nz)
			if _is_solid_cell(ncell):
				continue
			if _get_level(nx, wy, nz) == LEVEL_SOURCE:
				continue
			# Open drop-off right next to this source block
			var nbelow := Vector3i(nx, wy - 1, nz)
			if not _is_solid_cell(nbelow) and _get_level(nx, wy - 1, nz) < LEVEL_SOURCE:
				drop_dir = d
				break
		if drop_dir != Vector3i.ZERO:
			var drain := _find_drain_source(cell)
			if not drain["infinite"]:
				var donor: Vector3i = drain["donor"]
				var nx := wx + drop_dir.x
				var nz := wz + drop_dir.z
				_set_state(nx, wy, nz, LEVEL_SOURCE | FLAG_FALLING, true)
				if donor != cell:
					_set_state(donor.x, donor.y, donor.z, LEVEL_EMPTY, true)
					_schedule_cell(cell)
				else:
					_set_state(wx, wy, wz, LEVEL_EMPTY, true)
				return

	# 3. Standard Minecraft horizontal spreading from supported source -> level 7
	for d: Vector3i in CARDINAL_DIRS:
		var nx := wx + d.x
		var nz := wz + d.z
		var ncell := Vector3i(nx, wy, nz)
		if _is_solid_cell(ncell):
			continue
		var n_lvl := _get_level(nx, wy, nz)
		if n_lvl < LEVEL_FLOW_MAX:
			_set_state(nx, wy, nz, LEVEL_FLOW_MAX, true)


func _tick_flowing_cell(cell: Vector3i, st: int) -> void:
	var wx := cell.x
	var wy := cell.y
	var wz := cell.z
	var lvl := st & LEVEL_MASK
	var was_falling := (st & FLAG_FALLING) != 0

	# 1. Recompute expected level from cell above and 4 horizontal neighbors
	var above_lvl := _get_level(wx, wy + 1, wz)
	var expected_lvl := 0
	var expected_falling := false
	var adj_sources := 0

	if above_lvl > 0:
		expected_lvl = LEVEL_FLOW_MAX
		expected_falling = true
	else:
		var max_n := 0
		for d: Vector3i in CARDINAL_DIRS:
			var nl := _get_level(wx + d.x, wy, wz + d.z)
			if nl == LEVEL_SOURCE:
				adj_sources += 1
			if nl > max_n:
				max_n = nl
		expected_lvl = maxi(0, max_n - 1)

	var below := Vector3i(wx, wy - 1, wz)
	var below_solid := _is_solid_cell(below)
	var below_st := 0 if below_solid else _get_state(wx, wy - 1, wz)
	var below_lvl := below_st & LEVEL_MASK
	var supported := below_solid or below_lvl == LEVEL_SOURCE

	# Optional vanilla infinite water source formation (disabled by default)
	if allow_infinite_source_creation and adj_sources >= 2 and supported:
		_set_state(wx, wy, wz, LEVEL_SOURCE, true)
		return

	# 2. Decay or update level if changed
	var new_st := (expected_lvl | (FLAG_FALLING if expected_falling else 0)) if expected_lvl > 0 else LEVEL_EMPTY
	if new_st != st:
		_set_state(wx, wy, wz, new_st, true)
		if expected_lvl < lvl or expected_lvl == 0:
			return
		lvl = expected_lvl
		was_falling = expected_falling

	# 3. Flow downward if unsupported
	if not below_solid and below_lvl < LEVEL_SOURCE:
		var target_below := LEVEL_FLOW_MAX | FLAG_FALLING
		if below_st != target_below:
			_set_state(wx, wy - 1, wz, target_below, true)
		# Falling columns only spread horizontally once they hit a floor or source
		if was_falling:
			return

	# 4. Spread horizontally when supported and level > 1
	if supported and lvl > 1:
		var next_lvl := lvl - 1
		for d: Vector3i in CARDINAL_DIRS:
			var nx := wx + d.x
			var nz := wz + d.z
			var ncell := Vector3i(nx, wy, nz)
			if _is_solid_cell(ncell):
				continue
			if _get_level(nx, wy, nz) < next_lvl:
				_set_state(nx, wy, nz, next_lvl, true)


## Bounded FluidSourceFinder + FluidIsInfinite BFS (mc-fluid-physics).
## Searches connected source blocks (horizontal + upward) up to
## `infinite_source_threshold`. If the body exceeds the cap or reaches
## `infinite_sea_level`, reports infinite=true so large lakes/oceans don't drain.
## Otherwise returns the highest, farthest surface source to pull as donor.
func _find_drain_source(origin: Vector3i) -> Dictionary:
	if infinite_sea_level_enabled and origin.y <= infinite_sea_level:
		return {"infinite": true, "donor": origin}
	if infinite_source_threshold <= 1:
		return {"infinite": true, "donor": origin}

	var visited: Dictionary = {origin: true}
	var queue: Array[Vector3i] = [origin]
	var head := 0
	var best := origin
	var best_y := origin.y
	var best_dist := 0

	while head < queue.size():
		var cur := queue[head]
		head += 1

		var cur_st := _get_state(cur.x, cur.y, cur.z)
		var is_spring := (cur_st & FLAG_SPRING) != 0
		var above_is_src := _get_level(cur.x, cur.y + 1, cur.z) == LEVEL_SOURCE

		# Prefer non-spring surface sources (no source above) at the highest Y and farthest distance
		if not is_spring and not above_is_src:
			var dist := absi(cur.x - origin.x) + absi(cur.z - origin.z) + absi(cur.y - origin.y)
			if cur.y > best_y or (cur.y == best_y and dist > best_dist):
				best = cur
				best_y = cur.y
				best_dist = dist

		# Expand upward + 4 horizontal neighbors
		var step_dirs: Array[Vector3i] = [
			Vector3i(0, 1, 0),
			Vector3i(1, 0, 0),
			Vector3i(-1, 0, 0),
			Vector3i(0, 0, 1),
			Vector3i(0, 0, -1),
		]
		for d: Vector3i in step_dirs:
			var nxt := cur + d
			if visited.has(nxt):
				continue
			var nst := _get_state(nxt.x, nxt.y, nxt.z)
			if (nst & LEVEL_MASK) != LEVEL_SOURCE:
				continue
			if infinite_sea_level_enabled and nxt.y <= infinite_sea_level:
				return {"infinite": true, "donor": origin}
			visited[nxt] = true
			if visited.size() >= infinite_source_threshold:
				return {"infinite": true, "donor": origin}
			queue.append(nxt)

	return {"infinite": false, "donor": best}


func _schedule_cell(cell: Vector3i) -> void:
	if _tick_queued.has(cell):
		return
	_tick_queued[cell] = true
	_tick_queue.append(cell)


func _schedule_with_neighbors(cell: Vector3i) -> void:
	_schedule_cell(cell)
	for d: Vector3i in NEIGHBOR_6:
		_schedule_cell(cell + d)


# ---------------------------------------------------------------------------
# Meshing (Budgeted Chunk ArrayMesh with Greedy Flat-Surface Merging)
# ---------------------------------------------------------------------------

func _update_meshes() -> void:
	if _dirty_chunks.is_empty():
		return
	var start_us := Time.get_ticks_usec()
	while not _dirty_chunks.is_empty():
		var key: Vector3i = _dirty_chunks.pop_front()
		var chunk: FluidChunk = _chunks.get(key)
		if chunk == null or not chunk.dirty_mesh:
			continue
		_rebuild_chunk_mesh(chunk)
		chunk.dirty_mesh = false
		if Time.get_ticks_usec() - start_us >= MESH_BUDGET_USEC:
			break


func _rebuild_chunk_mesh(chunk: FluidChunk) -> void:
	chunk.cascade_points.clear()
	if chunk.wet_count <= 0:
		if chunk.mesh_instance != null and is_instance_valid(chunk.mesh_instance):
			chunk.mesh_instance.visible = false
		if chunk.edge_mesh_instance != null and is_instance_valid(chunk.edge_mesh_instance):
			chunk.edge_mesh_instance.visible = false
		return

	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var indices := PackedInt32Array()

	var e_verts := PackedVector3Array()
	var e_normals := PackedVector3Array()
	var e_uvs := PackedVector2Array()
	var e_indices := PackedInt32Array()

	var base := chunk.key * CHUNK_SIZE
	var cs := cell_size
	var state := chunk.state

	# Pre-fetch the 6 face-adjacent chunks once to avoid Dictionary lookups inside inner loops
	var c_px: FluidChunk = _chunks.get(chunk.key + Vector3i(1, 0, 0))
	var c_nx: FluidChunk = _chunks.get(chunk.key + Vector3i(-1, 0, 0))
	var c_py: FluidChunk = _chunks.get(chunk.key + Vector3i(0, 1, 0))
	var c_pz: FluidChunk = _chunks.get(chunk.key + Vector3i(0, 0, 1))
	var c_nz: FluidChunk = _chunks.get(chunk.key + Vector3i(0, 0, -1))

	var flat_mask := PackedByteArray()
	flat_mask.resize(256)

	for ly in range(chunk.min_ly, chunk.max_ly + 1):
		var wy := base.y + ly
		var row_y := ly << 8
		flat_mask.fill(0)

		# Pass 1: Classify exposed top surfaces, emit side/waterfall quads + shore foam
		for lz in CHUNK_SIZE:
			var wz := base.z + lz
			var row_yz := row_y | (lz << 4)
			var mask_row := lz << 4
			for lx in CHUNK_SIZE:
				var idx := row_yz | lx
				var st := state[idx]
				if st == 0:
					continue

				var wx := base.x + lx
				var lvl := st & LEVEL_MASK
				var is_fall := (st & FLAG_FALLING) != 0
				if is_fall and chunk.cascade_points.size() < 24:
					var b_lvl := _get_level(wx, wy - 1, wz)
					if b_lvl == LEVEL_SOURCE or _is_solid_cell(Vector3i(wx, wy - 1, wz)):
						chunk.cascade_points.append(Vector3(
							(float(wx) + 0.5) * cs,
							float(wy) * cs + (SURFACE_HEIGHT * cs if b_lvl == LEVEL_SOURCE else 0.12),
							(float(wz) + 0.5) * cs
						))

				var above_st: int
				if ly < CHUNK_MASK:
					above_st = state[((ly + 1) << 8) | (lz << 4) | lx]
				elif c_py != null:
					above_st = c_py.state[(lz << 4) | lx]
				else:
					above_st = 0
				var above_lvl := above_st & LEVEL_MASK
				var above_solid := false if above_lvl > 0 else _is_solid_cell(Vector3i(wx, wy + 1, wz))

				var x0 := float(wx) * cs
				var x1 := x0 + cs
				var z0 := float(wz) * cs
				var z1 := z0 + cs
				var y0 := float(wy) * cs

				# Check 4 cardinal + 4 diagonal neighbors for: flat-merge eligibility, side quads, and shore foam.
				# Keep river cells (present in _baked_flow) on the smooth per-corner path so
				# sub-block levels interpolate seamlessly across chunk and level boundaries.
				var n_states: Array[int] = [0, 0, 0, 0]
				var n_levels: Array[int] = [0, 0, 0, 0]
				var n_solids: Array[bool] = [false, false, false, false]
				var n_unloaded_ocean: Array[bool] = [false, false, false, false]
				var is_sea_band: bool = infinite_sea_level_enabled and wy <= infinite_sea_level
				for dir_i in 4:
					var dx_i: int = 1 if dir_i == 0 else (-1 if dir_i == 1 else 0)
					var dz_i: int = 1 if dir_i == 2 else (-1 if dir_i == 3 else 0)
					var n_st := _sample_neighbor_state(state, lx + dx_i, ly, lz + dz_i, c_px, c_nx, c_pz, c_nz)
					var n_lvl := n_st & LEVEL_MASK
					n_states[dir_i] = n_st
					n_levels[dir_i] = n_lvl
					if n_lvl == 0:
						if _is_solid_cell(Vector3i(wx + dx_i, wy, wz + dz_i)):
							n_solids[dir_i] = true
						elif is_sea_band:
							var crosses_unloaded: bool = (
								(dir_i == 0 and lx == CHUNK_MASK and c_px == null)
								or (dir_i == 1 and lx == 0 and c_nx == null)
								or (dir_i == 2 and lz == CHUNK_MASK and c_pz == null)
								or (dir_i == 3 and lz == 0 and c_nz == null)
							)
							if crosses_unloaded:
								n_unloaded_ocean[dir_i] = true

				# Any exposed top cell (including a waterfall lip or short falling column with
				# open air above it) renders a smooth sloped top cap instead of an open hollow tube.
				var is_surface := above_lvl == 0 and not above_solid
				var cell_h := _level_height(lvl, above_lvl > 0)
				var y1 := y0 + cell_h * cs

				var can_greedy_flat := is_surface and (not is_fall) and lvl == LEVEL_SOURCE and not _baked_flow.has(Vector2i(wx, wz))
				if can_greedy_flat:
					for dir_i in 4:
						if n_unloaded_ocean[dir_i]:
							continue
						var dx_i: int = 1 if dir_i == 0 else (-1 if dir_i == 1 else 0)
						var dz_i: int = 1 if dir_i == 2 else (-1 if dir_i == 3 else 0)
						var nx := wx + dx_i
						var nz := wz + dz_i
						if (
							(n_levels[dir_i] != LEVEL_SOURCE and not n_solids[dir_i])
							or (n_states[dir_i] & FLAG_FALLING) != 0
							or _baked_flow.has(Vector2i(nx, nz))
							or _get_level(nx, wy + 1, nz) > 0
						):
							can_greedy_flat = false
							break
				if can_greedy_flat:
					for ddx: int in [-1, 1]:
						for ddz: int in [-1, 1]:
							var dnx := wx + ddx
							var dnz := wz + ddz
							var dst := _get_state(dnx, wy, dnz)
							var dlvl := dst & LEVEL_MASK
							if (
								is_sea_band
								and dlvl == 0
								and not _chunks.has(Vector3i(dnx >> 4, wy >> 4, dnz >> 4))
								and not _is_solid_cell(Vector3i(dnx, wy, dnz))
							):
								continue
							if (
								(dlvl != LEVEL_SOURCE and not _is_solid_cell(Vector3i(dnx, wy, dnz)))
								or (dst & FLAG_FALLING) != 0
								or _baked_flow.has(Vector2i(dnx, dnz))
								or _get_level(dnx, wy + 1, dnz) > 0
							):
								can_greedy_flat = false
								break
						if not can_greedy_flat:
							break

				var y00 := y1
				var y10 := y1
				var y11 := y1
				var y01 := y1
				if is_surface and not can_greedy_flat:
					y00 = _corner_surface_y(wx, wy, wz, 0, 0) * cs
					y10 = _corner_surface_y(wx, wy, wz, 1, 0) * cs
					y11 = _corner_surface_y(wx, wy, wz, 1, 1) * cs
					y01 = _corner_surface_y(wx, wy, wz, 0, 1) * cs

				# +X, -X, +Z, -Z
				for dir_i in 4:
					var n_st := n_states[dir_i]
					var n_lvl := n_levels[dir_i]

					if n_solids[dir_i]:
						# Emit shoreline edge foam strip on exposed top surface
						if _edge_material != null and is_surface:
							var fw := EDGE_FOAM_WIDTH
							var t_fw := clampf(fw / maxf(cs, 0.001), 0.0, 1.0)
							var bias := EDGE_SURFACE_OFFSET + (0.001 if dir_i >= 2 else 0.0)
							var u_span := cs * 16.0 / EDGE_FOAM_TEXTURE_WIDTH
							var eb := e_verts.size()
							if dir_i == 0: # +X
								var u0 := float(wz) * u_span
								var u1 := float(wz + 1) * u_span
								var fy_in_z0 := lerpf(y10, y00, t_fw) + bias
								var fy_out_z0 := y10 + bias
								var fy_in_z1 := lerpf(y11, y01, t_fw) + bias
								var fy_out_z1 := y11 + bias
								e_verts.append_array([Vector3(x1 - fw, fy_in_z0, z0), Vector3(x1, fy_out_z0, z0), Vector3(x1, fy_out_z1, z1), Vector3(x1 - fw, fy_in_z1, z1)])
								e_uvs.append_array([Vector2(u0, 0.0), Vector2(u0, 1.0), Vector2(u1, 1.0), Vector2(u1, 0.0)])
							elif dir_i == 1: # -X
								var u0 := float(wz) * u_span
								var u1 := float(wz + 1) * u_span
								var fy_out_z0 := y00 + bias
								var fy_in_z0 := lerpf(y00, y10, t_fw) + bias
								var fy_out_z1 := y01 + bias
								var fy_in_z1 := lerpf(y01, y11, t_fw) + bias
								e_verts.append_array([Vector3(x0, fy_out_z0, z0), Vector3(x0 + fw, fy_in_z0, z0), Vector3(x0 + fw, fy_in_z1, z1), Vector3(x0, fy_out_z1, z1)])
								e_uvs.append_array([Vector2(u0, 1.0), Vector2(u0, 0.0), Vector2(u1, 0.0), Vector2(u1, 1.0)])
							elif dir_i == 2: # +Z
								var u0 := float(wx) * u_span
								var u1 := float(wx + 1) * u_span
								var fy_in_x0 := lerpf(y01, y00, t_fw) + bias
								var fy_out_x0 := y01 + bias
								var fy_in_x1 := lerpf(y11, y10, t_fw) + bias
								var fy_out_x1 := y11 + bias
								e_verts.append_array([Vector3(x0, fy_in_x0, z1 - fw), Vector3(x1, fy_in_x1, z1 - fw), Vector3(x1, fy_out_x1, z1), Vector3(x0, fy_out_x0, z1)])
								e_uvs.append_array([Vector2(u0, 0.0), Vector2(u1, 0.0), Vector2(u1, 1.0), Vector2(u0, 1.0)])
							else: # -Z
								var u0 := float(wx) * u_span
								var u1 := float(wx + 1) * u_span
								var fy_out_x0 := y00 + bias
								var fy_in_x0 := lerpf(y00, y01, t_fw) + bias
								var fy_out_x1 := y10 + bias
								var fy_in_x1 := lerpf(y10, y11, t_fw) + bias
								e_verts.append_array([Vector3(x0, fy_out_x0, z0), Vector3(x1, fy_out_x1, z0), Vector3(x1, fy_in_x1, z0 + fw), Vector3(x0, fy_in_x0, z0 + fw)])
								e_uvs.append_array([Vector2(u0, 1.0), Vector2(u1, 1.0), Vector2(u1, 0.0), Vector2(u0, 0.0)])
							for _i in 4:
								e_normals.append(Vector3.UP)
							e_indices.append_array([eb, eb + 1, eb + 2, eb, eb + 2, eb + 3])
						continue

					# Emit side / waterfall quad toward open air or where a waterfall wall borders
					# a lower non-falling river/pool OR an angled waterfall lip (never cull against angled water).
					# Suppress open ocean curtains against unloaded/LOD neighbor chunks.
					var emit_open_side := (n_lvl == 0) and not n_unloaded_ocean[dir_i]
					var nx := wx + (1 if dir_i == 0 else (-1 if dir_i == 1 else 0))
					var nz := wz + (1 if dir_i == 2 else (-1 if dir_i == 3 else 0))
					var nb_above_l := _get_level(nx, wy + 1, nz)
					var nb_is_fall := (n_st & FLAG_FALLING) != 0
					var nb_is_mid_fall := nb_is_fall and nb_above_l > 0
					var above_is_fall := (above_st & FLAG_FALLING) != 0
					var emit_waterfall_step := (
						(not emit_open_side)
						and (is_fall or above_is_fall)
						and not nb_is_mid_fall
						and (
							(not nb_is_fall and nb_above_l == 0)
							or (above_lvl > 0 and nb_is_fall and nb_above_l == 0)
						)
					)
					if emit_open_side or emit_waterfall_step:
						# When bordering angled/sloped water or a waterfall lip, extend down to y0
						# so the vertical waterfall curtain never leaves an exposed gap underneath.
						var nb_sloped := nb_is_fall or n_lvl < LEVEL_SOURCE or _baked_flow.has(Vector2i(nx, nz))
						var sy0 := y0 if (emit_open_side or nb_sloped) else (y0 + _level_height(n_lvl, false) * cs)
						var ty0 := y1
						var ty1 := y1
						if emit_open_side or is_surface:
							if dir_i == 0:
								ty0 = y10; ty1 = y11
							elif dir_i == 1:
								ty0 = y01; ty1 = y00
							elif dir_i == 2:
								ty0 = y11; ty1 = y01
							else:
								ty0 = y00; ty1 = y10
						if maxf(ty0, ty1) - sy0 >= 0.02:
							var b0: Vector3
							var b1: Vector3
							var t1: Vector3
							var t0: Vector3
							var nrm: Vector3
							if dir_i == 0:
								nrm = Vector3(1, 0, 0)
								b0 = Vector3(x1, sy0, z0); b1 = Vector3(x1, sy0, z1)
								t1 = Vector3(x1, ty1, z1); t0 = Vector3(x1, ty0, z0)
							elif dir_i == 1:
								nrm = Vector3(-1, 0, 0)
								b0 = Vector3(x0, sy0, z1); b1 = Vector3(x0, sy0, z0)
								t1 = Vector3(x0, ty1, z0); t0 = Vector3(x0, ty0, z1)
							elif dir_i == 2:
								nrm = Vector3(0, 0, 1)
								b0 = Vector3(x1, sy0, z1); b1 = Vector3(x0, sy0, z1)
								t1 = Vector3(x0, ty1, z1); t0 = Vector3(x1, ty0, z1)
							else:
								nrm = Vector3(0, 0, -1)
								b0 = Vector3(x0, sy0, z0); b1 = Vector3(x1, sy0, z0)
								t1 = Vector3(x1, ty1, z0); t0 = Vector3(x0, ty0, z0)

							var base_v := verts.size()
							verts.append(b0)
							verts.append(b1)
							verts.append(t1)
							verts.append(t0)
							var depth_val := cell_h * cs
							for _i in 4:
								normals.append(nrm)
								uvs.append(Vector2(0.0, -2.5))
								uv2s.append(Vector2(depth_val, 1.0))
							indices.append_array([
								base_v, base_v + 1, base_v + 2,
								base_v, base_v + 2, base_v + 3,
							])

				if is_surface:
					if can_greedy_flat:
						flat_mask[mask_row | lx] = 1
					else:
						# Sloped / flowing top surface quad with smooth corners and true face normal
						var p0 := Vector3(x0, y00, z0)
						var p1 := Vector3(x1, y10, z0)
						var p2 := Vector3(x1, y11, z1)
						var p3 := Vector3(x0, y01, z1)
						var top_nrm := (p3 - p0).cross(p1 - p0)
						if top_nrm.length_squared() > 0.00001:
							top_nrm = top_nrm.normalized()
							if top_nrm.y < 0.0:
								top_nrm = -top_nrm
						else:
							top_nrm = Vector3.UP
						var flow := _compute_flow_vector(wx, wy, wz, lvl)
						var base_v := verts.size()
						verts.append(p0)
						verts.append(p1)
						verts.append(p2)
						verts.append(p3)
						var depth_val := cell_h * cs
						for _i in 4:
							normals.append(top_nrm)
							uvs.append(flow)
							uv2s.append(Vector2(depth_val, 0.0))
						indices.append_array([
							base_v, base_v + 1, base_v + 2,
							base_v, base_v + 2, base_v + 3,
						])

		# Pass 2: 2D Greedy meshing over flat source-block top mask (up to 256x fewer quads)
		var flat_y := (float(wy) + SURFACE_HEIGHT) * cs
		var flat_depth := SURFACE_HEIGHT * cs
		for lz in CHUNK_SIZE:
			var mask_row := lz << 4
			var lx := 0
			while lx < CHUNK_SIZE:
				if flat_mask[mask_row | lx] == 0:
					lx += 1
					continue
				# Expand width along X
				var w := 1
				while lx + w < CHUNK_SIZE and flat_mask[mask_row | (lx + w)] == 1:
					w += 1
				# Expand height along Z
				var h := 1
				var can_grow := true
				while lz + h < CHUNK_SIZE and can_grow:
					var next_row := (lz + h) << 4
					for k in w:
						if flat_mask[next_row | (lx + k)] == 0:
							can_grow = false
							break
					if can_grow:
						h += 1
				# Clear consumed rectangle from mask
				for dz in h:
					var r := (lz + dz) << 4
					for dx in w:
						flat_mask[r | (lx + dx)] = 0

				var gx0 := float(base.x + lx) * cs
				var gx1 := gx0 + float(w) * cs
				var gz0 := float(base.z + lz) * cs
				var gz1 := gz0 + float(h) * cs
				var base_v := verts.size()
				verts.append(Vector3(gx0, flat_y, gz0))
				verts.append(Vector3(gx1, flat_y, gz0))
				verts.append(Vector3(gx1, flat_y, gz1))
				verts.append(Vector3(gx0, flat_y, gz1))
				for _i in 4:
					normals.append(Vector3.UP)
					uvs.append(Vector2.ZERO)
					uv2s.append(Vector2(flat_depth, 0.0))
				indices.append_array([
					base_v, base_v + 1, base_v + 2,
					base_v, base_v + 2, base_v + 3,
				])
				lx += w

	if verts.is_empty():
		if chunk.mesh_instance != null and is_instance_valid(chunk.mesh_instance):
			chunk.mesh_instance.visible = false
		if chunk.edge_mesh_instance != null and is_instance_valid(chunk.edge_mesh_instance):
			chunk.edge_mesh_instance.visible = false
		return

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_TEX_UV2] = uv2s
	arrays[Mesh.ARRAY_INDEX] = indices

	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)

	if chunk.mesh_instance == null or not is_instance_valid(chunk.mesh_instance):
		chunk.mesh_instance = MeshInstance3D.new()
		chunk.mesh_instance.name = "FluidChunk_%d_%d_%d" % [chunk.key.x, chunk.key.y, chunk.key.z]
		chunk.mesh_instance.material_override = _material
		chunk.mesh_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(chunk.mesh_instance)
	chunk.mesh_instance.mesh = mesh
	chunk.mesh_instance.visible = true

	if e_verts.is_empty() or _edge_material == null:
		if chunk.edge_mesh_instance != null and is_instance_valid(chunk.edge_mesh_instance):
			chunk.edge_mesh_instance.visible = false
	else:
		var e_arrays := []
		e_arrays.resize(Mesh.ARRAY_MAX)
		e_arrays[Mesh.ARRAY_VERTEX] = e_verts
		e_arrays[Mesh.ARRAY_NORMAL] = e_normals
		e_arrays[Mesh.ARRAY_TEX_UV] = e_uvs
		e_arrays[Mesh.ARRAY_INDEX] = e_indices
		var e_mesh := ArrayMesh.new()
		e_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, e_arrays)
		if chunk.edge_mesh_instance == null or not is_instance_valid(chunk.edge_mesh_instance):
			chunk.edge_mesh_instance = MeshInstance3D.new()
			chunk.edge_mesh_instance.name = "FluidEdge_%d_%d_%d" % [chunk.key.x, chunk.key.y, chunk.key.z]
			chunk.edge_mesh_instance.material_override = _edge_material
			chunk.edge_mesh_instance.sorting_offset = RenderOrder.WATER_FOAM_SORTING_OFFSET
			chunk.edge_mesh_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			add_child(chunk.edge_mesh_instance)
		chunk.edge_mesh_instance.mesh = e_mesh
		chunk.edge_mesh_instance.visible = true


func _sample_neighbor_state(
	state: PackedByteArray,
	lx: int,
	ly: int,
	lz: int,
	c_px: FluidChunk,
	c_nx: FluidChunk,
	c_pz: FluidChunk,
	c_nz: FluidChunk
) -> int:
	if lx >= 0 and lx < CHUNK_SIZE and lz >= 0 and lz < CHUNK_SIZE:
		return state[(ly << 8) | (lz << 4) | lx]
	if lx >= CHUNK_SIZE:
		return c_px.state[(ly << 8) | (lz << 4)] if c_px != null else 0
	if lx < 0:
		return c_nx.state[(ly << 8) | (lz << 4) | CHUNK_MASK] if c_nx != null else 0
	if lz >= CHUNK_SIZE:
		return c_pz.state[(ly << 8) | lx] if c_pz != null else 0
	if lz < 0:
		return c_nz.state[(ly << 8) | (CHUNK_MASK << 4) | lx] if c_nz != null else 0
	return 0


# ---------------------------------------------------------------------------
# Tier 1: Large-Scale Ocean Mesh
# ---------------------------------------------------------------------------

func _ensure_ocean_mesh() -> void:
	if _ocean_mesh != null and is_instance_valid(_ocean_mesh):
		return
	var subdivs := 32
	var size := ocean_radius * 2.0
	var step := size / float(subdivs)

	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var indices := PackedInt32Array()

	for iz in range(subdivs + 1):
		for ix in range(subdivs + 1):
			var px := -ocean_radius + float(ix) * step
			var pz := -ocean_radius + float(iz) * step
			verts.append(Vector3(px, 0.0, pz))
			normals.append(Vector3.UP)
			uvs.append(ocean_flow)
			uv2s.append(Vector2(8.0, 2.0))

	var stride := subdivs + 1
	for iz in subdivs:
		for ix in subdivs:
			var i0 := iz * stride + ix
			var i1 := i0 + 1
			var i2 := i0 + stride + 1
			var i3 := i0 + stride
			indices.append_array([i0, i1, i2, i0, i2, i3])

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_TEX_UV2] = uv2s
	arrays[Mesh.ARRAY_INDEX] = indices

	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)

	_ocean_mesh = MeshInstance3D.new()
	_ocean_mesh.name = "OceanSurface"
	_ocean_mesh.mesh = mesh
	_ocean_mesh.material_override = _material
	_ocean_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_ocean_mesh)


func _update_ocean_position() -> void:
	if _ocean_mesh == null:
		return
	var focus := _get_camera_or_player_pos()
	var snap := maxf(cell_size * 4.0, 4.0)
	var sx := floorf(focus.x / snap) * snap
	var sz := floorf(focus.z / snap) * snap
	if Vector2(sx, sz) != _ocean_last_snap:
		_ocean_last_snap = Vector2(sx, sz)
		_ocean_mesh.global_position = Vector3(sx, ocean_level, sz)


# ---------------------------------------------------------------------------
# 2D Local Wake & Ripple Buffer (Wakes-Mod Style Wave Solver -> GPU Texture)
# ---------------------------------------------------------------------------

func _init_wake_buffer() -> void:
	var count := WAKE_GRID_SIZE * WAKE_GRID_SIZE
	_wave_curr.resize(count)
	_wave_prev.resize(count)
	_wave_next.resize(count)
	_wake_solid.resize(count)
	_wake_solid.fill(0)
	_wake_bytes.resize(count)
	_wake_bytes.fill(128)
	_wake_image = Image.create_from_data(
		WAKE_GRID_SIZE, WAKE_GRID_SIZE, false, Image.FORMAT_L8, _wake_bytes
	)
	_wake_texture = ImageTexture.create_from_image(_wake_image)
	if _material != null:
		_material.set_shader_parameter("wake_texture", _wake_texture)


func _recenter_wake_grid() -> void:
	var focus := _get_camera_or_player_pos()
	var sample_y := int(floor(focus.y / cell_size))
	var w_sample := sample_water(focus)
	if w_sample.is_empty():
		w_sample = sample_water(Vector3(focus.x, focus.y - 2.0, focus.z))
	if w_sample.is_empty() and is_inside_tree():
		var player := get_tree().get_first_node_in_group("player") as Node3D
		if player != null:
			w_sample = sample_water(player.global_position)
	if not w_sample.is_empty():
		sample_y = int(floor((float(w_sample.get("surface_y", focus.y)) - 0.1) / cell_size))
	elif ocean_enabled:
		sample_y = int(floor(ocean_level / cell_size))

	var half_span := float(WAKE_GRID_SIZE) * WAKE_CELL_SIZE * 0.5
	var new_origin := Vector2(
		floorf((focus.x - half_span) / WAKE_CELL_SIZE) * WAKE_CELL_SIZE,
		floorf((focus.z - half_span) / WAKE_CELL_SIZE) * WAKE_CELL_SIZE
	)
	if not _wake_initialized:
		_wake_origin = new_origin
		_wake_initialized = true
		_refresh_wake_solids(sample_y)
		return

	var delta_cells := Vector2i(
		int(round((new_origin.x - _wake_origin.x) / WAKE_CELL_SIZE)),
		int(round((new_origin.y - _wake_origin.y) / WAKE_CELL_SIZE))
	)
	# Shift existing wave field when camera moves >= 8 wake cells (1.0 m) so wakes never pop/vanish
	if absi(delta_cells.x) >= 8 or absi(delta_cells.y) >= 8:
		var w := WAKE_GRID_SIZE
		if absi(delta_cells.x) >= w or absi(delta_cells.y) >= w:
			_wave_curr.fill(0.0)
			_wave_prev.fill(0.0)
			_wave_next.fill(0.0)
		else:
			var new_curr := PackedFloat32Array()
			var new_prev := PackedFloat32Array()
			new_curr.resize(w * w)
			new_prev.resize(w * w)
			for iz in w:
				var src_z := iz + delta_cells.y
				if src_z < 0 or src_z >= w:
					continue
				var dst_row := iz * w
				var src_row := src_z * w
				for ix in w:
					var src_x := ix + delta_cells.x
					if src_x < 0 or src_x >= w:
						continue
					new_curr[dst_row + ix] = _wave_curr[src_row + src_x]
					new_prev[dst_row + ix] = _wave_prev[src_row + src_x]
			_wave_curr = new_curr
			_wave_prev = new_prev
		_wake_origin = new_origin
		_refresh_wake_solids(sample_y)
	elif sample_y != _wake_solid_y:
		_refresh_wake_solids(sample_y)


func _refresh_wake_solids(sample_y: int) -> void:
	_wake_solid_y = sample_y
	_wake_solids_dirty = false
	if _grid == null or not is_instance_valid(_grid):
		_wake_solid.fill(0)
		return
	var w := WAKE_GRID_SIZE
	var cells_per_block := maxi(1, int(round(cell_size / WAKE_CELL_SIZE)))
	# Check once per world block and fill the corresponding wake sub-cells
	var bx_min := int(floor(_wake_origin.x / cell_size))
	var bz_min := int(floor(_wake_origin.y / cell_size))
	var span_blocks := int(ceil(float(w) * WAKE_CELL_SIZE / cell_size)) + 1
	_wake_solid.fill(0)
	for dbz in span_blocks:
		var wz := bz_min + dbz
		var iz0 := maxi(0, int(floor((float(wz) * cell_size - _wake_origin.y) / WAKE_CELL_SIZE)))
		var iz1 := mini(w - 1, iz0 + cells_per_block - 1)
		for dbx in span_blocks:
			var wx := bx_min + dbx
			if not _is_solid_cell(Vector3i(wx, sample_y, wz)):
				continue
			var ix0 := maxi(0, int(floor((float(wx) * cell_size - _wake_origin.x) / WAKE_CELL_SIZE)))
			var ix1 := mini(w - 1, ix0 + cells_per_block - 1)
			for iz in range(iz0, iz1 + 1):
				var row := iz * w
				for ix in range(ix0, ix1 + 1):
					_wake_solid[row + ix] = 1


func _inject_entity_wakes() -> void:
	var bodies := _collect_water_bodies()
	for node in bodies:
		if not is_instance_valid(node) or not (node is Node3D):
			continue
		var pos := (node as Node3D).global_position
		var probe := pos if node is RigidBody3D else pos + Vector3.UP * 0.25
		var sample := sample_water(probe)
		var id: int = (node as Node).get_instance_id()
		if sample.is_empty():
			_entity_last_pos.erase(id)
			_entity_air_y[id] = maxf(float(_entity_air_y.get(id, pos.y)), pos.y)
			continue

		var surface_y := float(sample.get("surface_y", pos.y))
		var water_depth := float(sample.get("depth", 1.0))
		var shape_info := _inspect_body_footprint(node as Node3D)
		var footprint: Vector2 = shape_info["footprint"]
		var squareness: float = float(shape_info["squareness"])
		var mass_val: float = float(shape_info["mass"])
		var yaw: float = float(shape_info["yaw"])
		var u_dir: Vector2 = shape_info["u_dir"]
		var v_dir: Vector2 = shape_info["v_dir"]
		var center_xz: Vector2 = shape_info["center_xz"]
		var entity_radius := maxf(footprint.x, footprint.y)

		# Water-entry splash detection (dynamic collision-shaped Particular crown + Wakes ring)
		if not _entity_last_pos.has(id):
			_entity_last_pos[id] = pos
			var fall_h := maxf(0.0, float(_entity_air_y.get(id, pos.y)) - pos.y)
			_entity_air_y.erase(id)
			var vel3 := Vector3.ZERO
			if node is CharacterBody3D:
				vel3 = (node as CharacterBody3D).velocity
			elif node is RigidBody3D:
				vel3 = (node as RigidBody3D).linear_velocity
			var impact_vy := maxf(0.0, -vel3.y)
			var mass_factor := clampf(pow(mass_val / 65.0, 0.25), 0.65, 1.85)
			var energy := clampf((0.50 + fall_h * 0.35 + impact_vy * 0.22) * mass_factor, 0.45, 3.0)
			# Project horizontal velocity directly onto splash-local (u_dir, v_dir)
			var vel_xz := Vector2(vel3.x, vel3.z)
			var entry_lean := Vector2(vel_xz.dot(u_dir), vel_xz.dot(v_dir)) * 0.14
			if entry_lean.length() > 1.0:
				entry_lean = entry_lean.normalized()
			var entry_pos := Vector3(center_xz.x, surface_y, center_xz.y)
			_inject_wake_ring(entry_pos, entity_radius * (1.1 + energy * 0.28), clampf(0.22 * energy, 0.16, 0.48))
			spawn_splash(entry_pos, energy, entity_radius, {
				"footprint": footprint,
				"squareness": squareness,
				"yaw": yaw,
				"entry_lean": entry_lean,
				"depth": water_depth,
				"mass_factor": mass_factor,
			})
			continue

		var prev_pos: Vector3 = _entity_last_pos[id]
		_entity_last_pos[id] = pos
		_entity_air_y.erase(id)
		var horiz := Vector2(pos.x - prev_pos.x, pos.z - prev_pos.z)
		var moved := horiz.length()
		if moved > 0.02:
			# Line-swept Kelvin V-wake trail sized to the entity's actual width
			var wake_strength := clampf(0.14 + moved * 1.65, 0.14, 0.46)
			_inject_wake_segment(prev_pos, pos, clampf(entity_radius * 0.9, 0.25, 2.2), wake_strength)
			if moved > 0.22 and randf() < 0.35:
				_spawn_droplet_burst(Vector3(pos.x, surface_y, pos.z), 0.35)
		elif node is CharacterBody3D and float(sample.get("submerged", 0.0)) > 0.3:
			if randf() < 0.22:
				_inject_wake_ring(Vector3(pos.x, surface_y, pos.z), clampf(entity_radius * 0.9, 0.3, 1.2), 0.12)


func _collect_water_bodies() -> Array:
	var tree := get_tree()
	if tree == null:
		return []
	var out: Array = []
	var seen: Dictionary = {}
	for group_name: String in ["player", "npc", "sublevels", "buoyant"]:
		for n in tree.get_nodes_in_group(group_name):
			if is_instance_valid(n):
				if n is SubLevel and (n as SubLevel).freeze:
					continue
				var id: int = (n as Node).get_instance_id()
				if not seen.has(id):
					seen[id] = true
					out.append(n)
	var scene := tree.current_scene
	if scene != null:
		for child in scene.get_children():
			if child is RigidBody3D:
				if child is SubLevel and (child as SubLevel).freeze:
					continue
				var id: int = child.get_instance_id()
				if not seen.has(id):
					seen[id] = true
					out.append(child)
	return out


func _inject_wake_segment(a: Vector3, b: Vector3, radius: float, strength: float) -> void:
	var dist := Vector2(b.x - a.x, b.z - a.z).length()
	var steps := clampi(int(ceil(dist / maxf(WAKE_CELL_SIZE * 1.5, 0.1))), 1, 8)
	var per_step := strength / sqrt(float(steps))
	for i in range(1, steps + 1):
		var t := float(i) / float(steps)
		_inject_wake_brush(a.lerp(b, t), radius, per_step)


func _inject_wake_ring(world_pos: Vector3, radius: float, strength: float) -> void:
	# Crisp center depression + outer crest ring (classic Wakes splash signature)
	_inject_wake_brush(world_pos, radius * 0.55, strength)
	var fx := (world_pos.x - _wake_origin.x) / WAKE_CELL_SIZE - 0.5
	var fz := (world_pos.z - _wake_origin.y) / WAKE_CELL_SIZE - 0.5
	var outer_r := radius * 1.15
	var sr := outer_r / WAKE_CELL_SIZE
	var x0 := maxi(1, int(floor(fx - sr)))
	var x1 := mini(WAKE_GRID_SIZE - 2, int(ceil(fx + sr)))
	var z0 := maxi(1, int(floor(fz - sr)))
	var z1 := mini(WAKE_GRID_SIZE - 2, int(ceil(fz + sr)))
	var inner_r := radius * 0.60
	for iz in range(z0, z1 + 1):
		var dz := (float(iz) - fz) * WAKE_CELL_SIZE
		var row := iz * WAKE_GRID_SIZE
		for ix in range(x0, x1 + 1):
			var idx := row + ix
			if _wake_solid[idx] != 0:
				continue
			var dx := (float(ix) - fx) * WAKE_CELL_SIZE
			var d := sqrt(dx * dx + dz * dz)
			if d < inner_r or d > outer_r:
				continue
			var ring_t := 1.0 - absf((d - (inner_r + outer_r) * 0.5) / maxf((outer_r - inner_r) * 0.5, 0.01))
			_wave_curr[idx] = clampf(_wave_curr[idx] + strength * 0.65 * ring_t, -0.5, 0.5)
			_wave_active = true


func _inject_wake_brush(world_pos: Vector3, radius: float, strength: float) -> void:
	var fx := (world_pos.x - _wake_origin.x) / WAKE_CELL_SIZE - 0.5
	var fz := (world_pos.z - _wake_origin.y) / WAKE_CELL_SIZE - 0.5
	var sr := radius / WAKE_CELL_SIZE
	var x0 := maxi(1, int(floor(fx - sr)))
	var x1 := mini(WAKE_GRID_SIZE - 2, int(ceil(fx + sr)))
	var z0 := maxi(1, int(floor(fz - sr)))
	var z1 := mini(WAKE_GRID_SIZE - 2, int(ceil(fz + sr)))
	var r_sq := radius * radius

	for iz in range(z0, z1 + 1):
		var dz := (float(iz) - fz) * WAKE_CELL_SIZE
		var row := iz * WAKE_GRID_SIZE
		for ix in range(x0, x1 + 1):
			var idx := row + ix
			if _wake_solid[idx] != 0:
				continue
			var dx := (float(ix) - fx) * WAKE_CELL_SIZE
			var d_sq := dx * dx + dz * dz
			if d_sq > r_sq:
				continue
			var falloff := 1.0 - d_sq / maxf(r_sq, 0.0001)
			_wave_curr[idx] = clampf(_wave_curr[idx] - strength * falloff, -0.5, 0.5)
			_wave_prev[idx] = clampf(_wave_prev[idx] - strength * 0.5 * falloff, -0.5, 0.5)
			_wave_active = true


func _step_waves() -> void:
	if not _wave_active:
		return
	var w := WAKE_GRID_SIZE
	var courant := wave_speed * WAVE_STEP_INTERVAL / WAKE_CELL_SIZE
	var c2 := minf(courant * courant, 0.42)
	var max_amp := 0.0
	var solid := _wake_solid

	for iz in range(1, w - 1):
		var row := iz * w
		for ix in range(1, w - 1):
			var idx := row + ix
			if solid[idx] != 0:
				_wave_next[idx] = 0.0
				continue
			var lap := (
				_wave_curr[idx - 1]
				+ _wave_curr[idx + 1]
				+ _wave_curr[idx - w]
				+ _wave_curr[idx + w]
				- 4.0 * _wave_curr[idx]
			)
			var nv := (2.0 * _wave_curr[idx] - _wave_prev[idx] + c2 * lap) * wave_damping
			_wave_next[idx] = nv
			var av := absf(nv)
			if av > max_amp:
				max_amp = av

	var tmp := _wave_prev
	_wave_prev = _wave_curr
	_wave_curr = _wave_next
	_wave_next = tmp
	if max_amp < 0.002:
		_wave_active = false
		_wake_needs_clear_upload = true
		_wave_curr.fill(0.0)
		_wave_prev.fill(0.0)


func _upload_wake_texture() -> void:
	if (not _wave_active and not _wake_needs_clear_upload) or _wake_image == null or _wake_texture == null or _material == null:
		return
	_wake_needs_clear_upload = false
	var count := WAKE_GRID_SIZE * WAKE_GRID_SIZE
	for i in count:
		_wake_bytes[i] = clampi(int((_wave_curr[i] * 0.5 + 0.5) * 255.0), 0, 255)
	_wake_image.set_data(
		WAKE_GRID_SIZE, WAKE_GRID_SIZE, false, Image.FORMAT_L8, _wake_bytes
	)
	_wake_texture.update(_wake_image)
	var inv_span := 1.0 / (float(WAKE_GRID_SIZE) * WAKE_CELL_SIZE)
	_material.set_shader_parameter(
		"wake_bounds",
		Vector4(_wake_origin.x, _wake_origin.y, inv_span, inv_span)
	)


# ---------------------------------------------------------------------------
# Helpers & Signals
# ---------------------------------------------------------------------------

func _level_height(lvl: int, covered_or_falling: bool) -> float:
	if lvl <= 0:
		return 0.0
	if covered_or_falling:
		return 1.0
	if lvl >= LEVEL_SOURCE:
		return SURFACE_HEIGHT
	return float(lvl) * (SURFACE_HEIGHT / float(LEVEL_SOURCE))


func _compute_flow_vector(wx: int, wy: int, wz: int, lvl: int) -> Vector2:
	var baked: Variant = _baked_flow.get(Vector2i(wx, wz), null)
	if baked is Vector2 and (baked as Vector2).length_squared() > 0.0001:
		return baked as Vector2
	if lvl == LEVEL_SOURCE:
		# Sources only push toward adjacent lower flowing cells
		var fx := 0.0
		var fz := 0.0
		var ep := _get_level(wx + 1, wy, wz)
		var en := _get_level(wx - 1, wy, wz)
		var sp := _get_level(wx, wy, wz + 1)
		var sn := _get_level(wx, wy, wz - 1)
		if ep > 0 and ep < LEVEL_SOURCE:
			fx += 1.0
		if en > 0 and en < LEVEL_SOURCE:
			fx -= 1.0
		if sp > 0 and sp < LEVEL_SOURCE:
			fz += 1.0
		if sn > 0 and sn < LEVEL_SOURCE:
			fz -= 1.0
		return Vector2(fx, fz) * 0.6

	var gx := 0.0
	var gz := 0.0
	var l_px := _get_level(wx + 1, wy, wz)
	var l_nx := _get_level(wx - 1, wy, wz)
	var l_pz := _get_level(wx, wy, wz + 1)
	var l_nz := _get_level(wx, wy, wz - 1)
	if l_px > 0:
		gx += float(lvl - l_px)
	elif not _is_solid_cell(Vector3i(wx + 1, wy, wz)):
		gx += float(lvl) * 0.5
	if l_nx > 0:
		gx -= float(lvl - l_nx)
	elif not _is_solid_cell(Vector3i(wx - 1, wy, wz)):
		gx -= float(lvl) * 0.5
	if l_pz > 0:
		gz += float(lvl - l_pz)
	elif not _is_solid_cell(Vector3i(wx, wy, wz + 1)):
		gz += float(lvl) * 0.5
	if l_nz > 0:
		gz -= float(lvl - l_nz)
	elif not _is_solid_cell(Vector3i(wx, wy, wz - 1)):
		gz -= float(lvl) * 0.5
	var v := Vector2(gx, gz)
	if v.length_squared() > 0.001:
		return v.normalized() * 1.4
	return Vector2.ZERO


func _world_to_cell(world_pos: Vector3) -> Vector3i:
	return Vector3i(
		int(floor(world_pos.x / cell_size)),
		int(floor(world_pos.y / cell_size)),
		int(floor(world_pos.z / cell_size))
	)


func _cell_to_chunk(cell: Vector3i) -> Vector3i:
	return Vector3i(
		cell.x >> 4,
		cell.y >> 4,
		cell.z >> 4
	)


func _local_index(cell: Vector3i) -> int:
	return ((cell.y & CHUNK_MASK) << 8) | ((cell.z & CHUNK_MASK) << 4) | (cell.x & CHUNK_MASK)


func _is_solid_cell(cell: Vector3i) -> bool:
	if _grid == null or not is_instance_valid(_grid):
		return false
	var center := Vector3(
		(float(cell.x) + 0.5) * cell_size,
		(float(cell.y) + 0.5) * cell_size,
		(float(cell.z) + 0.5) * cell_size
	)
	var world_solid: bool = (
		bool(_grid.has_block(cell))
		if is_equal_approx(cell_size, 1.0)
		else bool(_grid.has_block(_grid.world_to_cell(center)))
	)
	if world_solid:
		return true
	if SubLevel.live_count > 0 and is_inside_tree():
		return VoxelCellHost.is_world_point_in_sublevel(get_tree(), center)
	return false


func _get_state(wx: int, wy: int, wz: int) -> int:
	var ck := Vector3i(wx >> 4, wy >> 4, wz >> 4)
	var chunk: FluidChunk = _chunks.get(ck)
	if chunk == null:
		return 0
	return chunk.state[((wy & CHUNK_MASK) << 8) | ((wz & CHUNK_MASK) << 4) | (wx & CHUNK_MASK)]


func _get_level(wx: int, wy: int, wz: int) -> int:
	return _get_state(wx, wy, wz) & LEVEL_MASK


func _set_state(wx: int, wy: int, wz: int, new_state: int, schedule: bool) -> bool:
	var ck := Vector3i(wx >> 4, wy >> 4, wz >> 4)
	var chunk: FluidChunk = _chunks.get(ck)
	if chunk == null:
		if new_state == 0:
			return false
		chunk = FluidChunk.new(ck)
		_register_chunk(ck, chunk)

	var lx := wx & CHUNK_MASK
	var ly := wy & CHUNK_MASK
	var lz := wz & CHUNK_MASK
	var idx := (ly << 8) | (lz << 4) | lx
	var old_state := chunk.state[idx]
	if old_state == new_state:
		return false

	chunk.state[idx] = new_state
	if old_state == 0 and new_state != 0:
		chunk.wet_count += 1
		if ly < chunk.min_ly:
			chunk.min_ly = ly
		if ly > chunk.max_ly:
			chunk.max_ly = ly
	elif old_state != 0 and new_state == 0:
		chunk.wet_count = maxi(0, chunk.wet_count - 1)

	_queue_mesh_rebuild(ck)
	# Also rebuild adjacent chunk meshes (including diagonal corners) when editing a boundary cell
	var dx_b := -1 if lx == 0 else (1 if lx == CHUNK_MASK else 0)
	var dz_b := -1 if lz == 0 else (1 if lz == CHUNK_MASK else 0)
	if dx_b != 0:
		_queue_mesh_rebuild(ck + Vector3i(dx_b, 0, 0))
	if dz_b != 0:
		_queue_mesh_rebuild(ck + Vector3i(0, 0, dz_b))
	if dx_b != 0 and dz_b != 0:
		_queue_mesh_rebuild(ck + Vector3i(dx_b, 0, dz_b))
	if ly == 0:
		_queue_mesh_rebuild(ck + Vector3i(0, -1, 0))
	elif ly == CHUNK_MASK:
		_queue_mesh_rebuild(ck + Vector3i(0, 1, 0))

	if schedule:
		_schedule_with_neighbors(Vector3i(wx, wy, wz))
	return true


func _corner_surface_y(wx: int, wy: int, wz: int, cx: int, cz: int) -> float:
	var sum := 0.0
	var count := 0
	for dz: int in [-1, 0]:
		for dx: int in [-1, 0]:
			var sx: int = wx + cx + dx
			var sz: int = wz + cz + dz
			var st := _get_state(sx, wy, sz)
			var sl := st & LEVEL_MASK
			if sl > 0:
				var nb_fall := (st & FLAG_FALLING) != 0
				var above_st := _get_state(sx, wy + 1, sz)
				var above_l := above_st & LEVEL_MASK
				if above_l > 0:
					# Tall waterfall column next to a plunge pool: do not pull the pool upward.
					if nb_fall or (above_st & FLAG_FALLING) != 0 or _get_level(sx, wy + 2, sz) > 0:
						continue
					# Gentle 1-block river ramp: bridge smoothly to the cell 1 block above.
					sum += float(wy + 1) + _level_height(above_l, false)
					count += 1
				elif nb_fall:
					# Top lip of a waterfall: slope DOWN toward wy (or low flow height), never UP to wy+1.
					var below_fall := (_get_state(sx, wy - 1, sz) & FLAG_FALLING) != 0
					sum += float(wy) if below_fall else (float(wy) + _level_height(1, false))
					count += 1
				else:
					sum += float(wy) + _level_height(sl, false)
					count += 1
			elif not _is_solid_cell(Vector3i(sx, wy, sz)):
				var below_st := _get_state(sx, wy - 1, sz)
				var below_l := below_st & LEVEL_MASK
				if below_l > 0:
					if (below_st & FLAG_FALLING) != 0:
						sum += float(wy)
					else:
						sum += float(wy - 1) + _level_height(below_l, false)
					count += 1
	if count == 0:
		return float(wy) + SURFACE_HEIGHT
	return sum / float(count)


func _queue_mesh_rebuild(chunk_key: Vector3i) -> void:
	var chunk: FluidChunk = _chunks.get(chunk_key)
	if chunk != null and not chunk.dirty_mesh:
		chunk.dirty_mesh = true
		_dirty_chunks.append(chunk_key)


func _on_blocks_changed(cells: Array[Vector3i], _item: int = -1) -> void:
	for cell: Vector3i in cells:
		_on_block_changed(cell, _item)


func _on_block_changed(cell: Vector3i, _item: int = -1, _orientation: int = 0) -> void:
	var fluid_cell: Vector3i
	if is_equal_approx(cell_size, 1.0):
		fluid_cell = cell
	else:
		var world_pos := Vector3(float(cell.x) + 0.5, float(cell.y) + 0.5, float(cell.z) + 0.5)
		fluid_cell = _world_to_cell(world_pos)

	# If a solid block was placed inside water, clear that water cell
	if _is_solid_cell(fluid_cell) and _get_level(fluid_cell.x, fluid_cell.y, fluid_cell.z) > 0:
		_set_state(fluid_cell.x, fluid_cell.y, fluid_cell.z, LEVEL_EMPTY, true)
	else:
		# Schedule only the edited cell and its 6 direct neighbors (0 chunk-wide rescans!)
		_schedule_with_neighbors(fluid_cell)
		# Rebuild mesh of any touched chunk that contains water (for shoreline foam / exposed sides)
		var ck := _cell_to_chunk(fluid_cell)
		_queue_mesh_rebuild(ck)
		for d: Vector3i in NEIGHBOR_6:
			var nck := _cell_to_chunk(fluid_cell + d)
			if nck != ck:
				_queue_mesh_rebuild(nck)
	if _wake_initialized and fluid_cell.y == _wake_solid_y:
		_wake_solids_dirty = true


func _inject_ambient_ripple() -> void:
	var focus := _get_camera_or_player_pos()
	var rx := focus.x + randf_range(-10.0, 10.0)
	var rz := focus.z + randf_range(-10.0, 10.0)
	var p := Vector3(rx, focus.y, rz)
	if not sample_water(p).is_empty() or ocean_enabled:
		_inject_wake_brush(p, 0.45, 0.08)


func _get_camera_or_player_pos() -> Vector3:
	var tree := get_tree()
	if tree == null:
		return Vector3.ZERO
	var vp := get_viewport()
	if vp != null:
		var cam := vp.get_camera_3d()
		if cam != null:
			return cam.global_position
	var player := tree.get_first_node_in_group("player") as Node3D
	return player.global_position if player != null else Vector3.ZERO


func _make_material() -> ShaderMaterial:
	var shader := load(SHADER_PATH) as Shader
	var mat := ShaderMaterial.new()
	mat.shader = shader
	mat.render_priority = RenderOrder.WORLD_TRANSPARENT
	return mat


func _make_edge_material() -> ShaderMaterial:
	var shader := ResourceLoader.load(EDGE_SHADER_PATH) as Shader
	var tex := ResourceLoader.load(EDGE_FOAM_TEXTURE_PATH) as Texture2D
	if shader == null or tex == null:
		return null
	var mat := ShaderMaterial.new()
	mat.shader = shader
	mat.render_priority = RenderOrder.WORLD_TRANSPARENT
	mat.set_shader_parameter("foam_texture", tex)
	mat.set_shader_parameter("texture_width", EDGE_FOAM_TEXTURE_WIDTH)
	mat.set_shader_parameter("scroll_speed", 3.0)
	return mat


func _init_underwater_overlay() -> void:
	var shader := ResourceLoader.load(UNDERWATER_SHADER_PATH) as Shader
	if shader == null:
		return
	_underwater_material = ShaderMaterial.new()
	_underwater_material.shader = shader
	_underwater_layer = CanvasLayer.new()
	_underwater_layer.name = "UnderwaterOverlay"
	_underwater_layer.layer = 10
	_underwater_rect = ColorRect.new()
	_underwater_rect.name = "UnderwaterTint"
	_underwater_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	_underwater_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_underwater_rect.material = _underwater_material
	_underwater_rect.visible = false
	_underwater_layer.add_child(_underwater_rect)
	add_child(_underwater_layer)

	var c_shader := ResourceLoader.load(UNDERWATER_CAUSTICS_SHADER_PATH) as Shader
	if c_shader != null:
		_caustics_material = ShaderMaterial.new()
		_caustics_material.shader = c_shader
		_caustics_material.render_priority = RenderOrder.UNDERWATER_CAUSTICS
		var q := QuadMesh.new()
		q.size = Vector2(2.0, 2.0)
		q.flip_faces = true
		_caustics_quad = MeshInstance3D.new()
		_caustics_quad.name = "UnderwaterCausticsQuad"
		_caustics_quad.mesh = q
		_caustics_quad.material_override = _caustics_material
		_caustics_quad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_caustics_quad.extra_cull_margin = 16384.0
		_caustics_quad.visible = false
		add_child(_caustics_quad)


func _hide_underwater_fx() -> void:
	if _material != null:
		_material.set_shader_parameter("camera_underwater", false)
	if _underwater_rect != null:
		_underwater_rect.visible = false
	if _underwater_material != null:
		_underwater_material.set_shader_parameter("water_active", false)
	if _caustics_quad != null and is_instance_valid(_caustics_quad):
		_caustics_quad.visible = false


func _update_underwater_overlay() -> void:
	if _underwater_material == null or _underwater_rect == null:
		return
	var vp := get_viewport()
	var cam := vp.get_camera_3d() if vp != null else null
	if cam == null:
		_hide_underwater_fx()
		return
	var cam_pos := cam.global_position
	var sample := sample_water(cam_pos)
	if sample.is_empty():
		sample = sample_water(cam_pos - Vector3.UP * 0.4)
	if sample.is_empty():
		_hide_underwater_fx()
		return
	var surface_y := float(sample.get("surface_y", cam_pos.y))
	if cam_pos.y > surface_y + 0.35:
		_hide_underwater_fx()
		return
	var vp_size := vp.get_visible_rect().size
	var aspect := vp_size.x / maxf(vp_size.y, 1.0)
	var cam_basis := cam.global_transform.basis
	_underwater_rect.visible = true
	if _material != null:
		_material.set_shader_parameter("camera_underwater", cam_pos.y < surface_y)
	_underwater_material.set_shader_parameter("water_active", true)
	_underwater_material.set_shader_parameter("water_surface_y", surface_y)
	if _caustics_quad != null and is_instance_valid(_caustics_quad) and _caustics_material != null:
		_caustics_quad.global_position = cam_pos
		_caustics_quad.visible = true
		_caustics_material.set_shader_parameter("water_surface_y", surface_y)
	_underwater_material.set_shader_parameter("cam_pos", cam_pos)
	_underwater_material.set_shader_parameter("cam_right", cam_basis.x)
	_underwater_material.set_shader_parameter("cam_up", cam_basis.y)
	_underwater_material.set_shader_parameter("cam_forward", -cam_basis.z)
	_underwater_material.set_shader_parameter("cam_fov_y", cam.fov)
	_underwater_material.set_shader_parameter("cam_aspect", aspect)
	_underwater_material.set_shader_parameter("cam_near", cam.near)


func _create_splash_pool() -> void:
	var splash_tex := ResourceLoader.load(SPLASH_TEXTURE_PATH) as Texture2D
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_PER_VERTEX
	mat.diffuse_mode = BaseMaterial3D.DIFFUSE_LAMBERT
	mat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
	mat.alpha_scissor_threshold = 0.25
	mat.render_priority = RenderOrder.WORLD_TRANSPARENT
	mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
	mat.vertex_color_use_as_albedo = true
	if splash_tex != null:
		mat.albedo_texture = splash_tex
	mat.albedo_color = Color(0.76, 0.89, 0.96, 1.0)

	var quad := QuadMesh.new()
	quad.size = Vector2(0.16, 0.16)
	quad.material = mat

	for i in SPLASH_POOL_SIZE:
		var p := CPUParticles3D.new()
		p.name = "Splash_%d" % i
		p.one_shot = true
		p.explosiveness = 0.92
		p.lifetime = 0.50
		p.amount = 12
		p.direction = Vector3.UP
		p.spread = 48.0
		p.initial_velocity_min = 2.0
		p.initial_velocity_max = 4.6
		p.gravity = Vector3(0.0, -13.0, 0.0)
		p.scale_amount_min = 0.65
		p.scale_amount_max = 1.35
		p.emitting = false
		p.mesh = quad
		add_child(p)
		_splash_pool.append(p)


func _spawn_droplet_burst(world_pos: Vector3, strength: float = 0.5) -> void:
	if _splash_pool.is_empty():
		return
	var particles: CPUParticles3D = _splash_pool[_splash_cursor]
	_splash_cursor = (_splash_cursor + 1) % _splash_pool.size()
	particles.global_position = world_pos + Vector3.UP * 0.05
	particles.amount = clampi(int(3.0 + strength * 6.0), 3, 10)
	particles.initial_velocity_min = 1.1
	particles.initial_velocity_max = 2.4
	particles.restart()
	particles.emitting = true


# ---------------------------------------------------------------------------
# Particular-Style Procedural Semi-3D Splash Crown Pool (Shape & Physics Driven)
# ---------------------------------------------------------------------------

func _get_cached_body_shapes(node: Node3D) -> Array:
	var id: int = node.get_instance_id()
	if _entity_shape_cache.has(id):
		return _entity_shape_cache[id]

	var entries: Array = []
	for child in node.find_children("*", "CollisionShape3D", true, false):
		var cs := child as CollisionShape3D
		if cs == null or cs.disabled or cs.shape == null:
			continue
		var shape := cs.shape
		var half_size := Vector3(0.35, 0.35, 0.35)
		var sq := 0.0
		if shape is BoxShape3D:
			half_size = (shape as BoxShape3D).size * 0.5
			sq = 1.0
		elif shape is SphereShape3D:
			var r: float = (shape as SphereShape3D).radius
			half_size = Vector3(r, r, r)
			sq = 0.0
		elif shape is CapsuleShape3D:
			var cap := shape as CapsuleShape3D
			half_size = Vector3(cap.radius, cap.height * 0.5, cap.radius)
			sq = 0.0
		elif shape is CylinderShape3D:
			var cyl := shape as CylinderShape3D
			half_size = Vector3(cyl.radius, cyl.height * 0.5, cyl.radius)
			sq = 0.0
		else:
			var dbg := shape.get_debug_mesh()
			if dbg != null:
				half_size = (dbg.get_aabb().size * 0.5).max(Vector3(0.2, 0.2, 0.2))
				sq = 0.5
		entries.append({
			"node": cs,
			"half_size": half_size,
			"squareness": sq,
		})
	_entity_shape_cache[id] = entries
	return entries


func _inspect_body_footprint(node: Node3D) -> Dictionary:
	var entries := _get_cached_body_shapes(node)
	var pos := node.global_position
	var mass_val := 65.0
	if node is RigidBody3D:
		mass_val = maxf((node as RigidBody3D).mass, 1.0)
	elif node.is_in_group("sublevels"):
		mass_val = 280.0

	# Collect world-space projected half-axes from all valid CollisionShape3D children
	var valid_shapes: Array = []
	var best_axis := Vector2(1.0, 0.0)
	var best_axis_len_sq := 0.0
	var sq_accum := 0.0
	var sq_weight := 0.0

	for entry: Dictionary in entries:
		var cs_var: Variant = entry["node"]
		if not is_instance_valid(cs_var):
			continue
		var cs := cs_var as CollisionShape3D
		if cs == null or cs.disabled:
			continue
		var hs: Vector3 = entry["half_size"]
		var sq: float = float(entry["squareness"])
		var gb: Basis = cs.global_basis
		var ax := Vector2(gb.x.x * hs.x, gb.x.z * hs.x)
		var ay := Vector2(gb.y.x * hs.y, gb.y.z * hs.y)
		var az := Vector2(gb.z.x * hs.z, gb.z.z * hs.z)

		# Pick the longest projected horizontal axis so non-square boxes align cleanly
		# even when child CollisionShape3D is rotated or the body tumbles in 3D.
		for a: Vector2 in [ax, ay, az]:
			var lsq := a.length_squared()
			if lsq > best_axis_len_sq:
				best_axis_len_sq = lsq
				best_axis = a

		var area := maxf(ax.length() * az.length() + ax.length() * ay.length() + ay.length() * az.length(), 0.01)
		sq_accum += sq * area
		sq_weight += area
		var c_pos := cs.global_position
		valid_shapes.append({
			"center": Vector2(c_pos.x, c_pos.z),
			"ax": ax,
			"ay": ay,
			"az": az,
		})

	if valid_shapes.is_empty():
		var fb_fp := Vector2(1.25, 1.25) if node.is_in_group("sublevels") else Vector2(0.42, 0.42)
		var fb_sq := 1.0 if node.is_in_group("sublevels") else 0.0
		var fb_x := Vector2(node.global_basis.x.x, node.global_basis.x.z)
		var u_fb := fb_x.normalized() if fb_x.length_squared() > 0.0001 else Vector2(1.0, 0.0)
		var v_fb := Vector2(-u_fb.y, u_fb.x)
		return {
			"footprint": fb_fp,
			"squareness": fb_sq,
			"mass": mass_val,
			"yaw": atan2(-u_fb.y, u_fb.x),
			"u_dir": u_fb,
			"v_dir": v_fb,
			"center_xz": Vector2(pos.x, pos.z),
		}

	var u_dir := best_axis.normalized() if best_axis_len_sq > 0.0001 else Vector2(1.0, 0.0)
	var v_dir := Vector2(-u_dir.y, u_dir.x) # Exact Godot local +Z for yaw = atan2(-u_dir.y, u_dir.x)
	var yaw := atan2(-u_dir.y, u_dir.x)

	# Project all shapes onto the oriented (u_dir, v_dir) frame in XZ
	var min_u := INF
	var max_u := -INF
	var min_v := INF
	var max_v := -INF
	for s: Dictionary in valid_shapes:
		var c2: Vector2 = s["center"]
		var ax: Vector2 = s["ax"]
		var ay: Vector2 = s["ay"]
		var az: Vector2 = s["az"]
		var cu := c2.dot(u_dir)
		var cv := c2.dot(v_dir)
		var eu := absf(ax.dot(u_dir)) + absf(ay.dot(u_dir)) + absf(az.dot(u_dir))
		var ev := absf(ax.dot(v_dir)) + absf(ay.dot(v_dir)) + absf(az.dot(v_dir))
		min_u = minf(min_u, cu - eu)
		max_u = maxf(max_u, cu + eu)
		min_v = minf(min_v, cv - ev)
		max_v = maxf(max_v, cv + ev)

	var center_u := (min_u + max_u) * 0.5
	var center_v := (min_v + max_v) * 0.5
	var center_xz := u_dir * center_u + v_dir * center_v
	var footprint := Vector2(
		clampf((max_u - min_u) * 0.5, 0.16, 4.5),
		clampf((max_v - min_v) * 0.5, 0.16, 4.5)
	)
	var squareness := clampf(sq_accum / maxf(sq_weight, 0.001), 0.0, 1.0)

	return {
		"footprint": footprint,
		"squareness": squareness,
		"mass": mass_val,
		"yaw": yaw,
		"u_dir": u_dir,
		"v_dir": v_dir,
		"center_xz": center_xz,
	}


func _build_splash_3d_mesh() -> ArrayMesh:
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var uv2s := PackedVector2Array()
	var indices := PackedInt32Array()

	# Unit 16-segment rings morphed dynamically in vertex shader by footprint + squareness:
	#   UV2.x = 0.0 : Stage 1 outer flared splash crown
	#   UV2.x = 0.5 : Stage 2 delayed central rebound plume (Worthington jet)
	var segs := 16
	for pid: float in [0.0, 0.5]:
		var base_v := verts.size()
		for i in range(segs + 1):
			var u := float(i) / float(segs)
			var ang := u * TAU
			var ca := cos(ang)
			var sa := sin(ang)
			var nrm := Vector3(ca, 0.25, sa).normalized()
			verts.append(Vector3(ca, 0.0, sa))
			normals.append(nrm)
			uvs.append(Vector2(u, 0.0))
			uv2s.append(Vector2(pid, 0.0))

			verts.append(Vector3(ca, 1.0, sa))
			normals.append(nrm)
			uvs.append(Vector2(u, 1.0))
			uv2s.append(Vector2(pid, 0.0))
		for i in segs:
			var v0 := base_v + i * 2
			indices.append_array([
				v0, v0 + 2, v0 + 3,
				v0, v0 + 3, v0 + 1,
			])

	# Unit flat surface expanding pixel-ripple quad (UV2.x = 1.0)
	var fb := verts.size()
	verts.append(Vector3(-1.0, 0.0, -1.0))
	verts.append(Vector3(1.0, 0.0, -1.0))
	verts.append(Vector3(1.0, 0.0, 1.0))
	verts.append(Vector3(-1.0, 0.0, 1.0))
	uvs.append(Vector2(0.0, 0.0))
	uvs.append(Vector2(1.0, 0.0))
	uvs.append(Vector2(1.0, 1.0))
	uvs.append(Vector2(0.0, 1.0))
	for _i in 4:
		normals.append(Vector3.UP)
		uv2s.append(Vector2(1.0, 0.0))
	indices.append_array([fb, fb + 1, fb + 2, fb, fb + 2, fb + 3])

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_TEX_UV2] = uv2s
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


func _create_splash_3d_pool() -> void:
	var shader := ResourceLoader.load(SPLASH_3D_SHADER_PATH) as Shader
	if shader == null:
		return
	_splash_3d_mesh = _build_splash_3d_mesh()
	for i in SPLASH_3D_POOL_SIZE:
		var mi := MeshInstance3D.new()
		mi.name = "Splash3D_%d" % i
		mi.mesh = _splash_3d_mesh
		mi.custom_aabb = AABB(Vector3(-8.0, -1.0, -8.0), Vector3(16.0, 6.0, 16.0))
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var mat := ShaderMaterial.new()
		mat.shader = shader
		mat.render_priority = RenderOrder.WORLD_TRANSPARENT
		mi.material_override = mat
		mi.visible = false
		add_child(mi)
		_splash_3d_pool.append({
			"node": mi,
			"mat": mat,
			"active": false,
			"age": 0.0,
			"duration": 0.45,
		})


func _spawn_splash_3d(
	world_pos: Vector3,
	strength: float,
	footprint: Vector2,
	squareness: float,
	yaw: float,
	entry_lean: Vector2,
	water_depth: float,
	mass_factor: float
) -> void:
	if _splash_3d_pool.is_empty():
		return
	var slot: Dictionary = _splash_3d_pool[_splash_3d_cursor]
	_splash_3d_cursor = (_splash_3d_cursor + 1) % _splash_3d_pool.size()
	var mi: MeshInstance3D = slot["node"]
	var mat: ShaderMaterial = slot["mat"]

	var fp := Vector2(clampf(footprint.x, 0.16, 4.5), clampf(footprint.y, 0.16, 4.5))
	var size_avg := (fp.x + fp.y) * 0.5
	var depth_fac := clampf((water_depth - 0.12) / 0.78, 0.0, 1.0)
	var crown_h := clampf((0.42 + strength * 0.46) * clampf(0.75 + size_avg * 0.35, 0.7, 2.0), 0.35, 2.8)
	var jet_h := clampf((0.55 + strength * 0.68) * mass_factor, 0.45, 3.6)

	mi.global_position = world_pos
	mi.rotation = Vector3(0.0, yaw, 0.0)
	mi.scale = Vector3.ONE
	mi.visible = true

	mat.set_shader_parameter("progress", 0.0)
	mat.set_shader_parameter("seed", randf() * 100.0)
	mat.set_shader_parameter("footprint", fp)
	mat.set_shader_parameter("squareness", clampf(squareness, 0.0, 1.0))
	mat.set_shader_parameter("crown_height", crown_h)
	mat.set_shader_parameter("jet_height", jet_h)
	mat.set_shader_parameter("entry_lean", entry_lean)
	mat.set_shader_parameter("depth_factor", depth_fac)

	slot["active"] = true
	slot["age"] = 0.0
	slot["duration"] = clampf(0.38 + strength * 0.14 + size_avg * 0.08, 0.36, 0.85)


func _update_splash_3d(delta: float) -> void:
	for slot: Dictionary in _splash_3d_pool:
		if not bool(slot["active"]):
			continue
		var age := float(slot["age"]) + delta
		var dur := float(slot["duration"])
		if age >= dur:
			slot["active"] = false
			(slot["node"] as MeshInstance3D).visible = false
		else:
			slot["age"] = age
			(slot["mat"] as ShaderMaterial).set_shader_parameter("progress", age / dur)


# ---------------------------------------------------------------------------
# Particular-Style Waterfall Mist & Spray Pool (smoke_small.png)
# ---------------------------------------------------------------------------

func _create_mist_pool() -> void:
	var mist_tex := ResourceLoader.load(MIST_TEXTURE_PATH) as Texture2D
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_PER_VERTEX
	mat.diffuse_mode = BaseMaterial3D.DIFFUSE_LAMBERT
	mat.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.render_priority = RenderOrder.WORLD_TRANSPARENT
	mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
	mat.vertex_color_use_as_albedo = true
	if mist_tex != null:
		mat.albedo_texture = mist_tex
	mat.albedo_color = Color(0.80, 0.90, 0.96, 0.36)

	var quad := QuadMesh.new()
	# Lock particle texels to exact 1/16 m block texel size
	var tex_size := Vector2(mist_tex.get_size()) if mist_tex != null else Vector2(16.0, 16.0)
	quad.size = tex_size * (1.0 / 16.0)
	quad.material = mat

	for i in MIST_POOL_SIZE:
		var p := CPUParticles3D.new()
		p.name = "WaterfallMist_%d" % i
		p.one_shot = true
		p.explosiveness = 0.65
		p.lifetime = 0.85
		p.amount = 5
		p.direction = Vector3.UP
		p.spread = 65.0
		p.initial_velocity_min = 0.45
		p.initial_velocity_max = 1.25
		p.gravity = Vector3(0.0, 0.35, 0.0)
		p.scale_amount_min = 1.0
		p.scale_amount_max = 1.0
		p.emitting = false
		p.mesh = quad
		add_child(p)
		_mist_pool.append(p)


func _update_waterfall_cascades(delta: float) -> void:
	_cascade_accum += delta
	if _cascade_accum < 0.22:
		return
	_cascade_accum = 0.0

	var focus := _get_camera_or_player_pos()
	var max_dist_sq := 28.0 * 28.0
	var emitted := 0
	for chunk: FluidChunk in _chunks.values():
		if chunk.cascade_points.is_empty():
			continue
		for pt: Vector3 in chunk.cascade_points:
			if pt.distance_squared_to(focus) > max_dist_sq:
				continue
			if randf() > 0.45:
				continue
			if not _mist_pool.is_empty():
				var m: CPUParticles3D = _mist_pool[_mist_cursor]
				_mist_cursor = (_mist_cursor + 1) % _mist_pool.size()
				m.global_position = pt + Vector3(randf_range(-0.25, 0.25), 0.1, randf_range(-0.25, 0.25))
				m.restart()
				m.emitting = true
			if wakes_enabled:
				_inject_wake_ring(pt, 0.48, 0.14)
			if randf() < 0.4:
				_spawn_droplet_burst(pt, 0.45)
			emitted += 1
			if emitted >= 4:
				return

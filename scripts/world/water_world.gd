class_name WaterWorld
extends Node3D

## 2-Tier Hybrid Pixel Water System.
##
## Tier 1 (Ocean): Optional large-scale camera-following ocean plane at
## `ocean_level` with procedural pixel-snapped waves, depth bands, caustics,
## shore foam, and distance haze.
##
## Tier 2 (Voxel Flow): Flat-array 16x16x16 chunked voxel fluid for rivers,
## ponds, waterfalls, and currents. Stores fill fraction + 2D flow velocity +
## falling state per cell (no per-cell Dictionary, no global BFS).
##
## Both tiers share `shaders/water_surface.gdshader` and a 128x128 local 2D
## wake/ripple buffer uploaded as `wake_texture` for GPU pixel-dithered wakes.

const SHADER_PATH := "res://shaders/water_surface.gdshader"
const UNDERWATER_SHADER_PATH := "res://shaders/underwater_overlay.gdshader"
const EDGE_SHADER_PATH := "res://addons/legacy_water/shaders/legacy_water_edge.gdshader"
const EDGE_FOAM_TEXTURE_PATH := "res://addons/legacy_water/textures/sea_foam.png"
const EDGE_FOAM_WIDTH := 5.0 / 16.0
const EDGE_FOAM_TEXTURE_WIDTH := 64.0
const EDGE_SURFACE_OFFSET := 0.008
const CHUNK_SIZE := 16
const CHUNK_MASK := 15
const CHUNK_VOLUME := 4096 # 16 * 16 * 16
const DEFAULT_CELL_SIZE := 1.0
const SIM_STEP := 0.08
const WAVE_STEP_INTERVAL := 0.05
const EPSILON := 0.002
const FLOW_EPSILON := 0.0002
const MIN_DRY_SPREAD_FILL := 0.035
const MESH_BUDGET_USEC := 2000
const SPLASH_POOL_SIZE := 8
const FALL_KILL_Y := -32.0

const WAKE_GRID_SIZE := 96
const WAKE_CELL_SIZE := 0.25 # 24m x 24m active wake zone

@export var cell_size: float = DEFAULT_CELL_SIZE
@export_range(0.1, 0.25, 0.01) var flow_relax: float = 0.22
@export var sleep_after_seconds: float = 1.0
@export var splash_particles_enabled: bool = true

@export_group("Ocean")
@export var ocean_enabled: bool = false
@export var ocean_level: float = 0.0
@export var ocean_radius: float = 220.0
@export var ocean_flow: Vector2 = Vector2(0.18, 0.08)

@export_group("Wakes & Ripples")
@export var wakes_enabled: bool = true
@export var wave_speed: float = 1.8
@export_range(0.85, 0.999, 0.001) var wave_damping: float = 0.985
@export var auto_create_demo: bool = false
@export var demo_radius: float = 8.0
@export var demo_depth: float = 1.2


class FluidChunk:
	var key: Vector3i = Vector3i.ZERO
	var fill: PackedFloat32Array = PackedFloat32Array()
	var vel_x: PackedFloat32Array = PackedFloat32Array()
	var vel_z: PackedFloat32Array = PackedFloat32Array()
	var falling: PackedByteArray = PackedByteArray()
	var solid_cache: PackedByteArray = PackedByteArray()
	var solid_valid: bool = false
	var min_ly: int = 0
	var max_ly: int = CHUNK_SIZE - 1
	var dirty_mesh: bool = false
	var quiet_time: float = 0.0
	var mesh_instance: MeshInstance3D = null
	var edge_mesh_instance: MeshInstance3D = null

	func _init(p_key: Vector3i) -> void:
		key = p_key
		fill.resize(CHUNK_VOLUME)
		vel_x.resize(CHUNK_VOLUME)
		vel_z.resize(CHUNK_VOLUME)
		falling.resize(CHUNK_VOLUME)
		solid_cache.resize(CHUNK_VOLUME)


var _grid: Node = null
var _material: ShaderMaterial = null
var _edge_material: ShaderMaterial = null
var _chunks: Dictionary = {} # Vector3i -> FluidChunk
var _active_chunks: Dictionary = {} # Vector3i -> bool
var _dirty_chunks: Array[Vector3i] = []
var _sim_accum: float = 0.0
var _wave_accum: float = 0.0

# Ocean mesh
var _ocean_mesh: MeshInstance3D = null
var _ocean_last_snap: Vector2 = Vector2(INF, INF)

# Local 2D wake/ripple simulation
var _wake_origin: Vector2 = Vector2.ZERO
var _wave_curr: PackedFloat32Array = PackedFloat32Array()
var _wave_prev: PackedFloat32Array = PackedFloat32Array()
var _wave_next: PackedFloat32Array = PackedFloat32Array()
var _wake_bytes: PackedByteArray = PackedByteArray()
var _wake_image: Image = null
var _wake_texture: ImageTexture = null
var _entity_last_pos: Dictionary = {}
var _ambient_accum: float = 0.0
var _wave_active: bool = false

# Splash particle pool
var _splash_pool: Array[CPUParticles3D] = []
var _splash_cursor: int = 0

# Underwater / half-underwater overlay
var _underwater_layer: CanvasLayer = null
var _underwater_rect: ColorRect = null
var _underwater_material: ShaderMaterial = null


func _ready() -> void:
	add_to_group("water_world")
	_material = _make_material()
	_edge_material = _make_edge_material()
	_init_wake_buffer()
	_init_underwater_overlay()
	if splash_particles_enabled:
		_create_splash_pool()

	_grid = get_tree().get_first_node_in_group("grid_map")
	if _grid != null:
		if _grid.has_signal("block_placed") and not _grid.block_placed.is_connected(_on_block_changed):
			_grid.block_placed.connect(_on_block_changed)
		if _grid.has_signal("block_removed") and not _grid.block_removed.is_connected(_on_block_changed):
			_grid.block_removed.connect(_on_block_changed)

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

	if not _chunks.is_empty():
		_sim_accum += delta
		var steps := 0
		while _sim_accum >= SIM_STEP and steps < 2:
			_sim_accum -= SIM_STEP
			_step_all(SIM_STEP)
			steps += 1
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
			_inject_entity_wakes()
			_step_waves()
			_upload_wake_texture()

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
				continue
			var submerged := clampf(float(sample.get("submerged", 0.0)) + 0.35, 0.0, 1.6)
			var flow: Vector2 = sample.get("flow", Vector2.ZERO)
			var mass_val := maxf(rb.mass, 0.1)
			var buoyancy := Vector3.UP * (mass_val * 9.8 * submerged * 1.35)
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
		for v in chunk.fill:
			if v > EPSILON:
				wet += 1
	return {
		"chunks": _chunks.size(),
		"tiles": _chunks.size(),
		"cells": _chunks.size() * CHUNK_VOLUME,
		"wet_cells": wet,
		"active_chunks": _active_chunks.size(),
		"active_tiles": _active_chunks.size(),
		"ocean_enabled": ocean_enabled,
	}


func get_wet_hazard_cells(min_depth: float = 0.45) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	if _chunks.is_empty():
		return result
	for chunk: FluidChunk in _chunks.values():
		var base := chunk.key * CHUNK_SIZE
		for idx in CHUNK_VOLUME:
			var f := chunk.fill[idx]
			if f <= EPSILON:
				continue
			var depth_m := f * cell_size
			if depth_m < min_depth:
				continue
			var lx := idx & CHUNK_MASK
			var lz := (idx >> 4) & CHUNK_MASK
			var ly := (idx >> 8) & CHUNK_MASK
			var center := Vector3(
				(float(base.x + lx) + 0.5) * cell_size,
				(float(base.y + ly) + f * 0.5) * cell_size,
				(float(base.z + lz) + 0.5) * cell_size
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
	_active_chunks.clear()
	_dirty_chunks.clear()
	_sim_accum = 0.0
	_entity_last_pos.clear()


func create_lake_at(
	world_pos: Vector3,
	radius: float = 8.0,
	depth: float = 1.0,
	_simulated: bool = true,
	_cell_size: float = -1.0
) -> int:
	if _cell_size > 0.0:
		cell_size = _cell_size
	return add_water_height(world_pos, radius, maxf(depth, 0.05))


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


func sample_water(world_pos: Vector3) -> Dictionary:
	if is_wall_at(world_pos):
		return {}

	var cell := _world_to_cell(world_pos)
	var chunk := _get_chunk(_cell_to_chunk(cell))
	if chunk != null:
		var idx := _local_index(cell)
		var f := chunk.fill[idx]
		if f > 0.01:
			var floor_y := float(cell.y) * cell_size
			var depth_m := f * cell_size
			# Include stacked water above if this cell is full
			var top_cell := cell
			var scan := 0
			while f >= 0.98 and scan < 8:
				var above_cell := Vector3i(cell.x, top_cell.y + 1, cell.z)
				var ac := _get_chunk(_cell_to_chunk(above_cell))
				if ac == null:
					break
				var af := ac.fill[_local_index(above_cell)]
				if af <= 0.01:
					break
				depth_m += af * cell_size
				f = af
				top_cell = above_cell
				scan += 1
			var surface_y := floor_y + depth_m
			if world_pos.y <= surface_y + 0.05 and world_pos.y >= floor_y - 0.2:
				return {
					"in_water": true,
					"floor_y": floor_y,
					"surface_y": surface_y,
					"depth": depth_m,
					"submerged": maxf(0.0, surface_y - world_pos.y),
					"flow": Vector2(chunk.vel_x[idx], chunk.vel_z[idx]),
					"falling": chunk.falling[idx] == 1,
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


func add_impulse(world_pos: Vector3, radius: float, strength: float) -> void:
	if wakes_enabled:
		_inject_wake_brush(world_pos, maxf(radius, 0.4), clampf(strength, -0.5, 0.5))
	spawn_splash(world_pos, clampf(absf(strength) * 2.5, 0.4, 2.0))


func spawn_splash(world_pos: Vector3, strength: float = 1.0) -> void:
	if _splash_pool.is_empty():
		return
	var particles := _splash_pool[_splash_cursor]
	_splash_cursor = (_splash_cursor + 1) % _splash_pool.size()
	particles.global_position = world_pos + Vector3.UP * 0.06
	particles.amount = clampi(int(6.0 + strength * 8.0), 4, 24)
	particles.restart()
	particles.emitting = true


# ---------------------------------------------------------------------------
# Tier 2: Flat-Array 3D Voxel Fluid Simulation
# ---------------------------------------------------------------------------

func _change_height(world_pos: Vector3, radius: float, height_delta: float) -> int:
	if radius <= 0.0 or absf(height_delta) <= 0.0001:
		return 0

	var min_cell := _world_to_cell(world_pos - Vector3(radius, 0.5, radius))
	var max_cell := _world_to_cell(world_pos + Vector3(radius, 0.5, radius))
	var base_y := int(floor(world_pos.y / cell_size))
	var changed := 0

	for cz in range(min_cell.z, max_cell.z + 1):
		for cx in range(min_cell.x, max_cell.x + 1):
			var center_xz := Vector2(
				(float(cx) + 0.5) * cell_size,
				(float(cz) + 0.5) * cell_size
			)
			var dist := center_xz.distance_to(Vector2(world_pos.x, world_pos.z))
			if dist > radius:
				continue
			var falloff := clampf(1.0 - (dist / radius) * (dist / radius), 0.0, 1.0)
			var delta_fill := (height_delta * falloff) / cell_size

			if delta_fill > 0.0:
				var remaining := delta_fill
				var y := base_y
				# Find first non-solid cell at or just above base_y
				while _is_solid_cell(Vector3i(cx, y, cz)) and y < base_y + 4:
					y += 1
				# If placed in mid-air, settle down onto the nearest floor/water surface
				# so rapid placement never creates floating horizontal sheets.
				while y > base_y - 16 and not _is_solid_cell(Vector3i(cx, y - 1, cz)) and _sample_fill(cx, y - 1, cz) < 0.98:
					y -= 1
				while remaining > 0.001 and y < base_y + 16:
					var c := Vector3i(cx, y, cz)
					if _is_solid_cell(c):
						break
					var chunk := _get_or_create_chunk(_cell_to_chunk(c))
					var idx := _local_index(c)
					var room := 1.0 - chunk.fill[idx]
					if room > 0.001:
						var add := minf(remaining, room)
						chunk.fill[idx] += add
						remaining -= add
						if not _is_solid_cell(Vector3i(cx, y - 1, cz)) and _sample_fill(cx, y - 1, cz) < 0.98:
							chunk.falling[idx] = 1
						_expand_chunk_y(chunk, (idx >> 8) & CHUNK_MASK)
						_mark_chunk_dirty(chunk)
						changed += 1
					y += 1
			else:
				var remaining := -delta_fill
				var y := base_y + 8
				while remaining > 0.001 and y >= base_y - 4:
					var c := Vector3i(cx, y, cz)
					var chunk := _get_chunk(_cell_to_chunk(c))
					if chunk != null:
						var idx := _local_index(c)
						if chunk.fill[idx] > EPSILON:
							var sub := minf(remaining, chunk.fill[idx])
							chunk.fill[idx] -= sub
							if chunk.fill[idx] < EPSILON:
								chunk.fill[idx] = 0.0
								chunk.vel_x[idx] = 0.0
								chunk.vel_z[idx] = 0.0
								chunk.falling[idx] = 0
							remaining -= sub
							_mark_chunk_dirty(chunk)
							changed += 1
					y -= 1
	return changed


func _step_all(dt: float) -> void:
	if _active_chunks.is_empty():
		return

	var keys: Array = _active_chunks.keys()
	for chunk_key: Vector3i in keys:
		var chunk: FluidChunk = _chunks.get(chunk_key)
		if chunk == null:
			_active_chunks.erase(chunk_key)
			continue

		var base := chunk_key * CHUNK_SIZE
		_ensure_solid_cache(chunk)
		var max_change := 0.0
		var any_wet := false
		var new_min_ly := CHUNK_SIZE - 1
		var new_max_ly := 0
		var y_lo := maxi(0, chunk.min_ly - 1)
		var y_hi := mini(CHUNK_SIZE - 1, chunk.max_ly + 1)

		# Pass 1: Vertical gravity & column compaction (bottom-to-top)
		for ly in range(y_lo, y_hi + 1):
			var wy := base.y + ly
			var world_y_m := float(wy) * cell_size
			for lz in CHUNK_SIZE:
				var wz := base.z + lz
				for lx in CHUNK_SIZE:
					var wx := base.x + lx
					var idx := (ly << 8) | (lz << 4) | lx
					var f := chunk.fill[idx]
					if f <= FLOW_EPSILON:
						if f > 0.0:
							chunk.fill[idx] = 0.0
							chunk.falling[idx] = 0
							chunk.dirty_mesh = true
						continue
					if world_y_m < FALL_KILL_Y or chunk.solid_cache[idx] != 0:
						chunk.fill[idx] = 0.0
						chunk.falling[idx] = 0
						chunk.dirty_mesh = true
						continue

					var below_solid := _is_solid_fast(chunk, lx, ly - 1, lz, wx, wy - 1, wz)
					if not below_solid:
						var below_chunk: FluidChunk
						var below_idx: int
						if ly > 0:
							below_chunk = chunk
							below_idx = ((ly - 1) << 8) | (lz << 4) | lx
						else:
							var below := Vector3i(wx, wy - 1, wz)
							below_chunk = _get_or_create_chunk(_cell_to_chunk(below))
							below_idx = _local_index(below)
						var below_fill := below_chunk.fill[below_idx]
						if below_fill < 0.999:
							var fall_amt := minf(f, 1.0 - below_fill)
							if fall_amt > FLOW_EPSILON:
								chunk.fill[idx] -= fall_amt
								below_chunk.fill[below_idx] += fall_amt
								below_chunk.falling[below_idx] = 1
								chunk.falling[idx] = 1 if chunk.fill[idx] > FLOW_EPSILON else 0
								_expand_chunk_y(below_chunk, (below_idx >> 8) & CHUNK_MASK)
								_mark_chunk_dirty(chunk)
								_mark_chunk_dirty(below_chunk)
								max_change = maxf(max_change, fall_amt)
								if chunk.fill[idx] <= FLOW_EPSILON:
									chunk.fill[idx] = 0.0
									chunk.falling[idx] = 0

		# Pass 2: Horizontal spread + flow velocity
		for ly in range(y_lo, y_hi + 1):
			var wy := base.y + ly
			for lz in CHUNK_SIZE:
				var wz := base.z + lz
				for lx in CHUNK_SIZE:
					var wx := base.x + lx
					var idx := (ly << 8) | (lz << 4) | lx
					var f := chunk.fill[idx]
					if f <= FLOW_EPSILON:
						continue

					any_wet = true
					if ly < new_min_ly:
						new_min_ly = ly
					if ly > new_max_ly:
						new_max_ly = ly

					var below_solid := _is_solid_fast(chunk, lx, ly - 1, lz, wx, wy - 1, wz)
					if not below_solid:
						var bf := chunk.fill[((ly - 1) << 8) | (lz << 4) | lx] if ly > 0 else _sample_fill(wx, wy - 1, wz)
						if bf < 0.98:
							continue

					chunk.falling[idx] = 0
					var out_x := 0.0
					var out_z := 0.0

					var n_east := _try_neighbor_diff(wx + 1, wy, wz, f)
					var n_west := _try_neighbor_diff(wx - 1, wy, wz, f)
					var n_south := _try_neighbor_diff(wx, wy, wz + 1, f)
					var n_north := _try_neighbor_diff(wx, wy, wz - 1, f)

					var total_want := n_east + n_west + n_south + n_north
					if total_want > FLOW_EPSILON:
						var scale := minf(1.0, f / total_want)
						if n_east > 0.0:
							var amt := n_east * scale
							_transfer_to(wx + 1, wy, wz, amt, 1.0, 0.0, dt)
							chunk.fill[idx] -= amt
							out_x += amt
						if n_west > 0.0:
							var amt := n_west * scale
							_transfer_to(wx - 1, wy, wz, amt, -1.0, 0.0, dt)
							chunk.fill[idx] -= amt
							out_x -= amt
						if n_south > 0.0:
							var amt := n_south * scale
							_transfer_to(wx, wy, wz + 1, amt, 0.0, 1.0, dt)
							chunk.fill[idx] -= amt
							out_z += amt
						if n_north > 0.0:
							var amt := n_north * scale
							_transfer_to(wx, wy, wz - 1, amt, 0.0, -1.0, dt)
							chunk.fill[idx] -= amt
							out_z -= amt

						_mark_chunk_dirty(chunk)
						if lx == 0:
							_wake_chunk_key(chunk_key + Vector3i(-1, 0, 0))
						elif lx == CHUNK_MASK:
							_wake_chunk_key(chunk_key + Vector3i(1, 0, 0))
						if lz == 0:
							_wake_chunk_key(chunk_key + Vector3i(0, 0, -1))
						elif lz == CHUNK_MASK:
							_wake_chunk_key(chunk_key + Vector3i(0, 0, 1))
						if ly == 0:
							_wake_chunk_key(chunk_key + Vector3i(0, -1, 0))
						elif ly == CHUNK_MASK:
							_wake_chunk_key(chunk_key + Vector3i(0, 1, 0))
						max_change = maxf(max_change, total_want * scale)

					var target_vx := (out_x / maxf(dt, 0.01)) * cell_size
					var target_vz := (out_z / maxf(dt, 0.01)) * cell_size
					chunk.vel_x[idx] = lerpf(chunk.vel_x[idx], target_vx, 0.45)
					chunk.vel_z[idx] = lerpf(chunk.vel_z[idx], target_vz, 0.45)

		# Pass 3: Post-spread vertical compaction (including across chunk Y=0
		# boundaries) so upper layers never float above thinned lower cells.
		for ly in range(y_lo, y_hi + 1):
			var wy := base.y + ly
			for lz in CHUNK_SIZE:
				var wz := base.z + lz
				for lx in CHUNK_SIZE:
					var wx := base.x + lx
					var idx := (ly << 8) | (lz << 4) | lx
					var f := chunk.fill[idx]
					if f <= FLOW_EPSILON:
						continue
					if _is_solid_fast(chunk, lx, ly - 1, lz, wx, wy - 1, wz):
						continue
					var below_chunk: FluidChunk
					var bidx: int
					if ly > 0:
						below_chunk = chunk
						bidx = ((ly - 1) << 8) | (lz << 4) | lx
					else:
						var below := Vector3i(wx, wy - 1, wz)
						below_chunk = _get_or_create_chunk(_cell_to_chunk(below))
						bidx = _local_index(below)
					var bf := below_chunk.fill[bidx]
					if bf < 0.999:
						var fall_amt := minf(f, 1.0 - bf)
						if fall_amt > FLOW_EPSILON:
							chunk.fill[idx] -= fall_amt
							below_chunk.fill[bidx] += fall_amt
							below_chunk.falling[bidx] = 1
							_expand_chunk_y(below_chunk, (bidx >> 8) & CHUNK_MASK)
							_mark_chunk_dirty(chunk)
							_mark_chunk_dirty(below_chunk)
							max_change = maxf(max_change, fall_amt)
							if chunk.fill[idx] <= FLOW_EPSILON:
								chunk.fill[idx] = 0.0
								chunk.falling[idx] = 0
							elif below_chunk.fill[bidx] < 0.98:
								chunk.falling[idx] = 1

		if any_wet:
			chunk.min_ly = new_min_ly
			chunk.max_ly = new_max_ly
		else:
			chunk.min_ly = 0
			chunk.max_ly = 0
			_active_chunks.erase(chunk_key)
			if chunk.dirty_mesh:
				_queue_mesh_rebuild(chunk_key)
			continue

		if max_change < FLOW_EPSILON:
			chunk.quiet_time += dt
			if chunk.quiet_time >= sleep_after_seconds:
				_active_chunks.erase(chunk_key)
		else:
			chunk.quiet_time = 0.0


func _try_neighbor_diff(wx: int, wy: int, wz: int, src_fill: float) -> float:
	var c := Vector3i(wx, wy, wz)
	if _is_solid_cell(c):
		return 0.0
	var chunk := _get_chunk(_cell_to_chunk(c))
	var dst_fill := 0.0 if chunk == null else chunk.fill[_local_index(c)]
	var diff := src_fill - dst_fill
	if diff <= FLOW_EPSILON:
		return 0.0
	# If the neighbor cell is an open drain (non-solid below), pull aggressively
	# so pools empty completely when a hole is poked underneath.
	var is_drain := not _is_solid_cell(Vector3i(wx, wy - 1, wz))
	# Surface tension: don't expand onto dry flat ground once a puddle is thin,
	# so placed water doesn't spread into an invisible sub-millimeter film.
	if not is_drain and dst_fill <= FLOW_EPSILON and src_fill < MIN_DRY_SPREAD_FILL:
		return 0.0
	var relax := 0.42 if is_drain else flow_relax
	return diff * relax


func _transfer_to(wx: int, wy: int, wz: int, amount: float, dir_x: float = 0.0, dir_z: float = 0.0, dt: float = SIM_STEP) -> void:
	var c := Vector3i(wx, wy, wz)
	var chunk := _get_or_create_chunk(_cell_to_chunk(c))
	var idx := _local_index(c)
	chunk.fill[idx] = minf(1.0, chunk.fill[idx] + amount)
	var speed := (amount / maxf(dt, 0.01)) * cell_size
	chunk.vel_x[idx] = lerpf(chunk.vel_x[idx], dir_x * speed, 0.35)
	chunk.vel_z[idx] = lerpf(chunk.vel_z[idx], dir_z * speed, 0.35)
	_expand_chunk_y(chunk, (idx >> 8) & CHUNK_MASK)
	_mark_chunk_dirty(chunk)


# ---------------------------------------------------------------------------
# Meshing (Budgeted Chunk ArrayMesh)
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
	_ensure_solid_cache(chunk)

	for ly in range(chunk.min_ly, chunk.max_ly + 1):
		var wy := base.y + ly
		for lz in CHUNK_SIZE:
			var wz := base.z + lz
			for lx in CHUNK_SIZE:
				var wx := base.x + lx
				var idx := (ly << 8) | (lz << 4) | lx
				var f := chunk.fill[idx]
				if f <= EPSILON:
					continue

				var x0 := float(wx) * cs
				var x1 := x0 + cs
				var z0 := float(wz) * cs
				var z1 := z0 + cs
				var y0 := float(wy) * cs
				var y1 := y0 + f * cs

				var vx := chunk.vel_x[idx]
				var vz := chunk.vel_z[idx]
				var is_fall := chunk.falling[idx] == 1

				var above_fill := chunk.fill[((ly + 1) << 8) | (lz << 4) | lx] if ly < CHUNK_SIZE - 1 else _sample_fill(wx, wy + 1, wz)
				var above_solid := _is_solid_fast(chunk, lx, ly + 1, lz, wx, wy + 1, wz)
				var is_surface := above_fill <= EPSILON and not above_solid and not is_fall

				# Top surface quad (only on true exposed top surface, never inside water)
				if is_surface:
					var y00 := _corner_surface_y(wx, wy, wz, 0, 0) * cs
					var y10 := _corner_surface_y(wx, wy, wz, 1, 0) * cs
					var y11 := _corner_surface_y(wx, wy, wz, 1, 1) * cs
					var y01 := _corner_surface_y(wx, wy, wz, 0, 1) * cs
					var base_v := verts.size()
					verts.append(Vector3(x0, y00, z0))
					verts.append(Vector3(x1, y10, z0))
					verts.append(Vector3(x1, y11, z1))
					verts.append(Vector3(x0, y01, z1))
					for _i in 4:
						normals.append(Vector3.UP)
						uvs.append(Vector2(vx, vz))
						uv2s.append(Vector2(f * cs, 0.0))
					indices.append_array([
						base_v, base_v + 1, base_v + 2,
						base_v, base_v + 2, base_v + 3,
					])

				# Side / Waterfall quads where adjacent to air or lower water
				var dirs := [
					[1, 0, Vector3(1, 0, 0), Vector3(x1, y0, z0), Vector3(x1, y0, z1), Vector3(x1, y1, z1), Vector3(x1, y1, z0)],
					[-1, 0, Vector3(-1, 0, 0), Vector3(x0, y0, z1), Vector3(x0, y0, z0), Vector3(x0, y1, z0), Vector3(x0, y1, z1)],
					[0, 1, Vector3(0, 0, 1), Vector3(x1, y0, z1), Vector3(x0, y0, z1), Vector3(x0, y1, z1), Vector3(x1, y1, z1)],
					[0, -1, Vector3(0, 0, -1), Vector3(x0, y0, z0), Vector3(x1, y0, z0), Vector3(x1, y1, z0), Vector3(x0, y1, z0)],
				]
				for d: Array in dirs:
					var dx_i := int(d[0])
					var dz_i := int(d[1])
					var nx: int = wx + dx_i
					var nz: int = wz + dz_i
					if _is_solid_fast(chunk, lx + dx_i, ly, lz + dz_i, nx, wy, nz):
						# Emit legacy 5-texel pixel-locked shoreline edge foam strip on true top surface only
						if _edge_material != null and is_surface:
							var fw := EDGE_FOAM_WIDTH
							var fy := y1 + EDGE_SURFACE_OFFSET
							var u_span := cs * 16.0 / EDGE_FOAM_TEXTURE_WIDTH
							var eb := e_verts.size()
							var dir_x := int(d[0])
							var dir_z := int(d[1])
							if dir_x == 1:
								e_verts.append_array([Vector3(x1 - fw, fy, z0), Vector3(x1, fy, z0), Vector3(x1, fy, z1), Vector3(x1 - fw, fy, z1)])
								e_uvs.append_array([Vector2(0.0, 0.0), Vector2(0.0, 1.0), Vector2(u_span, 1.0), Vector2(u_span, 0.0)])
							elif dir_x == -1:
								e_verts.append_array([Vector3(x0, fy, z0), Vector3(x0 + fw, fy, z0), Vector3(x0 + fw, fy, z1), Vector3(x0, fy, z1)])
								e_uvs.append_array([Vector2(0.0, 1.0), Vector2(0.0, 0.0), Vector2(u_span, 0.0), Vector2(u_span, 1.0)])
							elif dir_z == 1:
								e_verts.append_array([Vector3(x0, fy, z1 - fw), Vector3(x1, fy, z1 - fw), Vector3(x1, fy, z1), Vector3(x0, fy, z1)])
								e_uvs.append_array([Vector2(0.0, 0.0), Vector2(u_span, 0.0), Vector2(u_span, 1.0), Vector2(0.0, 1.0)])
							else:
								e_verts.append_array([Vector3(x0, fy, z0), Vector3(x1, fy, z0), Vector3(x1, fy, z0 + fw), Vector3(x0, fy, z0 + fw)])
								e_uvs.append_array([Vector2(0.0, 1.0), Vector2(u_span, 1.0), Vector2(u_span, 0.0), Vector2(0.0, 0.0)])
							for _i in 4:
								e_normals.append(Vector3.UP)
							e_indices.append_array([eb, eb + 1, eb + 2, eb, eb + 2, eb + 3])
						continue
					var nf := _sample_fill(nx, wy, nz)
					# Only emit side quads on waterfalls or open drop-offs (never between
					# two adjacent wet surface cells, which share smooth corner vertices).
					if is_fall or nf <= EPSILON:
						var bottom_y: float = y0
						if y1 - bottom_y < 0.02:
							continue
						var b0: Vector3 = d[3]
						var b1: Vector3 = d[4]
						var t1: Vector3 = d[5]
						var t0: Vector3 = d[6]
						b0.y = bottom_y
						b1.y = bottom_y
						var base_v := verts.size()
						verts.append(b0)
						verts.append(b1)
						verts.append(t1)
						verts.append(t0)
						var nrm: Vector3 = d[2]
						var side_mode := 1.0 if (is_fall or f > 0.25) else 0.0
						for _i in 4:
							normals.append(nrm)
							uvs.append(Vector2(0.0, -2.5))
							uv2s.append(Vector2(f * cs, side_mode))
						indices.append_array([
							base_v, base_v + 1, base_v + 2,
							base_v, base_v + 2, base_v + 3,
						])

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
			chunk.edge_mesh_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			add_child(chunk.edge_mesh_instance)
		chunk.edge_mesh_instance.mesh = e_mesh
		chunk.edge_mesh_instance.visible = true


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

	var e_verts := PackedVector3Array()
	var e_normals := PackedVector3Array()
	var e_uvs := PackedVector2Array()
	var e_indices := PackedInt32Array()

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
# 2D Local Wake & Ripple Buffer (Legacy Water Wave Solver -> GPU Texture)
# ---------------------------------------------------------------------------

func _init_wake_buffer() -> void:
	var count := WAKE_GRID_SIZE * WAKE_GRID_SIZE
	_wave_curr.resize(count)
	_wave_prev.resize(count)
	_wave_next.resize(count)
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
	var half_span := float(WAKE_GRID_SIZE) * WAKE_CELL_SIZE * 0.5
	var new_origin := Vector2(
		floorf((focus.x - half_span) / WAKE_CELL_SIZE) * WAKE_CELL_SIZE,
		floorf((focus.z - half_span) / WAKE_CELL_SIZE) * WAKE_CELL_SIZE
	)
	if new_origin.distance_to(_wake_origin) > half_span * 0.75:
		_wake_origin = new_origin
		_wave_curr.fill(0.0)
		_wave_prev.fill(0.0)
		_wave_next.fill(0.0)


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
			continue
		var prev_pos: Vector3 = _entity_last_pos.get(id, pos)
		_entity_last_pos[id] = pos
		var moved := pos.distance_to(prev_pos)
		var radius := 1.2 if node.is_in_group("sublevels") else 0.65
		if moved > 0.025:
			_inject_wake_brush(pos, radius, clampf(moved * 1.4, 0.14, 0.45))
		elif node is CharacterBody3D and float(sample.get("submerged", 0.0)) > 0.3:
			# Gentle treading-water ring when floating/swimming in place
			if randf() < 0.25:
				_inject_wake_brush(pos, 0.5, 0.10)


func _collect_water_bodies() -> Array:
	var tree := get_tree()
	if tree == null:
		return []
	var out: Array = []
	var seen: Dictionary = {}
	for group_name: String in ["player", "npc", "sublevels", "buoyant"]:
		for n in tree.get_nodes_in_group(group_name):
			if is_instance_valid(n):
				var id: int = (n as Node).get_instance_id()
				if not seen.has(id):
					seen[id] = true
					out.append(n)
	var scene := tree.current_scene
	if scene != null:
		for child in scene.get_children():
			if child is RigidBody3D:
				var id: int = child.get_instance_id()
				if not seen.has(id):
					seen[id] = true
					out.append(child)
	return out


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
			var dx := (float(ix) - fx) * WAKE_CELL_SIZE
			var d_sq := dx * dx + dz * dz
			if d_sq > r_sq:
				continue
			var falloff := 1.0 - d_sq / maxf(r_sq, 0.0001)
			var idx := row + ix
			_wave_curr[idx] = clampf(_wave_curr[idx] - strength * falloff, -0.5, 0.5)
			_wave_prev[idx] = clampf(_wave_prev[idx] - strength * falloff, -0.5, 0.5)
			_wave_active = true


func _step_waves() -> void:
	if not _wave_active:
		return
	var w := WAKE_GRID_SIZE
	var courant := wave_speed * WAVE_STEP_INTERVAL / WAKE_CELL_SIZE
	var c2 := minf(courant * courant, 0.45)
	var max_amp := 0.0

	for iz in range(1, w - 1):
		var row := iz * w
		for ix in range(1, w - 1):
			var idx := row + ix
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
		_wave_curr.fill(0.0)
		_wave_prev.fill(0.0)


func _upload_wake_texture() -> void:
	if not _wave_active or _wake_image == null or _wake_texture == null or _material == null:
		return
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

func _world_to_cell(world_pos: Vector3) -> Vector3i:
	return Vector3i(
		int(floor(world_pos.x / cell_size)),
		int(floor(world_pos.y / cell_size)),
		int(floor(world_pos.z / cell_size))
	)


func _cell_to_chunk(cell: Vector3i) -> Vector3i:
	return Vector3i(
		int(floor(float(cell.x) / float(CHUNK_SIZE))),
		int(floor(float(cell.y) / float(CHUNK_SIZE))),
		int(floor(float(cell.z) / float(CHUNK_SIZE)))
	)


func _local_index(cell: Vector3i) -> int:
	var lx := cell.x & CHUNK_MASK
	var ly := cell.y & CHUNK_MASK
	var lz := cell.z & CHUNK_MASK
	return (ly << 8) | (lz << 4) | lx


func _is_solid_cell(cell: Vector3i) -> bool:
	if _grid == null or not is_instance_valid(_grid):
		return false
	if is_equal_approx(cell_size, 1.0):
		return _grid.has_block(cell)
	var center := Vector3(
		(float(cell.x) + 0.5) * cell_size,
		(float(cell.y) + 0.5) * cell_size,
		(float(cell.z) + 0.5) * cell_size
	)
	return _grid.has_block(_grid.world_to_cell(center))


func _sample_fill(wx: int, wy: int, wz: int) -> float:
	var c := Vector3i(wx, wy, wz)
	var chunk := _get_chunk(_cell_to_chunk(c))
	if chunk == null:
		return 0.0
	return chunk.fill[_local_index(c)]


func _corner_surface_y(wx: int, wy: int, wz: int, cx: int, cz: int) -> float:
	var sum := 0.0
	var count := 0
	for dz: int in [-1, 0]:
		for dx: int in [-1, 0]:
			var sx: int = wx + cx + dx
			var sz: int = wz + cz + dz
			var sf := _sample_fill(sx, wy, sz)
			if sf > EPSILON:
				sum += float(wy) + sf
				count += 1
	if count == 0:
		return float(wy)
	return sum / float(count)


func _get_chunk(chunk_key: Vector3i) -> FluidChunk:
	return _chunks.get(chunk_key)


func _get_or_create_chunk(chunk_key: Vector3i) -> FluidChunk:
	var chunk: FluidChunk = _chunks.get(chunk_key)
	if chunk == null:
		chunk = FluidChunk.new(chunk_key)
		_chunks[chunk_key] = chunk
	return chunk


func _mark_chunk_dirty(chunk: FluidChunk) -> void:
	var was_sleeping := not _active_chunks.has(chunk.key)
	chunk.quiet_time = 0.0
	_active_chunks[chunk.key] = true
	if not chunk.dirty_mesh:
		chunk.dirty_mesh = true
		_dirty_chunks.append(chunk.key)
	if was_sleeping:
		for d: Vector3i in [
			Vector3i(1, 0, 0), Vector3i(-1, 0, 0),
			Vector3i(0, 1, 0), Vector3i(0, -1, 0),
			Vector3i(0, 0, 1), Vector3i(0, 0, -1),
		]:
			_wake_chunk_key(chunk.key + d)


func _wake_chunk_key(chunk_key: Vector3i) -> void:
	var c: FluidChunk = _chunks.get(chunk_key)
	if c != null and not _active_chunks.has(chunk_key):
		c.quiet_time = 0.0
		_active_chunks[chunk_key] = true


func _queue_mesh_rebuild(chunk_key: Vector3i) -> void:
	var chunk: FluidChunk = _chunks.get(chunk_key)
	if chunk != null and not chunk.dirty_mesh:
		chunk.dirty_mesh = true
		_dirty_chunks.append(chunk_key)


func _ensure_solid_cache(chunk: FluidChunk) -> void:
	if chunk.solid_valid:
		return
	var base := chunk.key * CHUNK_SIZE
	for ly in CHUNK_SIZE:
		var wy := base.y + ly
		for lz in CHUNK_SIZE:
			var wz := base.z + lz
			for lx in CHUNK_SIZE:
				var idx := (ly << 8) | (lz << 4) | lx
				chunk.solid_cache[idx] = 1 if _is_solid_cell(Vector3i(base.x + lx, wy, wz)) else 0
	chunk.solid_valid = true


func _is_solid_fast(chunk: FluidChunk, lx: int, ly: int, lz: int, wx: int, wy: int, wz: int) -> bool:
	if lx >= 0 and lx < CHUNK_SIZE and ly >= 0 and ly < CHUNK_SIZE and lz >= 0 and lz < CHUNK_SIZE:
		return chunk.solid_cache[(ly << 8) | (lz << 4) | lx] != 0
	return _is_solid_cell(Vector3i(wx, wy, wz))


func _expand_chunk_y(chunk: FluidChunk, ly: int) -> void:
	if ly < chunk.min_ly:
		chunk.min_ly = ly
	if ly > chunk.max_ly:
		chunk.max_ly = ly


func _on_block_changed(cell: Vector3i, _item: int = -1, _orientation: int = 0) -> void:
	var world_pos := Vector3(float(cell.x) + 0.5, float(cell.y) + 0.5, float(cell.z) + 0.5)
	var fluid_cell := _world_to_cell(world_pos)
	var chunk_key := _cell_to_chunk(fluid_cell)
	for dy in range(-1, 3):
		for dz in range(-1, 2):
			for dx in range(-1, 2):
				var nk := chunk_key + Vector3i(dx, dy, dz)
				var chunk: FluidChunk = _chunks.get(nk)
				if chunk != null:
					chunk.solid_valid = false
					_mark_chunk_dirty(chunk)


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
	return mat


func _make_edge_material() -> ShaderMaterial:
	var shader := ResourceLoader.load(EDGE_SHADER_PATH) as Shader
	var tex := ResourceLoader.load(EDGE_FOAM_TEXTURE_PATH) as Texture2D
	if shader == null or tex == null:
		return null
	var mat := ShaderMaterial.new()
	mat.shader = shader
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


func _update_underwater_overlay() -> void:
	if _underwater_material == null or _underwater_rect == null:
		return
	var vp := get_viewport()
	var cam := vp.get_camera_3d() if vp != null else null
	if cam == null:
		_underwater_rect.visible = false
		return
	var cam_pos := cam.global_position
	var sample := sample_water(cam_pos)
	if sample.is_empty():
		sample = sample_water(cam_pos - Vector3.UP * 0.4)
	if sample.is_empty():
		_underwater_rect.visible = false
		_underwater_material.set_shader_parameter("water_active", false)
		return
	var surface_y := float(sample.get("surface_y", cam_pos.y))
	if cam_pos.y > surface_y + 0.35:
		_underwater_rect.visible = false
		_underwater_material.set_shader_parameter("water_active", false)
		return
	var vp_size := vp.get_visible_rect().size
	var aspect := vp_size.x / maxf(vp_size.y, 1.0)
	var basis := cam.global_transform.basis
	_underwater_rect.visible = true
	_underwater_material.set_shader_parameter("water_active", true)
	_underwater_material.set_shader_parameter("water_surface_y", surface_y)
	_underwater_material.set_shader_parameter("cam_pos", cam_pos)
	_underwater_material.set_shader_parameter("cam_right", basis.x)
	_underwater_material.set_shader_parameter("cam_up", basis.y)
	_underwater_material.set_shader_parameter("cam_forward", -basis.z)
	_underwater_material.set_shader_parameter("cam_fov_y", cam.fov)
	_underwater_material.set_shader_parameter("cam_aspect", aspect)
	_underwater_material.set_shader_parameter("cam_near", cam.near)


func _create_splash_pool() -> void:
	for i in SPLASH_POOL_SIZE:
		var p := CPUParticles3D.new()
		p.name = "Splash_%d" % i
		p.one_shot = true
		p.explosiveness = 0.9
		p.lifetime = 0.45
		p.amount = 10
		p.direction = Vector3.UP
		p.spread = 45.0
		p.initial_velocity_min = 2.0
		p.initial_velocity_max = 4.5
		p.gravity = Vector3(0.0, -12.0, 0.0)
		p.emitting = false
		var quad := BoxMesh.new()
		quad.size = Vector3(0.08, 0.08, 0.08)
		p.mesh = quad
		add_child(p)
		_splash_pool.append(p)

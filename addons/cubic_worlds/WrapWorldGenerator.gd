class_name WrapWorldGenerator
extends "res://scripts/world/WorldGenerator.gd"

## Seamless upright circumnavigable world (`wrap_world_v1`).
##
## Uses periodic torus-mapped 3D noise so terrain repeats seamlessly across
## East<->West (`width_blocks`) and North<->South (`depth_blocks`). Everything
## stays 100% upright (-Y gravity), so the player, NPCs, A* navigation, water,
## stairs, slabs, and the existing skydome all work natively.

const SIZE_CHUNK: int = 16

@export_group("Wrap Bounds")
## Circumference along X in blocks (rounded to multiple of 16).
@export var width_blocks: int = 256
## Circumference along Z in blocks (rounded to multiple of 16).
@export var depth_blocks: int = 256
@export var wrap_x: bool = true
@export var wrap_z: bool = true

@export_group("Terrain")
@export var base_height: int = 0
@export var amplitude: float = 16.0
@export var scale: float = 64.0
@export var octaves: int = 4
@export var persistence: float = 0.5
@export var lacunarity: float = 2.0
@export var ridge_amount: float = 0.35
@export var terrace_steps: int = 0

@export_group("Blocks")
@export var surface_item: int = 44
@export var surface_block: String = "grass_normal"
@export var subsurface_item: int = 44
@export var subsurface_block: String = "dirt_normal"
@export var elevation_materials: bool = true
@export var low_block: String = "dirt_flat"
@export var mid_block: String = "grass_rocky"
@export var rock_block: String = "dirt_rough_rock"
@export var peak_block: String = "grass_rockier"
@export var world_depth_enabled: bool = true
@export var world_depth_y: int = -16
@export var column_depth: int = 3
@export var step_slab_item: int = 46
@export var step_slabs_enabled: bool = true


func get_id() -> String:
	return "wrap_world_v1"


func get_version() -> int:
	return 1


func get_params() -> Dictionary:
	return {
		"noise_seed": noise_seed,
		"width_blocks": width_blocks,
		"depth_blocks": depth_blocks,
		"wrap_x": wrap_x,
		"wrap_z": wrap_z,
		"base_height": base_height,
		"amplitude": amplitude,
		"scale": scale,
		"octaves": octaves,
		"persistence": persistence,
		"lacunarity": lacunarity,
		"ridge_amount": ridge_amount,
		"terrace_steps": terrace_steps,
		"surface_item": surface_item,
		"surface_block": surface_block,
		"subsurface_item": subsurface_item,
		"subsurface_block": subsurface_block,
		"elevation_materials": elevation_materials,
		"low_block": low_block,
		"mid_block": mid_block,
		"rock_block": rock_block,
		"peak_block": peak_block,
		"world_depth_enabled": world_depth_enabled,
		"world_depth_y": world_depth_y,
		"column_depth": column_depth,
		"step_slab_item": step_slab_item,
		"step_slabs_enabled": step_slabs_enabled,
		"bedrock_enabled": bedrock_enabled,
		"bedrock_item": bedrock_item,
		"bedrock_block": bedrock_block,
	}


func apply_params(params: Dictionary) -> void:
	super.apply_params(params)
	var raw_w: int = clampi(int(params.get("width_blocks", width_blocks)), 64, 2048)
	var raw_d: int = clampi(int(params.get("depth_blocks", depth_blocks)), 64, 2048)
	width_blocks = maxi(64, (raw_w / 16) * 16)
	depth_blocks = maxi(64, (raw_d / 16) * 16)
	wrap_x = bool(params.get("wrap_x", wrap_x))
	wrap_z = bool(params.get("wrap_z", wrap_z))
	base_height = int(params.get("base_height", base_height))
	amplitude = maxf(0.0, float(params.get("amplitude", amplitude)))
	scale = maxf(16.0, float(params.get("scale", scale)))
	octaves = clampi(int(params.get("octaves", octaves)), 1, 6)
	persistence = clampf(float(params.get("persistence", persistence)), 0.1, 0.9)
	lacunarity = maxf(1.2, float(params.get("lacunarity", lacunarity)))
	ridge_amount = clampf(float(params.get("ridge_amount", ridge_amount)), 0.0, 1.0)
	terrace_steps = clampi(int(params.get("terrace_steps", terrace_steps)), 0, 16)
	surface_item = int(params.get("surface_item", surface_item))
	surface_block = String(params.get("surface_block", surface_block))
	subsurface_item = int(params.get("subsurface_item", subsurface_item))
	subsurface_block = String(params.get("subsurface_block", subsurface_block))
	elevation_materials = bool(params.get("elevation_materials", elevation_materials))
	low_block = String(params.get("low_block", low_block))
	mid_block = String(params.get("mid_block", mid_block))
	rock_block = String(params.get("rock_block", rock_block))
	peak_block = String(params.get("peak_block", peak_block))
	world_depth_enabled = bool(params.get("world_depth_enabled", world_depth_enabled))
	world_depth_y = int(params.get("world_depth_y", world_depth_y))
	column_depth = maxi(1, int(params.get("column_depth", column_depth)))
	step_slab_item = int(params.get("step_slab_item", step_slab_item))
	step_slabs_enabled = bool(params.get("step_slabs_enabled", step_slabs_enabled))


func get_wrap_config() -> Dictionary:
	return {
		"mode": "torus",
		"width": float(width_blocks),
		"depth": float(depth_blocks),
		"min_x": -float(width_blocks) * 0.5,
		"max_x": float(width_blocks) * 0.5,
		"min_z": -float(depth_blocks) * 0.5,
		"max_z": float(depth_blocks) * 0.5,
		"wrap_x": wrap_x,
		"wrap_z": wrap_z,
	}


func prepare_for_threads() -> void:
	super.prepare_for_threads()
	_surface_item_id()
	_subsurface_item_id()
	if elevation_materials:
		BLOCK_IDS.id_for_name(low_block)
		BLOCK_IDS.id_for_name(mid_block)
		BLOCK_IDS.id_for_name(rock_block)
		BLOCK_IDS.id_for_name(peak_block)


func covers(_x: int, _z: int) -> bool:
	return true


func covers_chunk(_chunk: Vector2i) -> bool:
	return true


## Unbounded visual horizon: chunks outside the canonical box mirror the wrapped
## terrain seamlessly so the player sees the far side of the world across the seam.
func get_footprint_chunk_count() -> int:
	return 0


func get_footprint_chunk_rect() -> Rect2i:
	return Rect2i()


func sample_column(x: int, z: int) -> Dictionary:
	return {
		"height": _height_at(x, z),
		"surface_item": _surface_item_id(),
		"subsurface_item": _subsurface_item_id(),
		"depth": maxi(1, column_depth),
	}


func generate_into_store(
	chunk: Vector2i,
	store,
	context: Dictionary = {}
) -> void:
	var chunk_size: int = int(context.get("chunk_size", 16))
	var min_y: int = int(context.get("min_y", -256))
	var max_y: int = int(context.get("max_y", 255))
	var origin: Vector2i = chunk * chunk_size
	var depth: int = maxi(1, column_depth)
	var surface: int = _surface_item_id()
	var subsurface: int = _subsurface_item_id()
	var bedrock: int = resolved_bedrock_item()
	var low_id: int = _resolve_block_or(low_block, surface) if elevation_materials else surface
	var mid_id: int = _resolve_block_or(mid_block, surface) if elevation_materials else surface
	var rock_id: int = _resolve_block_or(rock_block, surface) if elevation_materials else surface
	var peak_id: int = _resolve_block_or(peak_block, rock_id) if elevation_materials else surface
	var can_fill: bool = chunk_size == 16 and store.has_method("fill_column_range")

	var span: int = chunk_size + 2
	var heights := PackedInt32Array()
	heights.resize(span * span)
	for gx in span:
		for gz in span:
			heights[gx + gz * span] = _height_at(origin.x + gx - 1, origin.y + gz - 1)

	for lx in chunk_size:
		for lz in chunk_size:
			var wx: int = origin.x + lx
			var wz: int = origin.y + lz
			var gx: int = lx + 1
			var gz: int = lz + 1
			var top: int = heights[gx + gz * span]
			var h_e: int = heights[gx + 1 + gz * span]
			var h_w: int = heights[gx - 1 + gz * span]
			var h_s: int = heights[gx + (gz + 1) * span]
			var h_n: int = heights[gx + (gz - 1) * span]

			var slope: int = maxi(
				maxi(absi(h_e - top), absi(h_w - top)),
				maxi(absi(h_s - top), absi(h_n - top))
			)
			var col_surface: int = surface
			var col_sub: int = subsurface
			if elevation_materials:
				col_surface = _pick_stratified_surface(
					top, slope, surface, low_id, mid_id, rock_id, peak_id
				)
				if slope >= 2:
					col_sub = rock_id

			var min_nb: int = mini(top, mini(mini(h_e, h_w), mini(h_s, h_n)))
			var col_depth: int = maxi(depth, top - min_nb + 1)
			var bottom_y: int = top - col_depth + 1
			var bedrock_y: int = top - col_depth
			if world_depth_enabled:
				var plane_y: int = clampi(world_depth_y, min_y, max_y)
				bedrock_y = mini(plane_y, top - 1)
				bottom_y = bedrock_y + 1

			if can_fill:
				var sub_from: int = maxi(bottom_y, min_y)
				var sub_to: int = mini(top - 1, max_y)
				if sub_from <= sub_to:
					store.fill_column_range(chunk, lx, lz, sub_from, sub_to, col_sub, 0)
				if top >= min_y and top <= max_y:
					store.set_cell(Vector3i(wx, top, wz), col_surface, 0)
			else:
				for y in range(top, bottom_y - 1, -1):
					if y < min_y or y > max_y:
						continue
					store.set_cell(Vector3i(wx, y, wz), col_surface if y == top else col_sub, 0)

			if bedrock >= 0 and bedrock_y >= min_y and bedrock_y <= max_y:
				store.set_cell(Vector3i(wx, bedrock_y, wz), bedrock, 0)

			if step_slabs_enabled and step_slab_item >= 0:
				if h_e == top + 1 or h_w == top + 1 or h_s == top + 1 or h_n == top + 1:
					var slab_y: int = top + 1
					if slab_y >= min_y and slab_y <= max_y:
						store.set_cell(Vector3i(wx, slab_y, wz), step_slab_item, 0)


func generate_column(chunk: Vector2i, context: Dictionary = {}) -> Array:
	var store_script = preload("res://scripts/world/VoxelSectionStore.gd")
	var store = store_script.new()
	generate_into_store(chunk, store, context)
	return store.get_column_entries(chunk)


## Periodic height field: strictly invariant under x += width_blocks (when wrap_x)
## and z += depth_blocks (when wrap_z).
func _height_at(x: int, z: int) -> int:
	var fx: float = float(x)
	var fz: float = float(z)
	var n: float = _torus_fbm(fx, fz)
	n = lerpf(n, 1.0 - absf(2.0 * n - 1.0), ridge_amount)
	if terrace_steps >= 2:
		var steps_f: float = float(terrace_steps)
		var scaled: float = n * steps_f
		var base_step: float = floor(scaled)
		var frac: float = scaled - base_step
		var smooth_frac: float = frac * frac * (3.0 - 2.0 * frac)
		n = (base_step + lerpf(frac, smooth_frac, 0.7)) / steps_f
	return base_height + floori((n - 0.5) * 2.0 * amplitude)


func _torus_fbm(x: float, z: float) -> float:
	var inv_scale: float = 1.0 / maxf(1.0, scale)
	var rx: float = float(width_blocks) / TAU
	var rz: float = float(depth_blocks) / TAU
	var ax: float = (TAU * x / float(width_blocks)) if wrap_x else 0.0
	var az: float = (TAU * z / float(depth_blocks)) if wrap_z else 0.0

	var cx: float = cos(ax) * rx if wrap_x else x
	var sx: float = sin(ax) * rx if wrap_x else 0.0
	var cz: float = cos(az) * rz if wrap_z else z
	var sz: float = sin(az) * rz if wrap_z else 0.0

	var freq: float = 1.0
	var amp: float = 1.0
	var total: float = 0.0
	var norm: float = 0.0
	for octave in maxi(1, octaves):
		var s: float = freq * inv_scale
		var n1: float = _value_noise3(cx * s, sx * s, cz * s, octave)
		var n2: float = _value_noise3(cx * s + 19.3, sz * s, sx * s - 7.1, octave + 17)
		total += amp * (0.5 * (n1 + n2))
		norm += amp
		amp *= persistence
		freq *= lacunarity

	return total / maxf(norm, 0.0001)


func _value_noise3(x: float, y: float, z: float, salt: int) -> float:
	var x0: int = floori(x)
	var y0: int = floori(y)
	var z0: int = floori(z)
	var tx: float = x - float(x0)
	var ty: float = y - float(y0)
	var tz: float = z - float(z0)
	tx = tx * tx * (3.0 - 2.0 * tx)
	ty = ty * ty * (3.0 - 2.0 * ty)
	tz = tz * tz * (3.0 - 2.0 * tz)

	var c000: float = _lattice3(x0, y0, z0, salt)
	var c100: float = _lattice3(x0 + 1, y0, z0, salt)
	var c010: float = _lattice3(x0, y0 + 1, z0, salt)
	var c110: float = _lattice3(x0 + 1, y0 + 1, z0, salt)
	var c001: float = _lattice3(x0, y0, z0 + 1, salt)
	var c101: float = _lattice3(x0 + 1, y0, z0 + 1, salt)
	var c011: float = _lattice3(x0, y0 + 1, z0 + 1, salt)
	var c111: float = _lattice3(x0 + 1, y0 + 1, z0 + 1, salt)

	var x00: float = lerpf(c000, c100, tx)
	var x10: float = lerpf(c010, c110, tx)
	var x01: float = lerpf(c001, c101, tx)
	var x11: float = lerpf(c011, c111, tx)
	return lerpf(lerpf(x00, x10, ty), lerpf(x01, x11, ty), tz)


func _lattice3(x: int, y: int, z: int, salt: int) -> float:
	var h: int = WorldGenerator.hash_coords(
		noise_seed ^ (y * 19349663),
		x,
		z,
		salt * 7919
	)
	return float(h & 0xFFFF) / 65535.0


func _pick_stratified_surface(
	height: int,
	slope: int,
	surface_id: int,
	low_id: int,
	mid_id: int,
	rock_id: int,
	peak_id: int
) -> int:
	var rel: float = float(height - base_height) / maxf(amplitude, 1.0)
	if slope >= 2:
		return rock_id
	if rel >= 0.72:
		return peak_id
	if rel >= 0.45:
		return rock_id
	if rel >= 0.18:
		return mid_id
	if rel <= -0.45:
		return low_id
	return surface_id


func _surface_item_id() -> int:
	if not surface_block.strip_edges().is_empty():
		var resolved: int = BLOCK_IDS.id_for_name(surface_block)
		if resolved >= 0:
			return resolved
	return surface_item


func _subsurface_item_id() -> int:
	if not subsurface_block.strip_edges().is_empty():
		var resolved: int = BLOCK_IDS.id_for_name(subsurface_block)
		if resolved >= 0:
			return resolved
	if subsurface_item >= 0:
		return subsurface_item
	return _surface_item_id()


func _resolve_block_or(block_name: String, fallback: int) -> int:
	var clean := block_name.strip_edges()
	if clean.is_empty():
		return fallback
	var resolved: int = BLOCK_IDS.id_for_name(clean)
	return resolved if resolved >= 0 else fallback

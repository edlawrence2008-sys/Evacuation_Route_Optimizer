class_name CubicPlanetGenerator
extends "res://scripts/world/WorldGenerator.gd"

## Finite 6-faced cube planet generator inspired by Cubism.
##
## Generates seamless 3D terrain across all six faces (+Y, -Y, +X, -X, +Z, -Z),
## all twelve edges, and all eight corners using continuous 3D sphere-projected
## FBM/ridged noise, a configurable crust thickness, optional edge rounding, and
## a central bedrock core at (0, center_y, 0).

const SIZE_CHUNK: int = 16

@export_group("Cube Shape")
## Nominal cube planet diameter in blocks (e.g. 48, 64, 96, 128, 192).
@export var diameter: int = 96
## Center Y of the cube planet in world block coordinates.
@export var center_y: int = 0
## Smoothly bevels the 12 edges and 8 corners by this many blocks (0 = crisp cube).
@export_range(0, 16, 1) var edge_rounding: int = 2
## Solid terrain crust thickness on all 6 faces (keeps interior hollow & fast).
@export_range(2, 24, 1) var crust_thickness: int = 5
## Central bedrock core cube at (0, center_y, 0).
@export var core_enabled: bool = true
@export_range(0, 20, 1) var core_radius: int = 6

@export_group("Terrain")
@export var amplitude: float = 5.0
@export var scale: float = 36.0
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

@export_group("Gravity & Space")
## Opt-in 6-direction cube gravity for the player (default Off).
@export var cube_gravity_enabled: bool = false
@export var space_altitude: float = 48.0
@export var gravity_scale: float = 1.0
@export var edge_camera_tilt: bool = true


func get_id() -> String:
	return "cubic_v1"


func get_version() -> int:
	return 1


func get_params() -> Dictionary:
	return {
		"noise_seed": noise_seed,
		"diameter": diameter,
		"center_y": center_y,
		"edge_rounding": edge_rounding,
		"crust_thickness": crust_thickness,
		"core_enabled": core_enabled,
		"core_radius": core_radius,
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
		"cube_gravity_enabled": cube_gravity_enabled,
		"space_altitude": space_altitude,
		"gravity_scale": gravity_scale,
		"edge_camera_tilt": edge_camera_tilt,
		"bedrock_enabled": bedrock_enabled,
		"bedrock_item": bedrock_item,
		"bedrock_block": bedrock_block,
	}


func apply_params(params: Dictionary) -> void:
	super.apply_params(params)
	diameter = clampi(int(params.get("diameter", diameter)), 24, 256)
	center_y = int(params.get("center_y", center_y))
	edge_rounding = clampi(int(params.get("edge_rounding", edge_rounding)), 0, 16)
	crust_thickness = clampi(int(params.get("crust_thickness", crust_thickness)), 2, 24)
	core_enabled = bool(params.get("core_enabled", core_enabled))
	core_radius = clampi(int(params.get("core_radius", core_radius)), 0, 20)
	amplitude = maxf(0.0, float(params.get("amplitude", amplitude)))
	scale = maxf(8.0, float(params.get("scale", scale)))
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
	cube_gravity_enabled = bool(params.get("cube_gravity_enabled", cube_gravity_enabled))
	space_altitude = clampf(float(params.get("space_altitude", space_altitude)), 16.0, 160.0)
	gravity_scale = clampf(float(params.get("gravity_scale", gravity_scale)), 0.2, 2.5)
	edge_camera_tilt = bool(params.get("edge_camera_tilt", edge_camera_tilt))


func get_cube_gravity_config() -> Dictionary:
	return {
		"enabled": cube_gravity_enabled,
		"center": Vector3(0.0, float(center_y), 0.0),
		"half_size": float(diameter) * 0.5,
		"edge_rounding": float(edge_rounding),
		"space_altitude": space_altitude,
		"gravity_scale": gravity_scale,
		"edge_camera_tilt": edge_camera_tilt,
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


func _outer_extent() -> int:
	return int(ceil(float(diameter) * 0.5 + amplitude)) + 2


func covers(x: int, z: int) -> bool:
	var ext: int = _outer_extent()
	return x >= -ext and x <= ext and z >= -ext and z <= ext


func covers_chunk(chunk: Vector2i) -> bool:
	var ext: int = _outer_extent()
	var origin: Vector2i = chunk * SIZE_CHUNK
	return (
		origin.x <= ext
		and origin.x + SIZE_CHUNK - 1 >= -ext
		and origin.y <= ext
		and origin.y + SIZE_CHUNK - 1 >= -ext
	)


func get_footprint_chunk_rect() -> Rect2i:
	var ext: int = _outer_extent()
	var min_chunk := Vector2i(
		floori(float(-ext) / float(SIZE_CHUNK)),
		floori(float(-ext) / float(SIZE_CHUNK))
	)
	var max_chunk := Vector2i(
		floori(float(ext) / float(SIZE_CHUNK)),
		floori(float(ext) / float(SIZE_CHUNK))
	)
	return Rect2i(min_chunk, max_chunk - min_chunk + Vector2i.ONE)


func get_footprint_chunk_count() -> int:
	var rect := get_footprint_chunk_rect()
	return rect.size.x * rect.size.y


## Reports the +Y surface height at (x, z) so SaveManager spawns the player
## standing upright on top of the cube planet.
func sample_column(x: int, z: int) -> Dictionary:
	if not covers(x, z):
		return {}
	var half_f: float = float(diameter) * 0.5
	var max_y_probe: int = center_y + int(ceil(half_f + amplitude)) + 2
	var min_y_probe: int = center_y + maxi(0, int(floor(half_f - amplitude - float(crust_thickness)))) - 2
	var r: float = minf(float(edge_rounding), half_f * 0.4)

	for y in range(max_y_probe, min_y_probe - 1, -1):
		var d: float = _signed_surface_distance(float(x), float(y - center_y), float(z), half_f, r)
		if d <= 0.0:
			return {
				"height": y,
				"surface_item": _surface_item_id(),
				"subsurface_item": _subsurface_item_id(),
				"depth": crust_thickness,
			}
	return {}


func generate_into_store(
	chunk: Vector2i,
	store,
	context: Dictionary = {}
) -> void:
	if not covers_chunk(chunk):
		return

	var chunk_size: int = int(context.get("chunk_size", 16))
	var min_y: int = int(context.get("min_y", -256))
	var max_y: int = int(context.get("max_y", 255))
	var origin: Vector2i = chunk * chunk_size
	var half_f: float = float(diameter) * 0.5
	var r: float = minf(float(edge_rounding), half_f * 0.4)
	var crust_f: float = float(crust_thickness)
	var max_ext: int = _outer_extent()
	var side_threshold: float = half_f - amplitude - crust_f - 2.0

	var surface: int = _surface_item_id()
	var subsurface: int = _subsurface_item_id()
	var bedrock: int = resolved_bedrock_item()
	var low_id: int = _resolve_block_or(low_block, surface) if elevation_materials else surface
	var mid_id: int = _resolve_block_or(mid_block, surface) if elevation_materials else surface
	var rock_id: int = _resolve_block_or(rock_block, surface) if elevation_materials else surface
	var peak_id: int = _resolve_block_or(peak_block, rock_id) if elevation_materials else surface

	var y_top_hi: int = mini(max_y, center_y + max_ext)
	var y_bot_lo: int = maxi(min_y, center_y - max_ext)
	var y_top_lo: int = maxi(min_y, center_y + int(floor(side_threshold)))
	var y_bot_hi: int = mini(max_y, center_y - int(floor(side_threshold)))
	var core_lo: int = maxi(min_y, center_y - core_radius)
	var core_hi: int = mini(max_y, center_y + core_radius)
	var can_fill: bool = chunk_size == 16 and store.has_method("fill_column_range")

	for lx in chunk_size:
		var wx: int = origin.x + lx
		var ax: int = absi(wx)
		if ax > max_ext:
			continue

		for lz in chunk_size:
			var wz: int = origin.y + lz
			var az: int = absi(wz)
			if az > max_ext:
				continue

			var max_xz: int = maxi(ax, az)
			if float(max_xz) >= side_threshold:
				_emit_y_band(
					store, wx, wz, y_bot_lo, y_top_hi,
					half_f, r, crust_f, surface, subsurface, low_id, mid_id, rock_id, peak_id
				)
			else:
				_emit_y_band(
					store, wx, wz, y_top_lo, y_top_hi,
					half_f, r, crust_f, surface, subsurface, low_id, mid_id, rock_id, peak_id
				)
				_emit_y_band(
					store, wx, wz, y_bot_lo, y_bot_hi,
					half_f, r, crust_f, surface, subsurface, low_id, mid_id, rock_id, peak_id
				)
				if core_enabled and core_radius > 0 and bedrock >= 0 and max_xz <= core_radius:
					if can_fill and core_lo <= core_hi:
						store.fill_column_range(chunk, lx, lz, core_lo, core_hi, bedrock, 0)
					else:
						for y in range(core_lo, core_hi + 1):
							store.set_cell(Vector3i(wx, y, wz), bedrock, 0)


func generate_column(
	chunk: Vector2i,
	context: Dictionary = {}
) -> Array:
	var store_script = preload("res://scripts/world/VoxelSectionStore.gd")
	var store = store_script.new()
	generate_into_store(chunk, store, context)
	return store.get_column_entries(chunk)


func _emit_y_band(
	store,
	wx: int,
	wz: int,
	y_from: int,
	y_to: int,
	half_f: float,
	r: float,
	crust_f: float,
	surface: int,
	subsurface: int,
	low_id: int,
	mid_id: int,
	rock_id: int,
	peak_id: int
) -> void:
	if y_from > y_to:
		return
	var fx: float = float(wx)
	var fz: float = float(wz)
	for y in range(y_from, y_to + 1):
		var dy: float = float(y - center_y)
		var h_off: float = _terrain_offset_3d(fx, dy, fz, half_f)
		var d_surf: float = _rounded_box_sdf(fx, dy, fz, half_f, r) - h_off
		if d_surf > 0.0 or d_surf <= -crust_f:
			continue
		var item_id: int = subsurface
		if d_surf > -1.15:
			if elevation_materials:
				item_id = _pick_stratified_surface(
					h_off, surface, low_id, mid_id, rock_id, peak_id
				)
			else:
				item_id = surface
		store.set_cell(Vector3i(wx, y, wz), item_id, 0)


func _rounded_box_sdf(x: float, y: float, z: float, half_f: float, r: float) -> float:
	var bx: float = half_f - r
	var qx: float = absf(x) - bx
	var qy: float = absf(y) - bx
	var qz: float = absf(z) - bx
	var ox: float = maxf(qx, 0.0)
	var oy: float = maxf(qy, 0.0)
	var oz: float = maxf(qz, 0.0)
	var outside: float = sqrt(ox * ox + oy * oy + oz * oz)
	var inside: float = minf(maxf(qx, maxf(qy, qz)), 0.0)
	return outside + inside - r


func _signed_surface_distance(x: float, y: float, z: float, half_f: float, r: float) -> float:
	return _rounded_box_sdf(x, y, z, half_f, r) - _terrain_offset_3d(x, y, z, half_f)


## Continuous 3D sphere-projected FBM + ridge noise so terrain flows seamlessly
## across all 6 faces, 12 edges, and 8 corners with zero seams.
func _terrain_offset_3d(x: float, y: float, z: float, half_f: float) -> float:
	if amplitude <= 0.001:
		return 0.0
	var len_sq: float = x * x + y * y + z * z
	if len_sq < 0.0001:
		return 0.0
	var inv_len: float = half_f / sqrt(len_sq)
	var sx: float = x * inv_len
	var sy: float = y * inv_len
	var sz: float = z * inv_len

	var n: float = _fbm3(sx, sy, sz)
	n = lerpf(n, 1.0 - absf(2.0 * n - 1.0), ridge_amount)
	if terrace_steps >= 2:
		var steps_f: float = float(terrace_steps)
		var scaled: float = n * steps_f
		var base_step: float = floor(scaled)
		var frac: float = scaled - base_step
		var smooth_frac: float = frac * frac * (3.0 - 2.0 * frac)
		n = (base_step + lerpf(frac, smooth_frac, 0.7)) / steps_f
	return (n - 0.5) * 2.0 * amplitude


func _fbm3(x: float, y: float, z: float) -> float:
	var freq: float = 1.0
	var amp: float = 1.0
	var total: float = 0.0
	var norm: float = 0.0
	var inv_scale: float = 1.0 / maxf(1.0, scale)

	for octave in maxi(1, octaves):
		total += amp * _value_noise3(
			x * freq * inv_scale,
			y * freq * inv_scale,
			z * freq * inv_scale,
			octave
		)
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
	var y0v: float = lerpf(x00, x10, ty)
	var y1v: float = lerpf(x01, x11, ty)
	return lerpf(y0v, y1v, tz)


func _lattice3(x: int, y: int, z: int, salt: int) -> float:
	var h: int = WorldGenerator.hash_coords(
		noise_seed ^ (y * 19349663),
		x,
		z,
		salt * 7919
	)
	return float(h & 0xFFFF) / 65535.0


func _pick_stratified_surface(
	h_off: float,
	surface_id: int,
	low_id: int,
	mid_id: int,
	rock_id: int,
	peak_id: int
) -> int:
	var rel: float = h_off / maxf(amplitude, 1.0)
	if rel >= 0.72:
		return peak_id
	if rel >= 0.42:
		return rock_id
	if rel >= 0.16:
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

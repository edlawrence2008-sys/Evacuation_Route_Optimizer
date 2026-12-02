class_name UprightCubeGenerator
extends "res://scripts/world/WorldGenerator.gd"

## Cubism-style 6-face planet stored as 6 separate upright (+Y up) regions
## spaced along +X (`upright_cube_v1`).
##
## Every face uses standard -Y gravity, so the player, NPCs, A* navigation,
## water, stairs, slabs, and the standard skydome all work natively. Terrain
## heights are sampled from continuous 3D cube-projected noise so every shared
## edge matches seamlessly, and a `seam_padding` skirt around each face previews
## the neighboring face's terrain right past the seam before crossing.

const SIZE_CHUNK: int = 16
const FACE_COUNT: int = 6

## Right-handed orthonormal frames (fwd x right == up) for all 6 cube faces:
## 0=+Y (Top), 1=-Y (Bottom), 2=+X (East), 3=-X (West), 4=+Z (South), 5=-Z (North)
const FACE_UPS: Array[Vector3] = [
	Vector3(0, 1, 0),
	Vector3(0, -1, 0),
	Vector3(1, 0, 0),
	Vector3(-1, 0, 0),
	Vector3(0, 0, 1),
	Vector3(0, 0, -1),
]
const FACE_RIGHTS: Array[Vector3] = [
	Vector3(1, 0, 0),
	Vector3(1, 0, 0),
	Vector3(0, 0, -1),
	Vector3(0, 0, 1),
	Vector3(1, 0, 0),
	Vector3(-1, 0, 0),
]
const FACE_FWDS: Array[Vector3] = [
	Vector3(0, 0, 1),
	Vector3(0, 0, -1),
	Vector3(0, -1, 0),
	Vector3(0, -1, 0),
	Vector3(0, -1, 0),
	Vector3(0, -1, 0),
]

@export_group("Upright Cube Layout")
## Width and depth of each of the 6 square faces in blocks (multiple of 16).
@export var face_size: int = 128
## Extra border blocks rendered around each face showing the adjacent face's
## seamless terrain before the player/NPC crosses the seam.
@export_range(0, 128, 16) var seam_padding: int = 64

@export_group("Terrain")
@export var base_height: int = 0
@export var amplitude: float = 14.0
@export var scale: float = 48.0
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
	return "upright_cube_v1"


func get_version() -> int:
	return 1


func get_face_stride() -> int:
	return face_size + maxi(seam_padding * 2, 64) + 192


func face_center_x(face_idx: int) -> int:
	return face_idx * get_face_stride()


func get_params() -> Dictionary:
	return {
		"noise_seed": noise_seed,
		"face_size": face_size,
		"seam_padding": seam_padding,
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
	var raw_size: int = clampi(int(params.get("face_size", face_size)), 48, 512)
	face_size = maxi(48, (raw_size / 16) * 16)
	seam_padding = clampi(int(params.get("seam_padding", seam_padding)), 0, 128)
	base_height = int(params.get("base_height", base_height))
	amplitude = maxf(0.0, float(params.get("amplitude", amplitude)))
	scale = maxf(12.0, float(params.get("scale", scale)))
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
		"mode": "upright_cube",
		"face_size": float(face_size),
		"half_size": float(face_size) * 0.5,
		"face_stride": float(get_face_stride()),
		"seam_padding": float(seam_padding),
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


func _face_for_world_x(x: int) -> int:
	var stride: int = get_face_stride()
	var idx: int = int(round(float(x) / float(stride)))
	if idx < 0 or idx >= FACE_COUNT:
		return -1
	var half_ext: int = (face_size >> 1) + seam_padding
	if absi(x - idx * stride) > half_ext:
		return -1
	return idx


func covers(x: int, z: int) -> bool:
	var half_ext: int = (face_size >> 1) + seam_padding
	if absi(z) > half_ext:
		return false
	return _face_for_world_x(x) >= 0


func covers_chunk(chunk: Vector2i) -> bool:
	var half_ext: int = (face_size >> 1) + seam_padding
	var ox: int = chunk.x * SIZE_CHUNK
	var oz: int = chunk.y * SIZE_CHUNK
	if oz + SIZE_CHUNK - 1 < -half_ext or oz > half_ext:
		return false
	var stride: int = get_face_stride()
	for f in FACE_COUNT:
		var cx: int = f * stride
		if ox + SIZE_CHUNK - 1 >= cx - half_ext and ox <= cx + half_ext:
			return true
	return false


func get_footprint_chunk_rect() -> Rect2i:
	var half_ext: int = (face_size >> 1) + seam_padding
	var max_x: int = (FACE_COUNT - 1) * get_face_stride() + half_ext
	var min_c := Vector2i(
		floori(float(-half_ext) / float(SIZE_CHUNK)),
		floori(float(-half_ext) / float(SIZE_CHUNK))
	)
	var max_c := Vector2i(
		floori(float(max_x) / float(SIZE_CHUNK)),
		floori(float(half_ext) / float(SIZE_CHUNK))
	)
	return Rect2i(min_c, max_c - min_c + Vector2i.ONE)


func get_footprint_chunk_count() -> int:
	return 0


func sample_column(x: int, z: int) -> Dictionary:
	var face_idx: int = _face_for_world_x(x)
	if face_idx < 0 or not covers(x, z):
		return {}
	var u: float = float(x - face_center_x(face_idx))
	var v: float = float(z)
	return {
		"height": _height_on_face(face_idx, u, v),
		"surface_item": _surface_item_id(),
		"subsurface_item": _subsurface_item_id(),
		"depth": maxi(1, column_depth),
	}


## Maps a local (u, v) crossing past [-half, +half) on `face_idx` onto the exact
## adjacent cube face, returning `{face, world_x, world_z, yaw_delta, velocity}`.
static func cross_face_edge(
	face_idx: int,
	u: float,
	v: float,
	half_size: float,
	face_stride: float,
	velocity: Vector3
) -> Dictionary:
	var up_old: Vector3 = FACE_UPS[face_idx]
	var right_old: Vector3 = FACE_RIGHTS[face_idx]
	var fwd_old: Vector3 = FACE_FWDS[face_idx]

	var target_up: Vector3
	var overshoot: float = 0.0
	var p3_folded: Vector3

	if absf(u) >= absf(v):
		if u > half_size:
			target_up = right_old
			overshoot = u - half_size
			p3_folded = up_old * (half_size - overshoot) + right_old * half_size + fwd_old * clampf(v, -half_size, half_size)
		else:
			target_up = -right_old
			overshoot = -half_size - u
			p3_folded = up_old * (half_size - overshoot) - right_old * half_size + fwd_old * clampf(v, -half_size, half_size)
	else:
		if v > half_size:
			target_up = fwd_old
			overshoot = v - half_size
			p3_folded = up_old * (half_size - overshoot) + fwd_old * half_size + right_old * clampf(u, -half_size, half_size)
		else:
			target_up = -fwd_old
			overshoot = -half_size - v
			p3_folded = up_old * (half_size - overshoot) - fwd_old * half_size + right_old * clampf(u, -half_size, half_size)

	var new_face: int = _face_index_for_up(target_up)
	if new_face < 0:
		return {}

	var up_new: Vector3 = FACE_UPS[new_face]
	var right_new: Vector3 = FACE_RIGHTS[new_face]
	var fwd_new: Vector3 = FACE_FWDS[new_face]

	var u_new: float = clampf(p3_folded.dot(right_new), -half_size + 0.5, half_size - 0.5)
	var v_new: float = clampf(p3_folded.dot(fwd_new), -half_size + 0.5, half_size - 0.5)

	# Fold the old horizontal basis (+X_world = right_old, +Z_world = fwd_old)
	# by the exact 90-degree face transition quaternion Q(up_old -> up_new).
	var fold_q := Quaternion(up_old, up_new)
	var old_right_folded: Vector3 = fold_q * right_old
	var old_fwd_folded: Vector3 = fold_q * fwd_old

	# Project old +X (right_old) into new (right_new, fwd_new) to get exact yaw angle.
	# In Godot rotate_y(theta): +X maps to (cos(theta), -sin(theta)) in (X, Z).
	var rx: float = old_right_folded.dot(right_new)
	var rz: float = old_right_folded.dot(fwd_new)
	var yaw_delta: float = atan2(-rz, rx)

	var vel_3d: Vector3 = old_right_folded * velocity.x + old_fwd_folded * velocity.z
	var new_vel := Vector3(
		vel_3d.dot(right_new),
		velocity.y,
		vel_3d.dot(fwd_new)
	)

	return {
		"face": new_face,
		"u": u_new,
		"v": v_new,
		"world_x": float(new_face) * face_stride + u_new,
		"world_z": v_new,
		"yaw_delta": yaw_delta,
		"velocity": new_vel,
	}


static func _face_index_for_up(up_vec: Vector3) -> int:
	for i in FACE_COUNT:
		if FACE_UPS[i].dot(up_vec) > 0.9:
			return i
	return -1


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
	heights.fill(-1000000)

	for gx in span:
		var sx: int = origin.x + gx - 1
		var face_idx: int = _face_for_world_x(sx)
		if face_idx < 0:
			continue
		var u: float = float(sx - face_center_x(face_idx))
		for gz in span:
			var sz: int = origin.y + gz - 1
			if absi(sz) <= (face_size >> 1) + seam_padding:
				heights[gx + gz * span] = _height_on_face(face_idx, u, float(sz))

	for lx in chunk_size:
		var wx: int = origin.x + lx
		if _face_for_world_x(wx) < 0:
			continue
		for lz in chunk_size:
			var wz: int = origin.y + lz
			var gx: int = lx + 1
			var gz: int = lz + 1
			var top: int = heights[gx + gz * span]
			if top <= -999999:
				continue

			var h_e: int = heights[gx + 1 + gz * span]
			var h_w: int = heights[gx - 1 + gz * span]
			var h_s: int = heights[gx + (gz + 1) * span]
			var h_n: int = heights[gx + (gz - 1) * span]

			var slope: int = maxi(
				maxi(absi(h_e - top) if h_e > -999999 else 0, absi(h_w - top) if h_w > -999999 else 0),
				maxi(absi(h_s - top) if h_s > -999999 else 0, absi(h_n - top) if h_n > -999999 else 0)
			)
			var col_surface: int = surface
			var col_sub: int = subsurface
			if elevation_materials:
				col_surface = _pick_stratified_surface(
					top, slope, surface, low_id, mid_id, rock_id, peak_id
				)
				if slope >= 2:
					col_sub = rock_id

			var min_nb: int = top
			if h_e > -999999:
				min_nb = mini(min_nb, h_e)
			if h_w > -999999:
				min_nb = mini(min_nb, h_w)
			if h_s > -999999:
				min_nb = mini(min_nb, h_s)
			if h_n > -999999:
				min_nb = mini(min_nb, h_n)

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


## Evaluates continuous 3D cube-surface terrain height for local (u, v) on face_idx.
## Seam-padding coordinates outside [-half, +half] fold 90 deg onto the adjacent
## face so the terrain skirt seamlessly matches the neighboring face!
func _height_on_face(face_idx: int, u: float, v: float) -> int:
	var half_f: float = float(face_size) * 0.5
	var up_v: Vector3 = FACE_UPS[face_idx]
	var right_v: Vector3 = FACE_RIGHTS[face_idx]
	var fwd_v: Vector3 = FACE_FWDS[face_idx]

	var p3: Vector3
	if absf(u) <= half_f and absf(v) <= half_f:
		p3 = up_v * half_f + right_v * u + fwd_v * v
	elif absf(u) >= absf(v):
		var over: float = absf(u) - half_f
		var su: float = 1.0 if u >= 0.0 else -1.0
		p3 = up_v * (half_f - over) + right_v * (su * half_f) + fwd_v * clampf(v, -half_f, half_f)
	else:
		var over: float = absf(v) - half_f
		var sv: float = 1.0 if v >= 0.0 else -1.0
		p3 = up_v * (half_f - over) + fwd_v * (sv * half_f) + right_v * clampf(u, -half_f, half_f)

	var p_proj: Vector3 = p3.normalized() * half_f
	var n: float = _fbm3(p_proj.x, p_proj.y, p_proj.z)
	n = lerpf(n, 1.0 - absf(2.0 * n - 1.0), ridge_amount)
	if terrace_steps >= 2:
		var steps_f: float = float(terrace_steps)
		var scaled: float = n * steps_f
		var base_step: float = floor(scaled)
		var frac: float = scaled - base_step
		var smooth_frac: float = frac * frac * (3.0 - 2.0 * frac)
		n = (base_step + lerpf(frac, smooth_frac, 0.7)) / steps_f
	return base_height + floori((n - 0.5) * 2.0 * amplitude)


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

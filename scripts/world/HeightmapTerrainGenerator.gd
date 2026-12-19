class_name HeightmapTerrainGenerator
extends "res://scripts/world/WorldGenerator.gd"

## Deterministic terrain generator supporting both bounded slope-limited worlds
## and huge/unbounded continuous terrain with domain warping, mountain ranges,
## terracing, elevation/slope block stratification, and direct LOD1 sampling.

const SIZE_CHUNK: int = 16

@export_group("Footprint")
@export var footprint_origin: Vector2i = Vector2i(-128, -128)
@export var footprint_size: Vector2i = Vector2i(256, 256)
## When true (or when footprint_size <= 0 on either axis), generates endlessly
## in all directions without allocating a global heightfield lattice.
@export var unbounded: bool = false

@export_group("Terrain")
@export var base_height: int = 0
@export var amplitude: float = 6.0
@export var scale: float = 64.0
@export var octaves: int = 4
@export var persistence: float = 0.5
@export var lacunarity: float = 2.0
## 0 = rolling FBM, 1 = fully ridged. Blended into the height field.
@export var ridge_amount: float = 0.35
## 0..1 domain warping strength for winding ridges, basins, and organic shapes.
@export var warp_strength: float = 0.0
## 0..1 broad continental contrast separating low plains from high mountain ranges.
@export var mountain_boost: float = 0.0
## Number of terrace bands across full height (0 = smooth, 2..12 = mesa/canyon steps).
@export var terrace_steps: int = 0
## Keeps adjacent columns within <= 1 block delta so everything stays walkable.
## Disable for dramatic cliffs and tall peaks.
@export var enforce_walkable_slope: bool = true
## Lattice spacing in blocks (used for legacy bounded small/medium worlds).
@export var coarse_spacing: int = 8

@export_group("Blocks")
@export var surface_item: int = 44
## Optional block name override for the top layer ("grass_normal"). Resolved
## through BlockIds; empty means `surface_item` is used.
@export var surface_block: String = ""
@export var subsurface_item: int = 44
@export var subsurface_block: String = ""
## Stratified surface blocks by elevation and steepness (rocky cliffs, dirt basins).
@export var elevation_materials: bool = false
@export var low_block: String = "dirt_flat"
@export var mid_block: String = "grass_rocky"
@export var rock_block: String = "dirt_rough_rock"
@export var peak_block: String = "grass_rockier"
## When true (new default), fills subsurface blocks down to a standardized
## flat bedrock plane at `world_depth_y` instead of a thin floating shell.
@export var world_depth_enabled: bool = true
@export var world_depth_y: int = -16
@export var column_depth: int = 3
## Bottom slab placed on the low side of a one-block terrain step.
@export var step_slab_item: int = 46
@export var step_slabs_enabled: bool = true

# Coarse lattice cache (only used for small bounded walkable-slope worlds).
var _coarse: PackedFloat32Array = PackedFloat32Array()
var _coarse_nx: int = 0
var _coarse_nz: int = 0
var _coarse_ready: bool = false
var _native_gen: Variant = null
var _native_checked: bool = false


func get_id() -> String:
	return "heightmap_v1"


func get_version() -> int:
	return 3


func get_params() -> Dictionary:
	return {
		"noise_seed": noise_seed,
		"footprint_origin": [footprint_origin.x, footprint_origin.y],
		"footprint_size": [footprint_size.x, footprint_size.y],
		"unbounded": unbounded,
		"base_height": base_height,
		"amplitude": amplitude,
		"scale": scale,
		"octaves": octaves,
		"persistence": persistence,
		"lacunarity": lacunarity,
		"ridge_amount": ridge_amount,
		"warp_strength": warp_strength,
		"mountain_boost": mountain_boost,
		"terrace_steps": terrace_steps,
		"enforce_walkable_slope": enforce_walkable_slope,
		"coarse_spacing": coarse_spacing,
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

	var origin: Variant = params.get("footprint_origin", null)
	if origin is Array and (origin as Array).size() >= 2:
		footprint_origin = Vector2i(int(origin[0]), int(origin[1]))

	var size: Variant = params.get("footprint_size", null)
	if size is Array and (size as Array).size() >= 2:
		footprint_size = Vector2i(int(size[0]), int(size[1]))

	unbounded = bool(params.get("unbounded", unbounded))
	base_height = int(params.get("base_height", base_height))
	amplitude = float(params.get("amplitude", amplitude))
	scale = maxf(1.0, float(params.get("scale", scale)))
	octaves = maxi(1, int(params.get("octaves", octaves)))
	persistence = clampf(float(params.get("persistence", persistence)), 0.0, 1.0)
	lacunarity = maxf(1.0, float(params.get("lacunarity", lacunarity)))
	ridge_amount = clampf(float(params.get("ridge_amount", ridge_amount)), 0.0, 1.0)
	warp_strength = clampf(float(params.get("warp_strength", warp_strength)), 0.0, 1.0)
	mountain_boost = clampf(float(params.get("mountain_boost", mountain_boost)), 0.0, 1.0)
	terrace_steps = clampi(int(params.get("terrace_steps", terrace_steps)), 0, 32)
	enforce_walkable_slope = bool(
		params.get("enforce_walkable_slope", enforce_walkable_slope)
	)
	coarse_spacing = maxi(1, int(params.get("coarse_spacing", coarse_spacing)))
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
	step_slabs_enabled = bool(
		params.get("step_slabs_enabled", step_slabs_enabled)
	)
	invalidate()


func _is_unbounded() -> bool:
	return unbounded or footprint_size.x <= 0 or footprint_size.y <= 0


func _use_continuous_sampling() -> bool:
	return (
		_is_unbounded()
		or footprint_size.x > 512
		or footprint_size.y > 512
		or not enforce_walkable_slope
		or warp_strength > 0.0
		or mountain_boost > 0.0
		or terrace_steps > 0
	)


## `surface_block` wins when set; otherwise the explicit item id is used.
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


## Call after changing exported fields directly (the inspector does not know
## when the cache is stale).
func invalidate() -> void:
	_coarse_ready = false
	_coarse = PackedFloat32Array()


func covers(x: int, z: int) -> bool:
	if _is_unbounded():
		return true
	return (
		x >= footprint_origin.x
		and x < footprint_origin.x + footprint_size.x
		and z >= footprint_origin.y
		and z < footprint_origin.y + footprint_size.y
	)


func covers_chunk(chunk: Vector2i) -> bool:
	if _is_unbounded():
		return true
	var origin := chunk * SIZE_CHUNK
	return (
		origin.x < footprint_origin.x + footprint_size.x
		and origin.x + SIZE_CHUNK > footprint_origin.x
		and origin.y < footprint_origin.y + footprint_size.y
		and origin.y + SIZE_CHUNK > footprint_origin.y
	)


func get_footprint_chunk_count() -> int:
	if _is_unbounded():
		return 0
	var chunks_x: int = int(ceil(float(footprint_size.x) / float(SIZE_CHUNK)))
	var chunks_z: int = int(ceil(float(footprint_size.y) / float(SIZE_CHUNK)))
	return chunks_x * chunks_z


func get_footprint_chunk_rect() -> Rect2i:
	if _is_unbounded():
		return Rect2i()

	var min_chunk := Vector2i(
		floori(float(footprint_origin.x) / float(SIZE_CHUNK)),
		floori(float(footprint_origin.y) / float(SIZE_CHUNK))
	)
	var max_chunk := Vector2i(
		floori(float(footprint_origin.x + footprint_size.x - 1) / float(SIZE_CHUNK)),
		floori(float(footprint_origin.y + footprint_size.y - 1) / float(SIZE_CHUNK))
	)

	return Rect2i(min_chunk, max_chunk - min_chunk + Vector2i.ONE)


func sample_column(x: int, z: int) -> Dictionary:
	if not covers(x, z):
		return {}

	var top: int = _height_at(x, z)
	return {
		"height": top,
		"surface_item": _surface_item_id(),
		"subsurface_item": _subsurface_item_id(),
		"depth": maxi(1, column_depth),
	}


func _ensure_native_gen() -> Variant:
	if not _native_checked:
		_native_checked = true
		if ClassDB.class_exists(&"TerrainNative"):
			_native_gen = ClassDB.instantiate(&"TerrainNative")
	return _native_gen


func prepare_for_threads() -> void:
	super.prepare_for_threads()
	_surface_item_id()
	_subsurface_item_id()
	if elevation_materials:
		BLOCK_IDS.id_for_name(low_block)
		BLOCK_IDS.id_for_name(mid_block)
		BLOCK_IDS.id_for_name(rock_block)
		BLOCK_IDS.id_for_name(peak_block)
	if _use_continuous_sampling():
		_ensure_native_gen()
	else:
		_ensure_coarse()


## Direct zero-dictionary chunk generation into a VoxelSectionStore.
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
	var can_fill_range: bool = chunk_size == 16 and store.has_method("fill_column_range")

	if not _use_continuous_sampling():
		_ensure_coarse()

	var span: int = chunk_size + 2
	var heights := PackedInt32Array()
	if _use_continuous_sampling():
		var native_gen: Variant = _ensure_native_gen()
		if native_gen != null:
			heights = native_gen.generate_span_heights(
				origin.x - 1,
				origin.y - 1,
				span,
				noise_seed,
				base_height,
				amplitude,
				scale,
				octaves,
				persistence,
				lacunarity,
				ridge_amount,
				warp_strength,
				mountain_boost,
				terrace_steps,
				enforce_walkable_slope
			)
			if not _is_unbounded():
				for gx in span:
					for gz in span:
						if not covers(origin.x + gx - 1, origin.y + gz - 1):
							heights[gx + gz * span] = -1000000

	if heights.size() != span * span:
		heights.resize(span * span)
		heights.fill(-1000000)

		for gx in span:
			for gz in span:
				var sample_x: int = origin.x + gx - 1
				var sample_z: int = origin.y + gz - 1

				if covers(sample_x, sample_z):
					heights[gx + gz * span] = _height_at(sample_x, sample_z)

	if _native_gen != null and not elevation_materials and chunk_size == 16 and store.has_method("set_dense_section_raw") and heights.size() == 18 * 18:
		var surface_packed: int = VoxelSectionStore.pack_cell(surface, 0) if surface >= 0 else -1
		var sub_packed: int = VoxelSectionStore.pack_cell(subsurface, 0) if subsurface >= 0 else -1
		var bedrock_packed: int = VoxelSectionStore.pack_cell(bedrock, 0) if bedrock >= 0 else -1
		var slab_packed: int = VoxelSectionStore.pack_cell(step_slab_item, 0) if (step_slabs_enabled and step_slab_item >= 0) else -1
		var sections: Array = _native_gen.build_chunk_sections(
			heights,
			min_y,
			max_y,
			depth,
			world_depth_enabled,
			world_depth_y,
			surface_packed,
			sub_packed,
			bedrock_packed,
			slab_packed
		)
		for entry: Array in sections:
			store.set_dense_section_raw(
				chunk,
				int(entry[0]),
				int(entry[1]),
				int(entry[2]),
				entry[3],
				entry[4]
			)
		return

	var can_uniform_sec: bool = (
		can_fill_range
		and world_depth_enabled
		and not elevation_materials
		and store.has_method("fill_section_uniform")
	)
	var uniform_sub_end_y: int = -2147483648
	if can_uniform_sec:
		var min_top: int = 2147483647
		var all_covered: bool = true
		for lx in 16:
			for lz in 16:
				if not covers(origin.x + lx, origin.y + lz):
					all_covered = false
					break
				var h_val: int = heights[(lx + 1) + (lz + 1) * span]
				if h_val < min_top:
					min_top = h_val
			if not all_covered:
				break
		if all_covered and min_top < 2147483647:
			var bedrock_plane_y: int = clampi(world_depth_y, min_y, max_y)
			var u_from: int = bedrock_plane_y + 1
			var u_to: int = mini(min_top - 1, max_y)
			if u_from <= u_to:
				var sy_u_start: int = int(floor(float(u_from) / 16.0))
				var sy_u_end: int = int(floor(float(u_to) / 16.0))
				for sy_u in range(sy_u_start, sy_u_end + 1):
					var sec_lo: int = sy_u * 16
					var sec_hi: int = sec_lo + 15
					if sec_lo >= u_from and sec_hi <= u_to:
						store.fill_section_uniform(chunk, sy_u, subsurface, 0)
						uniform_sub_end_y = maxi(uniform_sub_end_y, sec_hi)

	for local_x in chunk_size:
		for local_z in chunk_size:
			var world_x: int = origin.x + local_x
			var world_z: int = origin.y + local_z

			if not covers(world_x, world_z):
				continue

			var grid_x: int = local_x + 1
			var grid_z: int = local_z + 1
			var top: int = heights[grid_x + grid_z * span]

			var h_e: int = heights[grid_x + 1 + grid_z * span]
			var h_w: int = heights[grid_x - 1 + grid_z * span]
			var h_s: int = heights[grid_x + (grid_z + 1) * span]
			var h_n: int = heights[grid_x + (grid_z - 1) * span]

			var max_neighbor_delta: int = maxi(
				maxi(absi(h_e - top) if h_e > -999999 else 0, absi(h_w - top) if h_w > -999999 else 0),
				maxi(absi(h_s - top) if h_s > -999999 else 0, absi(h_n - top) if h_n > -999999 else 0)
			)

			var col_surface: int = surface
			var col_sub: int = subsurface
			if elevation_materials:
				col_surface = _pick_stratified_surface(
					top, max_neighbor_delta, surface, low_id, mid_id, rock_id, peak_id
				)
				if max_neighbor_delta >= 2:
					col_sub = rock_id

			var min_neighbor: int = top
			if h_e > -999999:
				min_neighbor = mini(min_neighbor, h_e)
			if h_w > -999999:
				min_neighbor = mini(min_neighbor, h_w)
			if h_s > -999999:
				min_neighbor = mini(min_neighbor, h_s)
			if h_n > -999999:
				min_neighbor = mini(min_neighbor, h_n)

			var col_depth: int = maxi(depth, top - min_neighbor + 1)
			var bottom_y: int = top - col_depth + 1
			var bedrock_y: int = top - col_depth
			if world_depth_enabled:
				var bedrock_plane_y: int = clampi(world_depth_y, min_y, max_y)
				bedrock_y = mini(bedrock_plane_y, top - 1)
				bottom_y = bedrock_y + 1

			if can_fill_range:
				var sub_from: int = maxi(bottom_y, min_y)
				if uniform_sub_end_y >= sub_from:
					sub_from = uniform_sub_end_y + 1
				var sub_to: int = mini(top - 1, max_y)
				if sub_from <= sub_to:
					store.fill_column_range(
						chunk,
						local_x,
						local_z,
						sub_from,
						sub_to,
						col_sub,
						0
					)
				if top >= min_y and top <= max_y:
					store.set_cell(Vector3i(world_x, top, world_z), col_surface, 0)
			else:
				for y: int in range(top, bottom_y - 1, -1):
					if y < min_y or y > max_y:
						continue
					store.set_cell(
						Vector3i(world_x, y, world_z),
						col_surface if y == top else col_sub,
						0
					)

			if bedrock >= 0 and bedrock_y >= min_y and bedrock_y <= max_y:
				store.set_cell(Vector3i(world_x, bedrock_y, world_z), bedrock, 0)

			if not step_slabs_enabled or step_slab_item < 0:
				continue

			var has_step_up: bool = (
				h_e == top + 1
				or h_w == top + 1
				or h_s == top + 1
				or h_n == top + 1
			)
			if not has_step_up:
				continue

			var slab_y: int = top + 1
			if slab_y >= min_y and slab_y <= max_y:
				store.set_cell(Vector3i(world_x, slab_y, world_z), step_slab_item, 0)


func generate_column(
	chunk: Vector2i,
	context: Dictionary = {}
) -> Array:
	var result: Array = []
	if not covers_chunk(chunk):
		return result

	var chunk_size: int = int(context.get("chunk_size", 16))
	var min_y: int = int(context.get("min_y", -256))
	var max_y: int = int(context.get("max_y", 255))
	var origin: Vector2i = chunk * chunk_size
	var depth: int = maxi(1, column_depth)
	var surface: int = _surface_item_id()
	var subsurface: int = _subsurface_item_id()
	var low_id: int = _resolve_block_or(low_block, surface) if elevation_materials else surface
	var mid_id: int = _resolve_block_or(mid_block, surface) if elevation_materials else surface
	var rock_id: int = _resolve_block_or(rock_block, surface) if elevation_materials else surface
	var peak_id: int = _resolve_block_or(peak_block, rock_id) if elevation_materials else surface

	if not _use_continuous_sampling():
		_ensure_coarse()

	# Sample the chunk plus a one-cell border once, so step detection and slope
	# classification do not re-evaluate the height field per neighbor.
	var span: int = chunk_size + 2
	var heights := PackedInt32Array()
	if _use_continuous_sampling():
		var native_gen: Variant = _ensure_native_gen()
		if native_gen != null:
			heights = native_gen.generate_span_heights(
				origin.x - 1,
				origin.y - 1,
				span,
				noise_seed,
				base_height,
				amplitude,
				scale,
				octaves,
				persistence,
				lacunarity,
				ridge_amount,
				warp_strength,
				mountain_boost,
				terrace_steps,
				enforce_walkable_slope
			)
			if not _is_unbounded():
				for gx in span:
					for gz in span:
						if not covers(origin.x + gx - 1, origin.y + gz - 1):
							heights[gx + gz * span] = -1000000

	if heights.size() != span * span:
		heights.resize(span * span)
		heights.fill(-1000000)

		for gx in span:
			for gz in span:
				var sample_x: int = origin.x + gx - 1
				var sample_z: int = origin.y + gz - 1

				if covers(sample_x, sample_z):
					heights[gx + gz * span] = _height_at(sample_x, sample_z)

	for local_x in chunk_size:
		for local_z in chunk_size:
			var world_x: int = origin.x + local_x
			var world_z: int = origin.y + local_z

			if not covers(world_x, world_z):
				continue

			var grid_x: int = local_x + 1
			var grid_z: int = local_z + 1
			var top: int = heights[grid_x + grid_z * span]

			var h_e: int = heights[grid_x + 1 + grid_z * span]
			var h_w: int = heights[grid_x - 1 + grid_z * span]
			var h_s: int = heights[grid_x + (grid_z + 1) * span]
			var h_n: int = heights[grid_x + (grid_z - 1) * span]

			var max_neighbor_delta: int = maxi(
				maxi(absi(h_e - top) if h_e > -999999 else 0, absi(h_w - top) if h_w > -999999 else 0),
				maxi(absi(h_s - top) if h_s > -999999 else 0, absi(h_n - top) if h_n > -999999 else 0)
			)

			var col_surface: int = surface
			var col_sub: int = subsurface
			if elevation_materials:
				col_surface = _pick_stratified_surface(
					top, max_neighbor_delta, surface, low_id, mid_id, rock_id, peak_id
				)
				if max_neighbor_delta >= 2:
					col_sub = rock_id

			# Fill cliff risers down to the lowest neighbor so steep cliffs have
			# no exposed gaps instead of stopping at `column_depth`.
			var min_neighbor: int = top
			for nh: int in [h_e, h_w, h_s, h_n]:
				if nh > -999999:
					min_neighbor = mini(min_neighbor, nh)
			var col_depth: int = maxi(depth, top - min_neighbor + 1)
			var bottom_y: int = top - col_depth + 1
			var bedrock_y: int = top - col_depth
			if world_depth_enabled:
				var bedrock_plane_y: int = clampi(world_depth_y, min_y, max_y)
				bedrock_y = mini(bedrock_plane_y, top - 1)
				bottom_y = bedrock_y + 1

			for y: int in range(top, bottom_y - 1, -1):
				if y < min_y or y > max_y:
					continue

				result.append({
					"position": Vector3i(world_x, y, world_z),
					"item": col_surface if y == top else col_sub,
					"orientation": 0,
				})

			_append_bedrock(
				result,
				world_x,
				world_z,
				bedrock_y,
				min_y,
				max_y
			)

			if not step_slabs_enabled or step_slab_item < 0:
				continue

			var has_step_up: bool = (
				h_e == top + 1
				or h_w == top + 1
				or h_s == top + 1
				or h_n == top + 1
			)

			if not has_step_up:
				continue

			var slab_y: int = top + 1

			if slab_y < min_y or slab_y > max_y:
				continue

			result.append({
				"position": Vector3i(world_x, slab_y, world_z),
				"item": step_slab_item,
				"orientation": 0,
			})

	return result


## Direct LOD1 (2x2x2 coarse voxel) mip sampler for fast far-horizon rendering
## without generating all 256 full-resolution columns per chunk.
func sample_lod1_mip(chunk: Vector2i, _context: Dictionary = {}) -> Dictionary:
	var out: Dictionary = {}
	if not covers_chunk(chunk):
		return out

	if not _use_continuous_sampling():
		_ensure_coarse()

	var surface: int = _surface_item_id()
	var subsurface: int = _subsurface_item_id()
	var low_id: int = _resolve_block_or(low_block, surface) if elevation_materials else surface
	var mid_id: int = _resolve_block_or(mid_block, surface) if elevation_materials else surface
	var rock_id: int = _resolve_block_or(rock_block, surface) if elevation_materials else surface
	var peak_id: int = _resolve_block_or(peak_block, rock_id) if elevation_materials else surface

	var origin: Vector2i = chunk * SIZE_CHUNK
	var coarse_depths := PackedInt32Array()
	if _use_continuous_sampling():
		var native_gen: Variant = _ensure_native_gen()
		if native_gen != null and native_gen.has_method("generate_stepped_heights"):
			coarse_depths = native_gen.generate_stepped_heights(
				origin.x - 1,
				origin.y - 1,
				10,
				2,
				noise_seed,
				base_height,
				amplitude,
				scale,
				octaves,
				persistence,
				lacunarity,
				ridge_amount,
				warp_strength,
				mountain_boost,
				terrace_steps,
				enforce_walkable_slope
			)
			if not _is_unbounded() and coarse_depths.size() == 100:
				for gx: int in 10:
					for gz: int in 10:
						var wx: int = origin.x + (gx - 1) * 2 + 1
						var wz: int = origin.y + (gz - 1) * 2 + 1
						if not covers(wx, wz):
							coarse_depths[gx + gz * 10] = -1000000

	if coarse_depths.size() != 100:
		coarse_depths.resize(100) # 10 x 10 grid (8x8 interior + 1-coarse border)
		coarse_depths.fill(-1000000)

		for gx: int in 10:
			for gz: int in 10:
				var wx: int = origin.x + (gx - 1) * 2 + 1
				var wz: int = origin.y + (gz - 1) * 2 + 1
				if covers(wx, wz):
					coarse_depths[gx + gz * 10] = _height_at(wx, wz)

	var min_layers: int = maxi(1, ceili(float(maxi(1, column_depth)) * 0.5))
	var cx_base: int = chunk.x * 8
	var cz_base: int = chunk.y * 8

	for lx: int in 8:
		for lz: int in 8:
			var gx: int = lx + 1
			var gz: int = lz + 1
			var h: int = coarse_depths[gx + gz * 10]
			if h <= -999999:
				continue

			var h_e: int = coarse_depths[gx + 1 + gz * 10]
			var h_w: int = coarse_depths[gx - 1 + gz * 10]
			var h_s: int = coarse_depths[gx + (gz + 1) * 10]
			var h_n: int = coarse_depths[gx + (gz - 1) * 10]

			var slope_estimate: int = 0
			var min_nb_h: int = h
			for nh: int in [h_e, h_w, h_s, h_n]:
				if nh > -999999:
					slope_estimate = maxi(slope_estimate, int(ceil(float(absi(nh - h)) * 0.5)))
					min_nb_h = mini(min_nb_h, nh)

			var col_surface: int = surface
			var col_sub: int = subsurface
			if elevation_materials:
				col_surface = _pick_stratified_surface(
					h, slope_estimate, surface, low_id, mid_id, rock_id, peak_id
				)
				if slope_estimate >= 2:
					col_sub = rock_id

			var top_cy: int = floori(float(h) * 0.5)
			var min_nb_cy: int = floori(float(min_nb_h) * 0.5)
			var bottom_cy: int = mini(top_cy - min_layers + 1, min_nb_cy)
			if world_depth_enabled:
				var plane_cy: int = floori(float(world_depth_y) * 0.5)
				bottom_cy = maxi(bottom_cy, plane_cy)

			for cy: int in range(bottom_cy, top_cy + 1):
				out[Vector3i(cx_base + lx, cy, cz_base + lz)] = (
					col_surface if cy == top_cy else col_sub
				)

	return out


## Direct aligned super-chunk column sampler for far-horizon rings.
func sample_lod_region_columns(
	region_origin_chunk: Vector2i,
	span_chunks: int,
	step: int,
	active_mask: PackedByteArray = PackedByteArray()
) -> Dictionary:
	return _sample_lod_columns_internal(region_origin_chunk, span_chunks, step, active_mask)


## Direct aligned super-chunk sampler for far-horizon rings (LOD3 step=8 / span=8,
## LOD4 step=16 / span=16). Returns an 18x18 padded snapshot (`snap_items` plus
## `origin`, `dims`, `snap_origin`, `snap_dims`, `snap_slice`) or `{}` if empty.
func sample_lod_region_mip(
	region_origin_chunk: Vector2i,
	span_chunks: int,
	step: int,
	active_mask: PackedByteArray = PackedByteArray()
) -> Dictionary:
	var cols: Dictionary = _sample_lod_columns_internal(
		region_origin_chunk,
		span_chunks,
		step,
		active_mask
	)
	if cols.is_empty():
		return {}

	var col_top: PackedInt32Array = cols["col_top"]
	var col_bot: PackedInt32Array = cols["col_bot"]
	var col_surf_arr: PackedInt32Array = cols["surf_items"]
	var col_sub_arr: PackedInt32Array = cols["sub_items"]
	var grid_span: int = int(cols["grid_span"])
	var coarse_per_side: int = int(cols["coarse_per_side"])
	var y_min: int = int(cols["y_min"])
	var y_max: int = int(cols["y_max"])
	var origin_xz: Vector2i = cols["origin_xz"]

	var origin := Vector3i(origin_xz.x, y_min, origin_xz.y)
	var dims := Vector3i(coarse_per_side, y_max - y_min + 1, coarse_per_side)
	var snap_origin: Vector3i = origin - Vector3i.ONE
	var snap_dims: Vector3i = dims + Vector3i(2, 2, 2)
	var snap_slice: int = snap_dims.x * snap_dims.z
	var snap_items := PackedInt32Array()
	snap_items.resize(snap_dims.x * snap_dims.y * snap_dims.z)
	snap_items.fill(-1)

	for gx in grid_span:
		for gz in grid_span:
			var gidx: int = gx + gz * grid_span
			var top_cy: int = col_top[gidx]
			if top_cy <= -999999:
				continue
			var bot_cy: int = col_bot[gidx]
			var is_border: bool = (
				gx == 0 or gx == grid_span - 1
				or gz == 0 or gz == grid_span - 1
			)
			var fill_from: int = maxi(bot_cy, y_min) if is_border else bot_cy
			var fill_to: int = mini(top_cy, y_max) if is_border else top_cy
			var col_surface: int = col_surf_arr[gidx]
			var col_sub: int = col_sub_arr[gidx]
			var xz_base: int = gx + gz * snap_dims.x
			for cy in range(fill_from, fill_to + 1):
				var ly: int = cy - snap_origin.y
				snap_items[xz_base + ly * snap_slice] = (
					col_surface if cy == top_cy else col_sub
				)

	return {
		"origin": origin,
		"dims": dims,
		"snap_origin": snap_origin,
		"snap_dims": snap_dims,
		"snap_slice": snap_slice,
		"snap_items": snap_items,
	}


func _sample_lod_columns_internal(
	region_origin_chunk: Vector2i,
	span_chunks: int,
	step: int,
	active_mask: PackedByteArray = PackedByteArray()
) -> Dictionary:
	var region_size_chunks := Vector2i(span_chunks, span_chunks)
	var origin_world: Vector2i = region_origin_chunk * SIZE_CHUNK
	if not _is_unbounded():
		var end_world: Vector2i = (region_origin_chunk + region_size_chunks) * SIZE_CHUNK
		if (
			end_world.x <= footprint_origin.x
			or origin_world.x >= footprint_origin.x + footprint_size.x
			or end_world.y <= footprint_origin.y
			or origin_world.y >= footprint_origin.y + footprint_size.y
		):
			return {}

	if not _use_continuous_sampling():
		_ensure_coarse()

	var surface: int = _surface_item_id()
	var subsurface: int = _subsurface_item_id()
	var low_id: int = _resolve_block_or(low_block, surface) if elevation_materials else surface
	var mid_id: int = _resolve_block_or(mid_block, surface) if elevation_materials else surface
	var rock_id: int = _resolve_block_or(rock_block, surface) if elevation_materials else surface
	var peak_id: int = _resolve_block_or(peak_block, rock_id) if elevation_materials else surface

	var coarse_per_side: int = maxi(1, int((span_chunks * SIZE_CHUNK) / float(step)))
	var grid_span: int = coarse_per_side + 2
	var half_step: int = step >> 1
	var heights := PackedInt32Array()
	if _use_continuous_sampling():
		var native_gen: Variant = _ensure_native_gen()
		if native_gen != null and native_gen.has_method("generate_stepped_heights"):
			heights = native_gen.generate_stepped_heights(
				origin_world.x - step + half_step,
				origin_world.y - step + half_step,
				grid_span,
				step,
				noise_seed,
				base_height,
				amplitude,
				scale,
				octaves,
				persistence,
				lacunarity,
				ridge_amount,
				warp_strength,
				mountain_boost,
				terrace_steps,
				enforce_walkable_slope
			)
			if not _is_unbounded() and heights.size() == grid_span * grid_span:
				for gx in grid_span:
					for gz in grid_span:
						var wx: int = origin_world.x + (gx - 1) * step + half_step
						var wz: int = origin_world.y + (gz - 1) * step + half_step
						if not covers(wx, wz):
							heights[gx + gz * grid_span] = -1000000

	if heights.size() != grid_span * grid_span:
		heights.resize(grid_span * grid_span)
		heights.fill(-1000000)

		for gx in grid_span:
			for gz in grid_span:
				var wx: int = origin_world.x + (gx - 1) * step + half_step
				var wz: int = origin_world.y + (gz - 1) * step + half_step
				if covers(wx, wz):
					heights[gx + gz * grid_span] = _height_at(wx, wz)

	var min_layers: int = maxi(1, ceili(float(maxi(1, column_depth)) / float(step)))
	var plane_cy: int = floori(float(world_depth_y) / float(step))
	var cell_count: int = grid_span * grid_span
	var col_top := PackedInt32Array()
	var col_bot := PackedInt32Array()
	var col_surf_arr := PackedInt32Array()
	var col_sub_arr := PackedInt32Array()
	col_top.resize(cell_count)
	col_bot.resize(cell_count)
	col_surf_arr.resize(cell_count)
	col_sub_arr.resize(cell_count)
	col_top.fill(-1000000)

	var y_min: int = 1 << 30
	var y_max: int = -(1 << 30)
	var has_mask: bool = active_mask.size() == coarse_per_side * coarse_per_side

	for gx in grid_span:
		for gz in grid_span:
			var gidx: int = gx + gz * grid_span
			var h: int = heights[gidx]
			if h <= -999999:
				continue

			var is_interior: bool = (
				gx >= 1 and gx <= coarse_per_side
				and gz >= 1 and gz <= coarse_per_side
			)
			if is_interior and has_mask:
				if active_mask[(gx - 1) + (gz - 1) * coarse_per_side] == 0:
					continue

			var slope_estimate: int = 0
			var min_nb_h: int = h
			if gx + 1 < grid_span:
				var he: int = heights[gidx + 1]
				if he > -999999:
					slope_estimate = maxi(slope_estimate, int(ceil(float(absi(he - h)) / float(step))))
					min_nb_h = mini(min_nb_h, he)
			if gx - 1 >= 0:
				var hw: int = heights[gidx - 1]
				if hw > -999999:
					slope_estimate = maxi(slope_estimate, int(ceil(float(absi(hw - h)) / float(step))))
					min_nb_h = mini(min_nb_h, hw)
			if gz + 1 < grid_span:
				var hs: int = heights[gidx + grid_span]
				if hs > -999999:
					slope_estimate = maxi(slope_estimate, int(ceil(float(absi(hs - h)) / float(step))))
					min_nb_h = mini(min_nb_h, hs)
			if gz - 1 >= 0:
				var hn: int = heights[gidx - grid_span]
				if hn > -999999:
					slope_estimate = maxi(slope_estimate, int(ceil(float(absi(hn - h)) / float(step))))
					min_nb_h = mini(min_nb_h, hn)

			var col_surface: int = surface
			var col_sub: int = subsurface
			if elevation_materials:
				col_surface = _pick_stratified_surface(
					h, slope_estimate, surface, low_id, mid_id, rock_id, peak_id
				)
				if slope_estimate >= 2:
					col_sub = rock_id

			var top_cy: int = floori(float(h) / float(step))
			var min_nb_cy: int = floori(float(min_nb_h) / float(step))
			var bottom_cy: int = mini(top_cy - min_layers + 1, min_nb_cy)
			if world_depth_enabled:
				bottom_cy = maxi(bottom_cy, plane_cy)

			col_top[gidx] = top_cy
			col_bot[gidx] = bottom_cy
			col_surf_arr[gidx] = col_surface
			col_sub_arr[gidx] = col_sub

			if is_interior:
				y_min = mini(y_min, bottom_cy)
				y_max = maxi(y_max, top_cy)

	if y_min > y_max:
		return {}

	var coarse_per_chunk: int = int(SIZE_CHUNK / float(step))
	return {
		"mode": "columns",
		"col_top": col_top,
		"col_bot": col_bot,
		"world_heights": heights,
		"surf_items": col_surf_arr,
		"sub_items": col_sub_arr,
		"grid_span": grid_span,
		"coarse_per_side": coarse_per_side,
		"y_min": y_min,
		"y_max": y_max,
		"origin_xz": Vector2i(
			region_origin_chunk.x * coarse_per_chunk,
			region_origin_chunk.y * coarse_per_chunk
		),
	}


func _pick_stratified_surface(
	height: int,
	slope: int,
	surface_id: int,
	low_id: int,
	mid_id: int,
	rock_id: int,
	peak_id: int
) -> int:
	var amp_ref: float = maxf(amplitude, 1.0)
	var rel: float = float(height - base_height) / amp_ref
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


# ---------------------------------------------------------------------------
# Height field
# ---------------------------------------------------------------------------

func _ensure_coarse() -> void:
	if _coarse_ready:
		return
	if _is_unbounded():
		_coarse_ready = true
		return

	var spacing: int = maxi(1, coarse_spacing)
	var size_x: int = maxi(1, footprint_size.x)
	var size_z: int = maxi(1, footprint_size.y)

	_coarse_nx = int(ceil(float(size_x) / float(spacing))) + 1
	_coarse_nz = int(ceil(float(size_z) / float(spacing))) + 1
	_coarse_nx = maxi(2, _coarse_nx)
	_coarse_nz = maxi(2, _coarse_nz)

	var count: int = _coarse_nx * _coarse_nz
	_coarse = PackedFloat32Array()
	_coarse.resize(count)

	for gz in _coarse_nz:
		var base_row: int = gz * _coarse_nx
		var world_z: int = footprint_origin.y + gz * spacing

		for gx in _coarse_nx:
			var world_x: int = footprint_origin.x + gx * spacing
			var n: float = _fbm(world_x, world_z)
			n = lerpf(n, 1.0 - absf(2.0 * n - 1.0), ridge_amount)
			_coarse[base_row + gx] = (
				float(base_height) + (n - 0.5) * 2.0 * amplitude
			)

	_lipschitz_project(float(spacing))
	_coarse_ready = true


## Exact 4-neighbour min-plus projection:
## h[i] = min over all nodes j of (h0[j] + spacing * |i-j|_1).
## The result is Lipschitz along both axes, so bilinear interpolation changes
## by at most `spacing / spacing = 1` block per cell.
func _lipschitz_project(step: float) -> void:
	for gz in _coarse_nz:
		var base_row: int = gz * _coarse_nx

		for gx in _coarse_nx:
			var index: int = base_row + gx
			var value: float = _coarse[index]

			if gx > 0:
				value = minf(value, _coarse[index - 1] + step)
			if gz > 0:
				value = minf(value, _coarse[index - _coarse_nx] + step)

			_coarse[index] = value

	for gz in range(_coarse_nz - 1, -1, -1):
		var base_row: int = gz * _coarse_nx

		for gx in range(_coarse_nx - 1, -1, -1):
			var index: int = base_row + gx
			var value: float = _coarse[index]

			if gx < _coarse_nx - 1:
				value = minf(value, _coarse[index + 1] + step)
			if gz < _coarse_nz - 1:
				value = minf(value, _coarse[index + _coarse_nx] + step)

			_coarse[index] = value


func _height_at(x: int, z: int) -> int:
	if _use_continuous_sampling():
		return floori(_continuous_height_float(x, z))

	_ensure_coarse()

	var spacing: float = float(maxi(1, coarse_spacing))
	var fx: float = float(x - footprint_origin.x) / spacing
	var fz: float = float(z - footprint_origin.y) / spacing

	var x0: int = clampi(floori(fx), 0, _coarse_nx - 2)
	var z0: int = clampi(floori(fz), 0, _coarse_nz - 2)
	var tx: float = clampf(fx - float(x0), 0.0, 1.0)
	var tz: float = clampf(fz - float(z0), 0.0, 1.0)

	var row0: int = z0 * _coarse_nx
	var row1: int = (z0 + 1) * _coarse_nx

	var h00: float = _coarse[row0 + x0]
	var h10: float = _coarse[row0 + x0 + 1]
	var h01: float = _coarse[row1 + x0]
	var h11: float = _coarse[row1 + x0 + 1]

	var top: float = lerpf(
		lerpf(h00, h10, tx),
		lerpf(h01, h11, tx),
		tz
	)
	return floori(top)


func _continuous_height_float(x: int, z: int) -> float:
	var inv_scale: float = 1.0 / maxf(1.0, scale)
	var sx: float = float(x)
	var sz: float = float(z)
	var warp_gain: float = 1.0

	if warp_strength > 0.0:
		var warp_scale: float = scale * 1.4
		var warp_inv: float = 1.0 / maxf(1.0, warp_scale)
		var warp_amp: float = scale * 0.55 * warp_strength
		var wx_n: float = _value_noise(sx * warp_inv, sz * warp_inv, 31) - 0.5
		var wz_n: float = _value_noise(sx * warp_inv + 37.0, sz * warp_inv - 19.0, 47) - 0.5
		sx += wx_n * warp_amp * 2.0
		sz += wz_n * warp_amp * 2.0
		warp_gain += warp_amp * 3.0 * warp_inv

	var n: float = _fbm_float(sx, sz)
	n = lerpf(n, 1.0 - absf(2.0 * n - 1.0), ridge_amount)

	var mask: float = 1.0
	var boost_slope_add: float = 0.0
	if mountain_boost > 0.0:
		var cont_inv: float = 1.0 / maxf(1.0, scale * 2.5)
		var c_noise: float = _value_noise(float(x) * cont_inv + 11.0, float(z) * cont_inv - 23.0, 97)
		var shaped: float = lerpf(0.20, 1.0, pow(clampf(c_noise, 0.0, 1.0), 1.6))
		mask = lerpf(1.0, shaped, mountain_boost)
		boost_slope_add = mountain_boost * 1.5 * cont_inv

	if terrace_steps >= 2:
		var steps_f: float = float(terrace_steps)
		var scaled: float = n * steps_f
		var base_step: float = floor(scaled)
		var frac: float = scaled - base_step
		var smooth_frac: float = frac * frac * (3.0 - 2.0 * frac)
		n = (base_step + lerpf(frac, smooth_frac, 0.7)) / steps_f

	var eff_amp: float = amplitude
	if enforce_walkable_slope and eff_amp > 0.0:
		# Smoothstep max single-axis derivative is 1.5 per lattice unit.
		var freq: float = 1.0
		var oct_amp: float = 1.0
		var amp_norm: float = 0.0
		var deriv_sum: float = 0.0
		for _o in maxi(1, octaves):
			deriv_sum += oct_amp * freq * inv_scale * 1.5
			amp_norm += oct_amp
			oct_amp *= clampf(persistence, 0.0, 1.0)
			freq *= maxf(1.0, lacunarity)
		var fbm_deriv: float = (deriv_sum / maxf(amp_norm, 0.0001)) * (1.0 + ridge_amount) * warp_gain
		if terrace_steps >= 2:
			fbm_deriv *= 1.5
		var max_dh_per_block: float = 2.0 * eff_amp * (fbm_deriv * mask + boost_slope_add)
		if max_dh_per_block > 0.88:
			eff_amp *= 0.88 / max_dh_per_block

	return float(base_height) + (n - 0.5) * 2.0 * eff_amp * mask


func _fbm(x: int, z: int) -> float:
	return _fbm_float(float(x), float(z))


## Value-noise FBM in [0, 1]. No shared RNG; every lattice value comes from the
## coordinate hash, so the result is stable across processes and call orders.
func _fbm_float(x: float, z: float) -> float:
	var frequency: float = 1.0
	var octave_amplitude: float = 1.0
	var total: float = 0.0
	var normaliser: float = 0.0
	var scale_inv: float = 1.0 / maxf(1.0, scale)

	for octave in maxi(1, octaves):
		total += octave_amplitude * _value_noise(
			x * frequency * scale_inv,
			z * frequency * scale_inv,
			octave
		)
		normaliser += octave_amplitude
		octave_amplitude *= clampf(persistence, 0.0, 1.0)
		frequency *= maxf(1.0, lacunarity)

	return total / maxf(normaliser, 0.0001)


func _value_noise(x: float, z: float, salt: int) -> float:
	var x0: int = floori(x)
	var z0: int = floori(z)
	var tx: float = x - float(x0)
	var tz: float = z - float(z0)

	# Smoothstep keeps the interpolant C1 and reduces visible lattice creases.
	tx = tx * tx * (3.0 - 2.0 * tx)
	tz = tz * tz * (3.0 - 2.0 * tz)

	var v00: float = _lattice(x0, z0, salt)
	var v10: float = _lattice(x0 + 1, z0, salt)
	var v01: float = _lattice(x0, z0 + 1, salt)
	var v11: float = _lattice(x0 + 1, z0 + 1, salt)

	return lerpf(lerpf(v00, v10, tx), lerpf(v01, v11, tx), tz)


func _lattice(x: int, z: int, salt: int) -> float:
	var h: int = WorldGenerator.hash_coords(noise_seed, x, z, salt * 7919)
	return float(h & 0xFFFF) / 65535.0

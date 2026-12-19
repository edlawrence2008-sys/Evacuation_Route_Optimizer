class_name TectonicWorldGenerator
extends WorldGenerator

## 3D geological terrain generator driven by JSON worldgen packs and C++
## WorldgenNative (density graph + multi-noise biomes + surface/strata rules).
##
## Produces tectonic continents, folded mountain chains, finite-difference
## ridge gullies, 4-quadrant regional landforms, 3D caves/overhangs, and
## underground rivers, while exposing direct coarse sampling for LOD1-LOD4.

const SECTION_STORE = preload("res://scripts/world/VoxelSectionStore.gd")
const PACK_LOADER = preload("res://scripts/world/worldgen/WorldgenPackLoader.gd")
const FEATURE_SCATTERER = preload("res://scripts/world/worldgen/FeatureScatterer.gd")

const SIZE_CHUNK: int = 16
const DEFAULT_MIN_Y: int = -32
const DEFAULT_MAX_Y: int = 191

@export_group("Footprint")
@export var footprint_origin: Vector2i = Vector2i(-256, -256)
@export var footprint_size: Vector2i = Vector2i(512, 512)
@export var unbounded: bool = false

@export_group("Worldgen Pack")
@export var pack_path: String = "res://data/worldgen/base"
@export var extra_pack_paths: Array[String] = []
@export var sea_level: int = 0
@export var ocean_enabled: bool = true
@export var vertical_scale: float = 1.0
@export var caves_enabled: bool = true
@export var underground_rivers_enabled: bool = true
@export var ultrasmooth: bool = false
@export var rivers_enabled: bool = true
@export var river_cell_step: int = 4
@export var river_min_accumulation: float = 24.0
@export var features_enabled: bool = true
@export var world_depth_y: int = -32
@export var max_terrain_y: int = 191
@export var default_stone_block: String = "dirt_rough_rock_1"

var _native: RefCounted = null
var _compiled_key: String = ""
var _default_stone_item: int = -1
var _default_stone_packed: int = -1
var _watershed_stats: Dictionary = {}
var _water_lod_item: int = -1


func get_id() -> String:
	return "tectonic_v1"


func get_version() -> int:
	return 1


func get_params() -> Dictionary:
	var params: Dictionary = super.get_params()
	params["footprint_origin"] = [footprint_origin.x, footprint_origin.y]
	params["footprint_size"] = [footprint_size.x, footprint_size.y]
	params["unbounded"] = unbounded
	params["pack_path"] = pack_path
	params["extra_pack_paths"] = extra_pack_paths.duplicate()
	params["sea_level"] = sea_level
	params["ocean_enabled"] = ocean_enabled
	params["vertical_scale"] = vertical_scale
	params["caves_enabled"] = caves_enabled
	params["underground_rivers_enabled"] = underground_rivers_enabled
	params["ultrasmooth"] = ultrasmooth
	params["rivers_enabled"] = rivers_enabled
	params["river_cell_step"] = river_cell_step
	params["river_min_accumulation"] = river_min_accumulation
	params["features_enabled"] = features_enabled
	params["world_depth_y"] = world_depth_y
	params["max_terrain_y"] = max_terrain_y
	params["default_stone_block"] = default_stone_block
	return params


func apply_params(params: Dictionary) -> void:
	super.apply_params(params)
	var origin: Variant = params.get("footprint_origin", null)
	if origin is Array and (origin as Array).size() >= 2:
		footprint_origin = Vector2i(int(origin[0]), int(origin[1]))
	var size: Variant = params.get("footprint_size", null)
	if size is Array and (size as Array).size() >= 2:
		footprint_size = Vector2i(int(size[0]), int(size[1]))
	unbounded = bool(params.get("unbounded", unbounded))
	pack_path = String(params.get("pack_path", pack_path))
	var extras: Variant = params.get("extra_pack_paths", extra_pack_paths)
	if extras is Array:
		extra_pack_paths = []
		for p in (extras as Array):
			extra_pack_paths.append(String(p))
	sea_level = int(params.get("sea_level", sea_level))
	ocean_enabled = bool(params.get("ocean_enabled", ocean_enabled))
	vertical_scale = float(params.get("vertical_scale", vertical_scale))
	caves_enabled = bool(params.get("caves_enabled", caves_enabled))
	underground_rivers_enabled = bool(params.get("underground_rivers_enabled", underground_rivers_enabled))
	ultrasmooth = bool(params.get("ultrasmooth", ultrasmooth))
	rivers_enabled = bool(params.get("rivers_enabled", rivers_enabled))
	river_cell_step = maxi(4, int(params.get("river_cell_step", river_cell_step)))
	river_min_accumulation = maxf(2.0, float(params.get("river_min_accumulation", river_min_accumulation)))
	features_enabled = bool(params.get("features_enabled", features_enabled))
	world_depth_y = int(params.get("world_depth_y", world_depth_y))
	max_terrain_y = int(params.get("max_terrain_y", max_terrain_y))
	default_stone_block = String(params.get("default_stone_block", default_stone_block))
	invalidate()


func invalidate() -> void:
	_compiled_key = ""


func _is_unbounded() -> bool:
	return unbounded or footprint_size.x <= 0 or footprint_size.y <= 0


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


func prepare_for_threads() -> void:
	super.prepare_for_threads()
	BLOCK_IDS.id_for_name("planks_big_darkbrown")
	BLOCK_IDS.id_for_name("dirt_rough_rock")
	BLOCK_IDS.id_for_name("dirt_rough_rock_1")
	_ensure_compiled()


func _config_signature() -> String:
	return "%d|%s|%s|%d|%.3f|%s|%s|%s|%s|%s|%d|%.2f|%d|%d|%d|%d" % [
		noise_seed,
		pack_path,
		",".join(extra_pack_paths),
		sea_level,
		vertical_scale,
		str(caves_enabled),
		str(underground_rivers_enabled),
		str(ultrasmooth),
		str(rivers_enabled),
		str(unbounded),
		river_cell_step,
		river_min_accumulation,
		footprint_origin.x,
		footprint_origin.y,
		footprint_size.x,
		footprint_size.y,
	] + "|" + default_stone_block


func _ensure_compiled() -> bool:
	var sig := _config_signature()
	if _native != null and _compiled_key == sig and bool(_native.call("is_compiled")):
		return true

	_default_stone_item = BLOCK_IDS.id_for_name(default_stone_block)
	if _default_stone_item < 0:
		_default_stone_item = BLOCK_IDS.id_for_name("dirt_rough_rock")
	if _default_stone_item < 0:
		_default_stone_item = maxi(0, resolved_bedrock_item())
	_default_stone_packed = SECTION_STORE.pack_cell(_default_stone_item, 0)
	_water_lod_item = BLOCK_IDS.id_for_name("Water_Surface")
	if _water_lod_item < 0:
		_water_lod_item = BLOCK_IDS.id_for_name("Auto_concrete_flat_tealblue")

	if not ClassDB.class_exists("WorldgenNative"):
		push_error("TectonicWorldGenerator: WorldgenNative GDExtension class not loaded.")
		return false

	var roots: Array[String] = []
	if not pack_path.strip_edges().is_empty():
		roots.append(pack_path)
	for extra in extra_pack_paths:
		if not extra.strip_edges().is_empty():
			roots.append(extra)

	var is_bounded: bool = not _is_unbounded()
	var half_extent: float = 0.5 * float(mini(footprint_size.x, footprint_size.y)) if is_bounded else 1024.0
	var cfg_params: Dictionary = {
		"vertical_scale": vertical_scale,
		"caves_enabled": caves_enabled,
		"underground_rivers_enabled": underground_rivers_enabled,
		"ultrasmooth": ultrasmooth,
		"sea_level": sea_level,
		"bounded": is_bounded,
		"world_center_x": float(footprint_origin.x) + 0.5 * float(footprint_size.x),
		"world_center_z": float(footprint_origin.y) + 0.5 * float(footprint_size.y),
		"coast_inner_radius": half_extent * 0.64,
		"coast_outer_radius": half_extent * 1.05,
	}

	var pack_dict: Dictionary = PACK_LOADER.load_pack(roots, cfg_params, _default_stone_item)
	var native_inst: RefCounted = ClassDB.instantiate("WorldgenNative") as RefCounted
	if native_inst == null:
		push_error("TectonicWorldGenerator: failed to instantiate WorldgenNative.")
		return false

	var ok := bool(native_inst.call("compile_pack", pack_dict, noise_seed))
	if not ok:
		push_error("TectonicWorldGenerator: compile_pack failed: %s" % String(native_inst.call("get_last_error")))
		return false

	_native = native_inst
	_compiled_key = sig
	_watershed_stats = {}
	if rivers_enabled and not _is_unbounded():
		_watershed_stats = _native.call(
			"plan_watershed",
			footprint_origin.x,
			footprint_origin.y,
			footprint_size.x,
			footprint_size.y,
			sea_level,
			world_depth_y,
			max_terrain_y,
			river_cell_step,
			river_min_accumulation
		)
	return true


func generate_into_store(chunk: Vector2i, store, context: Dictionary) -> void:
	if not covers_chunk(chunk):
		return
	if not _ensure_compiled():
		return

	var min_y: int = maxi(int(context.get("min_y", DEFAULT_MIN_Y)), world_depth_y)
	var max_y: int = mini(int(context.get("max_y", DEFAULT_MAX_Y)), max_terrain_y)
	if max_y < min_y:
		return

	var water_lvl: int = int(context.get("water_level", sea_level))
	if water_lvl < min_y:
		water_lvl = sea_level

	var bedrock: int = resolved_bedrock_item()
	var bedrock_packed: int = SECTION_STORE.pack_cell(bedrock, 0) if bedrock >= 0 else -1
	var need_water: bool = (rivers_enabled and not _is_unbounded()) or ocean_enabled

	var bundle: Dictionary = _native.call(
		"generate_chunk_bundle",
		chunk,
		min_y,
		max_y,
		water_lvl,
		bedrock_packed,
		_default_stone_packed,
		need_water
	)
	var sections: Array = bundle.get("sections", [])
	for entry: Array in sections:
		store.set_dense_section_raw(
			chunk,
			int(entry[0]),
			int(entry[1]),
			int(entry[2]),
			entry[3],
			entry[4]
		)

	if need_water:
		var water_bundle: Dictionary = bundle.get("water_bundle", {})
		if not water_bundle.is_empty():
			context["water_bundle"] = water_bundle

	if features_enabled:
		context["_chunk_surface_y"] = bundle.get("surface_y", PackedInt32Array())
		context["_chunk_slope_delta"] = bundle.get("slope_delta", PackedInt32Array())
		context["_chunk_biome_indices"] = bundle.get("biome_indices", PackedInt32Array())
		context["_chunk_biome_names"] = bundle.get("biome_names", [])
		FEATURE_SCATTERER.scatter_chunk(chunk, store, self, context)
		context.erase("_chunk_surface_y")
		context.erase("_chunk_slope_delta")
		context.erase("_chunk_biome_indices")
		context.erase("_chunk_biome_names")


func get_watershed_stats() -> Dictionary:
	_ensure_compiled()
	return _watershed_stats


func generate_chunk_water(chunk: Vector2i, min_y: int = DEFAULT_MIN_Y, max_y: int = DEFAULT_MAX_Y, water_lvl: int = -999999) -> Dictionary:
	if not covers_chunk(chunk):
		return {}
	if not ((rivers_enabled and not _is_unbounded()) or ocean_enabled):
		return {}
	if not _ensure_compiled():
		return {}
	var eff_min_y: int = maxi(min_y, world_depth_y)
	var eff_max_y: int = mini(max_y, max_terrain_y)
	if eff_max_y < eff_min_y:
		return {}
	var eff_water: int = sea_level if water_lvl < eff_min_y else water_lvl
	return _native.call("generate_chunk_water", chunk, eff_min_y, eff_max_y, eff_water)


func sample_river_at(x: int, z: int) -> Dictionary:
	if not covers(x, z) or not _ensure_compiled():
		return {"active": false}
	return _native.call("sample_river_at", x, z)


func sample_column_info(x: int, z: int) -> Dictionary:
	if not covers(x, z):
		return {}
	if not _ensure_compiled():
		return {}
	return _native.call(
		"sample_column_info",
		x,
		z,
		world_depth_y,
		max_terrain_y,
		sea_level,
		_default_stone_packed
	)


func sample_column(x: int, z: int) -> Dictionary:
	var info: Dictionary = sample_column_info(x, z)
	if info.is_empty():
		return {}
	var surf_packed: int = int(info.get("surface_packed", _default_stone_packed))
	return {
		"height": int(info.get("surface_y", 0)),
		"surface_item": SECTION_STORE.unpack_item(surf_packed),
		"orientation": 0,
	}


func generate_column(chunk: Vector2i, context: Dictionary = {}) -> Array:
	var store := SECTION_STORE.new()
	generate_into_store(chunk, store, context)
	return store.get_column_entries(chunk)


func sample_lod1_mip(chunk: Vector2i, _context: Dictionary = {}) -> Dictionary:
	var out: Dictionary = {}
	if not covers_chunk(chunk):
		return out
	if not _ensure_compiled():
		return out

	var origin: Vector2i = chunk * SIZE_CHUNK
	var grid: Dictionary = _native.call(
		"sample_lod_grid",
		origin.x,
		origin.y,
		10,
		2,
		world_depth_y,
		max_terrain_y,
		sea_level,
		_default_stone_packed
	)
	if grid.is_empty():
		return out

	var heights: PackedInt32Array = grid["heights"]
	var water_heights: PackedInt32Array = grid.get("water_heights", PackedInt32Array())
	var surf_items: PackedInt32Array = grid["surface_items"]
	var sub_items: PackedInt32Array = grid["sub_items"]
	if ocean_enabled and _water_lod_item >= 0 and water_heights.size() == heights.size():
		for i in heights.size():
			if heights[i] >= world_depth_y and water_heights[i] > heights[i]:
				heights[i] = water_heights[i]
				surf_items[i] = _water_lod_item
				sub_items[i] = _water_lod_item
	var plane_cy: int = floori(float(world_depth_y) * 0.5)
	var cx_base: int = chunk.x * 8
	var cz_base: int = chunk.y * 8

	for lx: int in 8:
		for lz: int in 8:
			var gx: int = lx + 1
			var gz: int = lz + 1
			var idx: int = gx + gz * 10
			var h: int = heights[idx]
			if h < world_depth_y:
				continue

			var min_nb_h: int = h
			for nidx: int in [idx + 1, idx - 1, idx + 10, idx - 10]:
				var nh: int = heights[nidx]
				if nh >= world_depth_y:
					min_nb_h = mini(min_nb_h, nh)

			var top_cy: int = floori(float(h) * 0.5)
			var min_nb_cy: int = floori(float(min_nb_h) * 0.5)
			var bottom_cy: int = maxi(plane_cy, mini(top_cy - 2, min_nb_cy))
			var col_surface: int = surf_items[idx]
			var col_sub: int = sub_items[idx]

			for cy: int in range(bottom_cy, top_cy + 1):
				out[Vector3i(cx_base + lx, cy, cz_base + lz)] = (
					col_surface if cy == top_cy else col_sub
				)

	return out


func sample_lod_region_columns(
	region_origin_chunk: Vector2i,
	span_chunks: int,
	step: int,
	active_mask: PackedByteArray = PackedByteArray()
) -> Dictionary:
	return _sample_lod_columns_internal(region_origin_chunk, span_chunks, step, active_mask)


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
	var surf_items: PackedInt32Array = cols["surf_items"]
	var sub_items: PackedInt32Array = cols["sub_items"]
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
			var col_surface: int = surf_items[gidx]
			var col_sub: int = sub_items[gidx]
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
	if not _is_unbounded():
		var origin_w: Vector2i = region_origin_chunk * SIZE_CHUNK
		var end_w: Vector2i = (region_origin_chunk + Vector2i(span_chunks, span_chunks)) * SIZE_CHUNK
		if (
			end_w.x <= footprint_origin.x
			or origin_w.x >= footprint_origin.x + footprint_size.x
			or end_w.y <= footprint_origin.y
			or origin_w.y >= footprint_origin.y + footprint_size.y
		):
			return {}
	if not _ensure_compiled():
		return {}

	var coarse_per_side: int = maxi(1, int((span_chunks * SIZE_CHUNK) / float(step)))
	var grid_span: int = coarse_per_side + 2
	var origin_world: Vector2i = region_origin_chunk * SIZE_CHUNK
	var grid: Dictionary = _native.call(
		"sample_lod_grid",
		origin_world.x,
		origin_world.y,
		grid_span,
		step,
		world_depth_y,
		max_terrain_y,
		sea_level,
		_default_stone_packed
	)
	if grid.is_empty():
		return {}

	var heights: PackedInt32Array = grid["heights"]
	var water_heights: PackedInt32Array = grid.get("water_heights", PackedInt32Array())
	var surf_items: PackedInt32Array = grid["surface_items"]
	var sub_items: PackedInt32Array = grid["sub_items"]
	if ocean_enabled and _water_lod_item >= 0 and water_heights.size() == heights.size():
		for i in heights.size():
			if heights[i] >= world_depth_y and water_heights[i] > heights[i]:
				heights[i] = water_heights[i]
				surf_items[i] = _water_lod_item
				sub_items[i] = _water_lod_item

	var min_layers: int = maxi(1, ceili(4.0 / float(step)))
	var plane_cy: int = floori(float(world_depth_y) / float(step))
	var cell_count: int = grid_span * grid_span
	var col_top := PackedInt32Array()
	var col_bot := PackedInt32Array()
	col_top.resize(cell_count)
	col_bot.resize(cell_count)
	col_top.fill(-1000000)

	var y_min: int = 1 << 30
	var y_max: int = -(1 << 30)
	var has_mask: bool = active_mask.size() == coarse_per_side * coarse_per_side

	var half_step: int = step >> 1
	for gx in grid_span:
		for gz in grid_span:
			var gidx: int = gx + gz * grid_span
			var wx: int = origin_world.x + (gx - 1) * step + half_step
			var wz: int = origin_world.y + (gz - 1) * step + half_step
			if not covers(wx, wz):
				continue
			var h: int = heights[gidx]
			if h < world_depth_y:
				continue

			var is_interior: bool = (
				gx >= 1 and gx <= coarse_per_side
				and gz >= 1 and gz <= coarse_per_side
			)
			if is_interior and has_mask:
				if active_mask[(gx - 1) + (gz - 1) * coarse_per_side] == 0:
					continue

			var min_nb_h: int = h
			if gx + 1 < grid_span and heights[gidx + 1] >= world_depth_y:
				min_nb_h = mini(min_nb_h, heights[gidx + 1])
			if gx - 1 >= 0 and heights[gidx - 1] >= world_depth_y:
				min_nb_h = mini(min_nb_h, heights[gidx - 1])
			if gz + 1 < grid_span and heights[gidx + grid_span] >= world_depth_y:
				min_nb_h = mini(min_nb_h, heights[gidx + grid_span])
			if gz - 1 >= 0 and heights[gidx - grid_span] >= world_depth_y:
				min_nb_h = mini(min_nb_h, heights[gidx - grid_span])

			var top_cy: int = floori(float(h) / float(step))
			var min_nb_cy: int = floori(float(min_nb_h) / float(step))
			var bottom_cy: int = maxi(plane_cy, mini(top_cy - min_layers + 1, min_nb_cy))
			col_top[gidx] = top_cy
			col_bot[gidx] = bottom_cy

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
		"surf_items": surf_items,
		"sub_items": sub_items,
		"grid_span": grid_span,
		"coarse_per_side": coarse_per_side,
		"y_min": y_min,
		"y_max": y_max,
		"origin_xz": Vector2i(
			region_origin_chunk.x * coarse_per_chunk,
			region_origin_chunk.y * coarse_per_chunk
		),
	}

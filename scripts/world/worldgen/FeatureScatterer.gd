class_name FeatureScatterer
extends RefCounted

## Deterministic per-chunk procedural feature, riparian log, boulder, and foliage
## placement pass with FootprintVeto support.
##
## Runs inside `TectonicWorldGenerator.generate_into_store()` using pure
## coordinate hashing so worker threads remain 100% lock-free and reproducible.

const BLOCK_IDS = preload("res://scripts/world/block_ids.gd")
const SECTION_STORE = preload("res://scripts/world/VoxelSectionStore.gd")


static func _hash2(seed_val: int, x: int, z: int, salt: int) -> int:
	var h: int = (
		seed_val * 374761393
		+ x * 668265263
		+ z * 2147483647
		+ salt * 1274126177
	) & 0xFFFFFFFF
	h = ((h ^ (h >> 13)) * 1274126177) & 0xFFFFFFFF
	h = h ^ (h >> 16)
	return h & 0x7FFFFFFF


static func _patch_noise(seed_val: int, x: float, z: float) -> float:
	var ix: int = floori(x)
	var iz: int = floori(z)
	var fx: float = x - float(ix)
	var fz: float = z - float(iz)
	var ux: float = fx * fx * (3.0 - 2.0 * fx)
	var uz: float = fz * fz * (3.0 - 2.0 * fz)
	var a: float = float(_hash2(seed_val, ix, iz, 9101) & 0xFFFF) / 65535.0
	var b: float = float(_hash2(seed_val, ix + 1, iz, 9101) & 0xFFFF) / 65535.0
	var c: float = float(_hash2(seed_val, ix, iz + 1, 9101) & 0xFFFF) / 65535.0
	var d: float = float(_hash2(seed_val, ix + 1, iz + 1, 9101) & 0xFFFF) / 65535.0
	return lerpf(lerpf(a, b, ux), lerpf(c, d, ux), uz)


static func _is_vetoed(wx: int, wz: int, veto_rects: Array) -> bool:
	for rv in veto_rects:
		if rv is Rect2i and (rv as Rect2i).has_point(Vector2i(wx, wz)):
			return true
	return false


static func scatter_chunk(
	chunk: Vector2i,
	store,
	gen,
	context: Dictionary
) -> void:
	var origin: Vector2i = chunk * 16
	var veto_rects: Array = context.get("veto_rects", [])
	var min_y: int = int(context.get("min_y", -32))
	var max_y: int = int(context.get("max_y", 191))

	var log_item: int = BLOCK_IDS.id_for_name("planks_big_darkbrown")
	if log_item < 0:
		log_item = BLOCK_IDS.id_for_name("dirt_rough")
	var rock_item: int = BLOCK_IDS.id_for_name("dirt_rough_rock")
	if rock_item < 0:
		rock_item = BLOCK_IDS.id_for_name("dirt_rough_rock_1")

	var foliage_spawns: Array = context.get("foliage_spawns", [])
	var seed_val: int = int(gen.noise_seed)
	var pre_surf: PackedInt32Array = context.get("_chunk_surface_y", PackedInt32Array())
	var pre_slope: PackedInt32Array = context.get("_chunk_slope_delta", PackedInt32Array())
	var pre_bidx: PackedInt32Array = context.get("_chunk_biome_indices", PackedInt32Array())
	var pre_bnames: Array = context.get("_chunk_biome_names", [])
	var has_precomputed: bool = pre_surf.size() == 256 and pre_slope.size() == 256 and pre_bidx.size() == 256 and not pre_bnames.is_empty()

	# 4x4 sub-chunk grid inset from chunk edges so 2x2 boulders and 3-5 block logs stay inside the chunk.
	const STRIDES: Array[int] = [2, 6, 10, 13]
	for sz in STRIDES:
		for sx in STRIDES:
			var wx: int = origin.x + sx
			var wz: int = origin.y + sz
			if _is_vetoed(wx, wz, veto_rects):
				continue

			var h_roll: int = _hash2(seed_val, wx, wz, 9001) % 100
			if h_roll >= 22:
				continue

			var sy: int = min_y - 1
			var slope: int = 0
			var biome: String = ""
			if has_precomputed:
				var ci: int = sx + sz * 16
				sy = pre_surf[ci]
				slope = pre_slope[ci]
				var bi: int = pre_bidx[ci]
				if bi >= 0 and bi < pre_bnames.size():
					biome = String(pre_bnames[bi])
			else:
				var info: Dictionary = gen.sample_column_info(wx, wz)
				if info.is_empty():
					continue
				sy = int(info.get("surface_y", min_y - 1))
				slope = int(info.get("slope_delta", 0))
				biome = String(info.get("biome_name", ""))
			if sy <= min_y + 1 or sy >= max_y - 6:
				continue
			if slope >= 3:
				continue

			# Verify actual surface block exists (not carved out by a cave entrance).
			if store.get_value(Vector3i(wx, sy, wz)) < 0 or store.get_value(Vector3i(wx, sy + 1, wz)) >= 0:
				continue

			var river: Dictionary = gen.sample_river_at(wx, wz)
			var r_active: bool = bool(river.get("active", false))
			var r_in: bool = bool(river.get("in_channel", false)) or bool(river.get("is_lake", false))
			if r_in:
				continue

			# 1. Riparian fallen log on riverbanks (0.25 <= bank_ring_ratio <= 1.6)
			if r_active and log_item >= 0:
				var ring: float = float(river.get("bank_ring_ratio", 99.0))
				if ring >= 0.25 and ring <= 1.6 and h_roll < 9:
					_stamp_fallen_log(wx, sy + 1, wz, origin, seed_val, river.get("flow", Vector2.RIGHT), log_item, store, veto_rects)
					continue

			# 2. Mountain/badlands rock boulders
			if rock_item >= 0 and biome in ["alpine_slopes", "jagged_peaks", "badlands_plateau"] and h_roll < 7:
				_stamp_boulder(wx, sy + 1, wz, origin, seed_val, rock_item, store, veto_rects)
				continue

			# 3. Biome / bank foliage spawn hint
			if biome in ["plains", "forest"] or (biome == "beach" and h_roll < 8) or (r_active and biome != "ocean"):
				foliage_spawns.append({
					"position": Vector3(float(wx) + 0.5, float(sy + 1), float(wz) + 0.5),
					"biome": biome,
					"riparian": r_active,
					"variant": _hash2(seed_val, wx, wz, 9004),
				})

	# 4. Patchy meadow grass scatter pass (2-block stride modulated by smooth
	#    world-space patch noise so grass clusters organically with clearings).
	const GRASS_STRIDES: Array[int] = [1, 3, 5, 7, 9, 11, 13, 15]
	for gsz in GRASS_STRIDES:
		for gsx in GRASS_STRIDES:
			var gwx: int = origin.x + gsx
			var gwz: int = origin.y + gsz
			if _is_vetoed(gwx, gwz, veto_rects):
				continue

			var patch: float = _patch_noise(seed_val, float(gwx) * 0.065, float(gwz) * 0.065)
			if patch < 0.42:
				continue

			var gsy: int = min_y - 1
			var gslope: int = 0
			var gbiome: String = ""
			if has_precomputed:
				var gci: int = gsx + gsz * 16
				gsy = pre_surf[gci]
				gslope = pre_slope[gci]
				var gbi: int = pre_bidx[gci]
				if gbi >= 0 and gbi < pre_bnames.size():
					gbiome = String(pre_bnames[gbi])
			else:
				var ginfo: Dictionary = gen.sample_column_info(gwx, gwz)
				if ginfo.is_empty():
					continue
				gsy = int(ginfo.get("surface_y", min_y - 1))
				gslope = int(ginfo.get("slope_delta", 0))
				gbiome = String(ginfo.get("biome_name", ""))
			if gsy <= min_y + 1 or gsy >= max_y - 6 or gslope >= 3:
				continue

			var griver: Dictionary = gen.sample_river_at(gwx, gwz)
			var gr_active: bool = bool(griver.get("active", false))
			var gr_in: bool = bool(griver.get("in_channel", false)) or bool(griver.get("is_lake", false))
			if gr_in:
				continue
			if not (gbiome in ["plains", "forest"] or (gr_active and gbiome != "ocean")):
				continue

			var density_cap: float = 42.0 if (gbiome == "plains" or gr_active) else 26.0
			var patch_t: float = clampf((patch - 0.42) / 0.58, 0.0, 1.0)
			var chance: int = int(roundf(patch_t * density_cap))
			if (_hash2(seed_val, gwx, gwz, 9006) % 100) >= chance:
				continue

			if store.get_value(Vector3i(gwx, gsy, gwz)) < 0 or store.get_value(Vector3i(gwx, gsy + 1, gwz)) >= 0:
				continue

			foliage_spawns.append({
				"position": Vector3(float(gwx) + 0.5, float(gsy + 1), float(gwz) + 0.5),
				"biome": gbiome,
				"riparian": gr_active,
				"variant": _hash2(seed_val, gwx, gwz, 9007),
				"grass_only": true,
			})

	if not foliage_spawns.is_empty():
		context["foliage_spawns"] = foliage_spawns


static func _stamp_fallen_log(
	wx: int,
	wy: int,
	wz: int,
	chunk_origin: Vector2i,
	seed_val: int,
	flow: Vector2,
	item: int,
	store,
	veto_rects: Array
) -> void:
	# Orient roughly across the stream or slightly angled.
	var dir_x: int = 1 if absf(flow.y) >= absf(flow.x) else 0
	var dir_z: int = 1 - dir_x
	var length: int = 3 + (_hash2(seed_val, wx, wz, 9002) % 3)
	var half: int = length >> 1
	for k in range(-half, -half + length):
		var px: int = wx + dir_x * k
		var pz: int = wz + dir_z * k
		if px < chunk_origin.x or px >= chunk_origin.x + 16 or pz < chunk_origin.y or pz >= chunk_origin.y + 16:
			continue
		if _is_vetoed(px, pz, veto_rects):
			continue
		if store.get_value(Vector3i(px, wy - 1, pz)) >= 0 and store.get_value(Vector3i(px, wy, pz)) < 0:
			store.set_cell(Vector3i(px, wy, pz), item, 0)


static func _stamp_boulder(
	wx: int,
	wy: int,
	wz: int,
	chunk_origin: Vector2i,
	seed_val: int,
	item: int,
	store,
	veto_rects: Array
) -> void:
	var h: int = _hash2(seed_val, wx, wz, 9003)
	for dx in 2:
		for dz in 2:
			if ((h >> (dx + dz * 2)) & 1) == 0 and (dx != 0 or dz != 0):
				continue
			var px: int = wx + dx
			var pz: int = wz + dz
			if px < chunk_origin.x or px >= chunk_origin.x + 16 or pz < chunk_origin.y or pz >= chunk_origin.y + 16:
				continue
			if _is_vetoed(px, pz, veto_rects):
				continue
			if store.get_value(Vector3i(px, wy - 1, pz)) >= 0 and store.get_value(Vector3i(px, wy, pz)) < 0:
				store.set_cell(Vector3i(px, wy, pz), item, 0)
				if dx == 0 and dz == 0 and (h & 16) != 0 and store.get_value(Vector3i(px, wy + 1, pz)) < 0:
					store.set_cell(Vector3i(px, wy + 1, pz), item, 0)

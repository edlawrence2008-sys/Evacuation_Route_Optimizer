class_name VoxelLightEngine
extends RefCounted

## Dual-channel (4-bit Sky Light + 4-bit-per-channel RGB Block Light) voxel lighting engine.
##
## Inspired by Minecraft / PlanetSmith voxel flood-fill lighting:
##   - Per-voxel storage is 2 bytes/cell (`CHUNK_SIZE * CHUNK_SIZE * height * 2`):
##       byte 0: [ sky (bits 4..7)   | blk_r (bits 0..3) ]
##       byte 1: [ blk_g (bits 4..7) | blk_b (bits 0..3) ]
##   - Sky light (0..15): Open-air columns receive 15 straight down with zero
##     decay; lateral/enclosed propagation decays by SKY_DECAY_LATERAL per air voxel.
##   - RGB block light (0..15 per channel): Registered dynamic emitters (lamps,
##     fires) and emissive CustomBlockDef blocks flood outward independently per
##     R/G/B channel using per-channel max() and 2-pass clear-and-repropagate BFS.

const CHUNK_SIZE: int = 16
const MAX_LIGHT: int = 15
const SKY_DECAY_LATERAL: int = 1
const SKY_DECAY_VERTICAL: int = 1
const SKY_SHIFT: int = 4
const NIBBLE_MASK: int = 0x0F
const SKY_MASK: int = 0xF0
const DEFAULT_BLOCK_COLOR := Color(1.0, 0.90, 0.72, 1.0)

const DIRS_6: Array[Vector3i] = [
	Vector3i(1, 0, 0),
	Vector3i(-1, 0, 0),
	Vector3i(0, 1, 0),
	Vector3i(0, -1, 0),
	Vector3i(0, 0, 1),
	Vector3i(0, 0, -1),
]


class ChunkLightData extends RefCounted:
	var min_y: int = 0
	var max_y: int = 0
	var height: int = 0
	var is_uniform_open_sky: bool = false
	## 2 bytes per voxel: [ (sky<<4)|r, (g<<4)|b ]
	var data: PackedByteArray = PackedByteArray()

	func init_range(y_min: int, y_max: int, fill_sky: bool = false) -> void:
		min_y = y_min
		max_y = maxi(y_min, y_max)
		height = max_y - min_y + 1
		var total_cells: int = CHUNK_SIZE * CHUNK_SIZE * height
		data.resize(total_cells * 2)
		data.fill(0)
		if fill_sky:
			for i in total_cells:
				data[i * 2] = SKY_MASK

	func ensure_y(y: int) -> void:
		if height == 0:
			init_range(y - 2, y + 4, false)
			return
		if y >= min_y and y <= max_y:
			return
		var new_min: int = mini(min_y, y - 2)
		var new_max: int = maxi(max_y, y + 4)
		var new_h: int = new_max - new_min + 1
		var stride_cells: int = CHUNK_SIZE * CHUNK_SIZE
		var stride_bytes: int = stride_cells * 2
		var new_data := PackedByteArray()
		new_data.resize(stride_bytes * new_h)
		new_data.fill(0)
		for old_y in range(min_y, max_y + 1):
			var old_off: int = (old_y - min_y) * stride_bytes
			var new_off: int = (old_y - new_min) * stride_bytes
			for i in stride_bytes:
				new_data[new_off + i] = data[old_off + i]
		# Newly exposed air above old max_y starts at full sky light.
		for ny in range(max_y + 1, new_max + 1):
			var off: int = (ny - new_min) * stride_bytes
			for i in stride_cells:
				new_data[off + i * 2] = SKY_MASK
		min_y = new_min
		max_y = new_max
		height = new_h
		data = new_data

	func byte_offset(lx: int, y: int, lz: int) -> int:
		return (((y - min_y) * CHUNK_SIZE + lz) * CHUNK_SIZE + lx) * 2


var _grid: Node
var _chunks: Dictionary = {} # Vector2i -> ChunkLightData
var _emitters: Dictionary = {} # Vector3i -> Vector3i(r, g, b in 0..15)
var _opaque_cache: Dictionary = {} # item_id -> bool
var _sky_block_cache: Dictionary = {} # item_id -> bool
var _opaque_cube_flags: PackedByteArray = PackedByteArray()
var _item_emission_cache: Dictionary = {} # item_id -> Vector3i(r, g, b in 0..15)


func _init(grid: Node) -> void:
	_grid = grid


## Supplies ChunkMesher's exact per-item full-opaque-cube flags so non-full
## meshes (posts, fences, bars, panels, slabs, stairs) never act as opaque cubes.
func set_opaque_cube_flags(flags: PackedByteArray) -> void:
	_opaque_cube_flags = flags
	_opaque_cache.clear()
	_sky_block_cache.clear()


static func color_to_rgb15(level: int, color: Color = DEFAULT_BLOCK_COLOR) -> Vector3i:
	var lv: int = clampi(level, 0, MAX_LIGHT)
	if lv <= 0:
		return Vector3i.ZERO
	var max_c: float = maxf(color.r, maxf(color.g, color.b))
	if max_c <= 0.0001:
		return Vector3i(lv, lv, lv)
	var inv: float = 1.0 / max_c
	return Vector3i(
		clampi(roundi(color.r * inv * float(lv)), 0, MAX_LIGHT),
		clampi(roundi(color.g * inv * float(lv)), 0, MAX_LIGHT),
		clampi(roundi(color.b * inv * float(lv)), 0, MAX_LIGHT)
	)


func clear() -> void:
	_chunks.clear()
	_emitters.clear()
	_opaque_cache.clear()
	_sky_block_cache.clear()
	_item_emission_cache.clear()


## Drops computed chunk light tables and item caches while preserving
## registered emitters, forcing a clean recompute on the next mesh pass.
func clear_chunks() -> void:
	_chunks.clear()
	_opaque_cache.clear()
	_sky_block_cache.clear()
	_item_emission_cache.clear()


func invalidate_items() -> void:
	_opaque_cache.clear()
	_sky_block_cache.clear()
	_item_emission_cache.clear()


func has_chunk(chunk: Vector2i) -> bool:
	return _chunks.has(chunk)


func unload_chunk(chunk: Vector2i) -> void:
	_chunks.erase(chunk)


func _cell_to_chunk(cell: Vector3i) -> Vector2i:
	return Vector2i(
		floori(float(cell.x) / float(CHUNK_SIZE)),
		floori(float(cell.z) / float(CHUNK_SIZE))
	)


func is_cell_opaque(cell: Vector3i) -> bool:
	if _grid == null:
		return false
	var item: int = int(_grid.get_block_item(cell))
	if item < 0:
		return false
	var cached: Variant = _opaque_cache.get(item, null)
	if cached != null:
		return bool(cached)
	var opaque := true
	if _grid.has_method("is_cbm_item") and bool(_grid.call("is_cbm_item", item)):
		opaque = false
	elif not _opaque_cube_flags.is_empty() and item < _opaque_cube_flags.size():
		opaque = _opaque_cube_flags[item] != 0
	else:
		var lib: MeshLibrary = _grid.mesh_library if "mesh_library" in _grid else null
		if lib != null:
			var name_l := String(lib.get_item_name(item)).to_lower()
			if (
				"window" in name_l
				or "glass" in name_l
				or "water" in name_l
				or "overlay" in name_l
				or "bar" in name_l
				or "fence" in name_l
				or "fire" in name_l
				or "foliage" in name_l
				or "slab" in name_l
				or "panel" in name_l
				or "stair" in name_l
			):
				opaque = false
	_opaque_cache[item] = opaque
	return opaque


## True for full opaque cubes AND horizontal partial-solid blockers (slabs/stairs)
## so slab/stair roofs still block vertical skylight while thin posts/fences/bars
## let skylight pass cleanly with no black 1x1 squares underneath.
func blocks_vertical_sky(cell: Vector3i) -> bool:
	if _grid == null:
		return false
	var item: int = int(_grid.get_block_item(cell))
	if item < 0:
		return false
	var cached: Variant = _sky_block_cache.get(item, null)
	if cached != null:
		return bool(cached)
	var blocks := is_cell_opaque(cell)
	if not blocks:
		if not (_grid.has_method("is_cbm_item") and bool(_grid.call("is_cbm_item", item))):
			var lib: MeshLibrary = _grid.mesh_library if "mesh_library" in _grid else null
			if lib != null:
				var name_l := String(lib.get_item_name(item)).to_lower()
				if (
					("slab" in name_l or "stair" in name_l)
					and not ("window" in name_l or "glass" in name_l or "bar" in name_l or "fence" in name_l)
				):
					blocks = true
	_sky_block_cache[item] = blocks
	return blocks


func _can_pass_light(from_cell: Vector3i, to_cell: Vector3i, d: Vector3i) -> bool:
	if is_cell_opaque(to_cell):
		return false
	if d.y != 0 and (blocks_vertical_sky(from_cell) or blocks_vertical_sky(to_cell)):
		return false
	return true


func get_item_emission_rgb(item_id: int) -> Vector3i:
	if item_id < 0:
		return Vector3i.ZERO
	var cached: Variant = _item_emission_cache.get(item_id, null)
	if cached is Vector3i:
		return cached as Vector3i
	var em := Vector3i.ZERO
	var reg: Node = null
	if _grid != null and _grid.is_inside_tree():
		reg = _grid.get_node_or_null("/root/CustomBlockRegistry")
	if reg == null and _grid != null and _grid.has_method("get_custom_block_registry"):
		reg = _grid.call("get_custom_block_registry")
	if reg != null and reg.has_method("get_definition_by_item"):
		var def: Variant = reg.call("get_definition_by_item", item_id)
		if def != null:
			var lv: int = int(def.get("light_level"))
			if lv > 0:
				var col_v: Variant = def.get("light_color")
				var col: Color = col_v as Color if col_v is Color else DEFAULT_BLOCK_COLOR
				em = color_to_rgb15(lv, col)
	_item_emission_cache[item_id] = em
	return em


func get_cell_block_emission(cell: Vector3i) -> Vector3i:
	if _grid == null:
		return Vector3i.ZERO
	var item: int = int(_grid.get_block_item(cell))
	return get_item_emission_rgb(item) if item >= 0 else Vector3i.ZERO


func _effective_emitter_rgb(cell: Vector3i) -> Vector3i:
	var a: Vector3i = _emitters.get(cell, Vector3i.ZERO)
	var b: Vector3i = get_cell_block_emission(cell)
	return Vector3i(maxi(a.x, b.x), maxi(a.y, b.y), maxi(a.z, b.z))


## Returns Vector4i(blk_r, blk_g, blk_b, sky) each in 0..15.
func get_light_rgba(cell: Vector3i) -> Vector4i:
	var chunk := _cell_to_chunk(cell)
	var cd := _chunks.get(chunk, null) as ChunkLightData
	if cd == null or cd.height == 0:
		return Vector4i(0, 0, 0, MAX_LIGHT)
	if cell.y > cd.max_y:
		return Vector4i(0, 0, 0, MAX_LIGHT)
	if cell.y < cd.min_y:
		return Vector4i.ZERO
	var lx: int = posmod(cell.x, CHUNK_SIZE)
	var lz: int = posmod(cell.z, CHUNK_SIZE)
	var off: int = cd.byte_offset(lx, cell.y, lz)
	var b0: int = cd.data[off]
	var b1: int = cd.data[off + 1]
	return Vector4i(
		b0 & NIBBLE_MASK,
		(b1 >> 4) & NIBBLE_MASK,
		b1 & NIBBLE_MASK,
		(b0 >> SKY_SHIFT) & NIBBLE_MASK
	)


func get_sky_light(cell: Vector3i) -> int:
	var chunk := _cell_to_chunk(cell)
	var cd := _chunks.get(chunk, null) as ChunkLightData
	if cd == null or cd.height == 0:
		return MAX_LIGHT
	if cell.y > cd.max_y:
		return MAX_LIGHT
	if cell.y < cd.min_y:
		return 0
	var lx: int = posmod(cell.x, CHUNK_SIZE)
	var lz: int = posmod(cell.z, CHUNK_SIZE)
	return (cd.data[cd.byte_offset(lx, cell.y, lz)] >> SKY_SHIFT) & NIBBLE_MASK


func get_block_light_rgb(cell: Vector3i) -> Vector3i:
	var v := get_light_rgba(cell)
	return Vector3i(v.x, v.y, v.z)


func get_block_light(cell: Vector3i) -> int:
	var v := get_light_rgba(cell)
	return maxi(v.x, maxi(v.y, v.z))


func _get_block_channel(cell: Vector3i, ch: int) -> int:
	var chunk := _cell_to_chunk(cell)
	var cd := _chunks.get(chunk, null) as ChunkLightData
	if cd == null or cd.height == 0 or cell.y < cd.min_y or cell.y > cd.max_y:
		return 0
	var lx: int = posmod(cell.x, CHUNK_SIZE)
	var lz: int = posmod(cell.z, CHUNK_SIZE)
	var off: int = cd.byte_offset(lx, cell.y, lz)
	if ch == 0:
		return cd.data[off] & NIBBLE_MASK
	if ch == 1:
		return (cd.data[off + 1] >> 4) & NIBBLE_MASK
	return cd.data[off + 1] & NIBBLE_MASK


func _set_sky_light(cell: Vector3i, val: int, dirty_chunks: Dictionary) -> bool:
	var chunk := _cell_to_chunk(cell)
	var cd := _chunks.get(chunk, null) as ChunkLightData
	if cd == null:
		return false
	if cell.y < cd.min_y or cell.y > cd.max_y:
		cd.ensure_y(cell.y)
	var lx: int = posmod(cell.x, CHUNK_SIZE)
	var lz: int = posmod(cell.z, CHUNK_SIZE)
	var off: int = cd.byte_offset(lx, cell.y, lz)
	var cur: int = cd.data[off]
	var next_b: int = (cur & NIBBLE_MASK) | ((clampi(val, 0, MAX_LIGHT) << SKY_SHIFT) & SKY_MASK)
	if cur == next_b:
		return false
	cd.data[off] = next_b
	if val < MAX_LIGHT:
		cd.is_uniform_open_sky = false
	_mark_cell_dirty_chunks(cell, chunk, lx, lz, dirty_chunks)
	return true


func _set_block_channel(cell: Vector3i, ch: int, val: int, dirty_chunks: Dictionary) -> bool:
	var chunk := _cell_to_chunk(cell)
	var cd := _chunks.get(chunk, null) as ChunkLightData
	if cd == null:
		return false
	if cell.y < cd.min_y or cell.y > cd.max_y:
		cd.ensure_y(cell.y)
	var lx: int = posmod(cell.x, CHUNK_SIZE)
	var lz: int = posmod(cell.z, CHUNK_SIZE)
	var off: int = cd.byte_offset(lx, cell.y, lz)
	var clamped: int = clampi(val, 0, MAX_LIGHT)
	if ch == 0:
		var cur0: int = cd.data[off]
		var next0: int = (cur0 & SKY_MASK) | clamped
		if cur0 == next0:
			return false
		cd.data[off] = next0
	elif ch == 1:
		var cur1: int = cd.data[off + 1]
		var next1: int = (cur1 & NIBBLE_MASK) | ((clamped << 4) & 0xF0)
		if cur1 == next1:
			return false
		cd.data[off + 1] = next1
	else:
		var cur2: int = cd.data[off + 1]
		var next2: int = (cur2 & 0xF0) | clamped
		if cur2 == next2:
			return false
		cd.data[off + 1] = next2
	if clamped > 0:
		cd.is_uniform_open_sky = false
	_mark_cell_dirty_chunks(cell, chunk, lx, lz, dirty_chunks)
	return true


func _mark_cell_dirty_chunks(
	_cell: Vector3i,
	chunk: Vector2i,
	lx: int,
	lz: int,
	dirty_chunks: Dictionary
) -> void:
	dirty_chunks[chunk] = true
	if lx == 0:
		dirty_chunks[chunk + Vector2i(-1, 0)] = true
	elif lx == CHUNK_SIZE - 1:
		dirty_chunks[chunk + Vector2i(1, 0)] = true
	if lz == 0:
		dirty_chunks[chunk + Vector2i(0, -1)] = true
	elif lz == CHUNK_SIZE - 1:
		dirty_chunks[chunk + Vector2i(0, 1)] = true


## Pre-computes skylight and RGB block light across all supplied chunks
## (`chunk: Vector2i -> Vector2i(y_min, y_max)`) in three passes (columns +
## emissive block scan, cross-chunk sky flood, cross-chunk RGB block flood).
func precompute_chunks(chunk_bounds: Dictionary) -> void:
	clear_chunks()
	if chunk_bounds.is_empty():
		return

	var dirty_chunks: Dictionary = {}
	var sky_queue: Array[Vector3i] = []
	var blk_queues: Array = [[], [], []]
	var shadowed_chunks: Array[Vector2i] = []

	# Pass 1: allocate, trace direct top-down skylight, and discover emissive blocks.
	for chunk_v: Variant in chunk_bounds:
		var chunk: Vector2i = chunk_v
		var bounds: Vector2i = chunk_bounds[chunk]
		var cd := ChunkLightData.new()
		cd.init_range(bounds.x - 1, bounds.y + 2, false)
		_chunks[chunk] = cd

		var base_x: int = chunk.x * CHUNK_SIZE
		var base_z: int = chunk.y * CHUNK_SIZE
		var has_shadowed_air: bool = false
		var has_block_em: bool = false
		for lz in CHUNK_SIZE:
			var wz: int = base_z + lz
			for lx in CHUNK_SIZE:
				var wx: int = base_x + lx
				var lit: bool = true
				for y in range(cd.max_y, cd.min_y - 1, -1):
					var cell := Vector3i(wx, y, wz)
					var off: int = cd.byte_offset(lx, y, lz)
					var item: int = int(_grid.get_block_item(cell)) if _grid != null else -1
					if item >= 0:
						var em: Vector3i = get_item_emission_rgb(item)
						if em != Vector3i.ZERO:
							has_block_em = true
							for ch in 3:
								var v_ch: int = em[ch]
								if v_ch > 0:
									_set_block_channel(cell, ch, v_ch, dirty_chunks)
									(blk_queues[ch] as Array).append(cell)
					if blocks_vertical_sky(cell):
						lit = false
					elif lit:
						cd.data[off] = (cd.data[off] & NIBBLE_MASK) | SKY_MASK
					else:
						has_shadowed_air = true
		cd.is_uniform_open_sky = (not has_shadowed_air) and (not has_block_em)
		if has_shadowed_air:
			shadowed_chunks.append(chunk)

	# Pass 2: seed & flood cross-chunk skylight for all shadowed chunks.
	for chunk: Vector2i in shadowed_chunks:
		var cd := _chunks[chunk] as ChunkLightData
		var base_x: int = chunk.x * CHUNK_SIZE
		var base_z: int = chunk.y * CHUNK_SIZE
		var stride_bytes: int = CHUNK_SIZE * CHUNK_SIZE * 2
		for y in range(cd.min_y, cd.max_y + 1):
			var y_off: int = (y - cd.min_y) * stride_bytes
			for lz in CHUNK_SIZE:
				var wz: int = base_z + lz
				var z_off: int = y_off + lz * CHUNK_SIZE * 2
				for lx in CHUNK_SIZE:
					if (cd.data[z_off + lx * 2] & SKY_MASK) != 0:
						continue
					var cell := Vector3i(base_x + lx, y, wz)
					if is_cell_opaque(cell):
						continue
					for d: Vector3i in DIRS_6:
						var nb: Vector3i = cell + d
						if not _chunks.has(_cell_to_chunk(nb)):
							continue
						var step_decay: int = SKY_DECAY_VERTICAL if d.y != 0 else SKY_DECAY_LATERAL
						if get_sky_light(nb) > step_decay:
							sky_queue.append(nb)

	if not sky_queue.is_empty():
		_flood_sky(sky_queue, dirty_chunks)

	# Pass 3: flood all registered dynamic emitters + discovered emissive blocks.
	if not _emitters.is_empty():
		for em_cell: Vector3i in _emitters:
			if _chunks.has(_cell_to_chunk(em_cell)):
				var rgb: Vector3i = _emitters[em_cell]
				for ch in 3:
					var v_ch: int = rgb[ch]
					if v_ch > _get_block_channel(em_cell, ch):
						_set_block_channel(em_cell, ch, v_ch, dirty_chunks)
					if v_ch > 0:
						(blk_queues[ch] as Array).append(em_cell)

	for ch in 3:
		var q: Array = blk_queues[ch]
		if not q.is_empty():
			var typed_q: Array[Vector3i] = []
			typed_q.assign(q)
			_flood_block_channel(ch, typed_q, dirty_chunks)


func ensure_chunk_computed(chunk: Vector2i, y_min: int, y_max: int) -> Array[Vector2i]:
	if _chunks.has(chunk):
		var existing := _chunks[chunk] as ChunkLightData
		if y_min < existing.min_y:
			existing.ensure_y(y_min)
		if y_max > existing.max_y:
			existing.ensure_y(y_max)
		return []
	return compute_chunk(chunk, y_min, y_max)


func compute_chunk(chunk: Vector2i, y_min: int, y_max: int) -> Array[Vector2i]:
	var cd := ChunkLightData.new()
	cd.init_range(y_min - 1, y_max + 2, false)
	_chunks[chunk] = cd

	var base_x: int = chunk.x * CHUNK_SIZE
	var base_z: int = chunk.y * CHUNK_SIZE
	var dirty_chunks: Dictionary = {}
	var sky_queue: Array[Vector3i] = []
	var blk_queues: Array = [[], [], []]
	var stride_cells: int = CHUNK_SIZE * CHUNK_SIZE
	var stride_bytes: int = stride_cells * 2
	var total_cells: int = stride_cells * cd.height
	var opaque_flags := PackedByteArray()
	opaque_flags.resize(total_cells)
	opaque_flags.fill(0)

	# 1. Single-pass top-down skylight column scan + local opacity & emissive block scan.
	var has_shadowed_air: bool = false
	var has_emitters: bool = false
	var max_opaque_y: int = cd.min_y - 1
	for lz in CHUNK_SIZE:
		var wz: int = base_z + lz
		for lx in CHUNK_SIZE:
			var wx: int = base_x + lx
			var lit: bool = true
			for y in range(cd.max_y, cd.min_y - 1, -1):
				var cell := Vector3i(wx, y, wz)
				var cell_idx: int = ((y - cd.min_y) * CHUNK_SIZE + lz) * CHUNK_SIZE + lx
				var item: int = int(_grid.get_block_item(cell)) if _grid != null else -1
				if item >= 0:
					var em: Vector3i = get_item_emission_rgb(item)
					if em != Vector3i.ZERO:
						has_emitters = true
						for ch in 3:
							if em[ch] > 0:
								_set_block_channel(cell, ch, em[ch], dirty_chunks)
								(blk_queues[ch] as Array).append(cell)
				var is_op: bool = blocks_vertical_sky(cell)
				if is_op:
					opaque_flags[cell_idx] = 1
					lit = false
					if y > max_opaque_y:
						max_opaque_y = y
				elif lit:
					cd.data[cell_idx * 2] = (cd.data[cell_idx * 2] & NIBBLE_MASK) | SKY_MASK
				else:
					has_shadowed_air = true

	# 2. Seed sky flood-fill for shadowed air cells (only from already-computed chunks).
	if has_shadowed_air and max_opaque_y >= cd.min_y:
		var scan_top: int = mini(cd.max_y, max_opaque_y + 1)
		for y in range(cd.min_y, scan_top + 1):
			var y_cell_off: int = (y - cd.min_y) * stride_cells
			for lz in CHUNK_SIZE:
				var wz: int = base_z + lz
				var z_cell_off: int = y_cell_off + lz * CHUNK_SIZE
				for lx in CHUNK_SIZE:
					var cell_idx: int = z_cell_off + lx
					if (cd.data[cell_idx * 2] & SKY_MASK) != 0:
						continue
					var wx: int = base_x + lx
					var cell := Vector3i(wx, y, wz)
					if is_cell_opaque(cell):
						continue
					for d: Vector3i in DIRS_6:
						var nb: Vector3i = cell + d
						if not _chunks.has(_cell_to_chunk(nb)):
							continue
						var step_decay: int = SKY_DECAY_VERTICAL if d.y != 0 else SKY_DECAY_LATERAL
						if get_sky_light(nb) > step_decay:
							sky_queue.append(nb)

	# 2b. Propagate open-sky & block light across borders with already-computed neighbors.
	for d2: Vector2i in [Vector2i(-1, 0), Vector2i(1, 0), Vector2i(0, -1), Vector2i(0, 1)]:
		var nck: Vector2i = chunk + d2
		var ncd := _chunks.get(nck, null) as ChunkLightData
		if ncd == null:
			continue
		var y_lo: int = maxi(cd.min_y, ncd.min_y)
		var y_hi: int = mini(cd.max_y, ncd.max_y)
		if y_lo > y_hi:
			continue
		for y in range(y_lo, y_hi + 1):
			var y_off: int = (y - cd.min_y) * stride_bytes
			if d2.x != 0:
				var lx_b: int = 0 if d2.x < 0 else (CHUNK_SIZE - 1)
				var wx_b: int = base_x + lx_b
				for lz_b in CHUNK_SIZE:
					var wz_b: int = base_z + lz_b
					var off_b: int = y_off + (lz_b * CHUNK_SIZE + lx_b) * 2
					var lv_b: int = (cd.data[off_b] >> SKY_SHIFT) & NIBBLE_MASK
					var nb_b := Vector3i(wx_b + d2.x, y, wz_b)
					if not ncd.is_uniform_open_sky and lv_b > SKY_DECAY_LATERAL:
						if not is_cell_opaque(nb_b) and get_sky_light(nb_b) < lv_b - SKY_DECAY_LATERAL:
							sky_queue.append(Vector3i(wx_b, y, wz_b))
					# Pull neighbor block light into this chunk.
					for ch in 3:
						var nb_blk: int = _get_block_channel(nb_b, ch)
						if nb_blk > 1:
							has_emitters = true
							(blk_queues[ch] as Array).append(nb_b)
			else:
				var lz_b: int = 0 if d2.y < 0 else (CHUNK_SIZE - 1)
				var wz_b: int = base_z + lz_b
				var z_off_b: int = y_off + lz_b * CHUNK_SIZE * 2
				for lx_b in CHUNK_SIZE:
					var wx_b: int = base_x + lx_b
					var lv_b: int = (cd.data[z_off_b + lx_b * 2] >> SKY_SHIFT) & NIBBLE_MASK
					var nb_b := Vector3i(wx_b, y, wz_b + d2.y)
					if not ncd.is_uniform_open_sky and lv_b > SKY_DECAY_LATERAL:
						if not is_cell_opaque(nb_b) and get_sky_light(nb_b) < lv_b - SKY_DECAY_LATERAL:
							sky_queue.append(Vector3i(wx_b, y, wz_b))
					for ch in 3:
						var nb_blk: int = _get_block_channel(nb_b, ch)
						if nb_blk > 1:
							has_emitters = true
							(blk_queues[ch] as Array).append(nb_b)

	if not sky_queue.is_empty():
		_flood_sky(sky_queue, dirty_chunks)

	# 3. Re-propagate any registered block-light emitters within reach of this chunk.
	if not _emitters.is_empty():
		for em_cell: Vector3i in _emitters:
			if (
				em_cell.x >= base_x - MAX_LIGHT
				and em_cell.x < base_x + CHUNK_SIZE + MAX_LIGHT
				and em_cell.z >= base_z - MAX_LIGHT
				and em_cell.z < base_z + CHUNK_SIZE + MAX_LIGHT
			):
				has_emitters = true
				var rgb: Vector3i = _emitters[em_cell]
				for ch in 3:
					if rgb[ch] > 0:
						if _chunks.has(_cell_to_chunk(em_cell)) and rgb[ch] > _get_block_channel(em_cell, ch):
							_set_block_channel(em_cell, ch, rgb[ch], dirty_chunks)
						(blk_queues[ch] as Array).append(em_cell)

	for ch in 3:
		var q: Array = blk_queues[ch]
		if not q.is_empty():
			var typed_q: Array[Vector3i] = []
			typed_q.assign(q)
			_flood_block_channel(ch, typed_q, dirty_chunks)

	cd.is_uniform_open_sky = (not has_shadowed_air) and (not has_emitters)
	if not cd.is_uniform_open_sky:
		for d2: Vector2i in [Vector2i(-1, 0), Vector2i(1, 0), Vector2i(0, -1), Vector2i(0, 1)]:
			var nck: Vector2i = chunk + d2
			var ncd := _chunks.get(nck, null) as ChunkLightData
			if ncd != null and ncd.is_uniform_open_sky:
				dirty_chunks[nck] = true

	var out: Array[Vector2i] = []
	out.assign(dirty_chunks.keys())
	return out


func set_emitter(
	cell: Vector3i,
	level: int,
	color: Color = DEFAULT_BLOCK_COLOR
) -> Array[Vector2i]:
	var clamped: int = clampi(level, 0, MAX_LIGHT)
	if clamped <= 0:
		return remove_emitter(cell)
	var rgb: Vector3i = color_to_rgb15(clamped, color)
	return set_emitter_rgb(cell, rgb)


func set_emitter_rgb(cell: Vector3i, rgb: Vector3i) -> Array[Vector2i]:
	var next_rgb := Vector3i(
		clampi(rgb.x, 0, MAX_LIGHT),
		clampi(rgb.y, 0, MAX_LIGHT),
		clampi(rgb.z, 0, MAX_LIGHT)
	)
	if next_rgb == Vector3i.ZERO:
		return remove_emitter(cell)
	var prev: Vector3i = _emitters.get(cell, Vector3i.ZERO)
	var cur: Vector3i = get_block_light_rgb(cell)
	if prev == next_rgb and cur.x >= next_rgb.x and cur.y >= next_rgb.y and cur.z >= next_rgb.z:
		return []

	_emitters[cell] = next_rgb
	var dirty_chunks: Dictionary = {}
	if _chunks.has(_cell_to_chunk(cell)):
		for ch in 3:
			if prev[ch] > next_rgb[ch]:
				_clear_and_reprop_block_channel(ch, [cell], dirty_chunks)
			elif next_rgb[ch] > 0:
				var eff: int = maxi(next_rgb[ch], get_cell_block_emission(cell)[ch])
				if eff > _get_block_channel(cell, ch):
					_set_block_channel(cell, ch, eff, dirty_chunks)
				_flood_block_channel(ch, [cell], dirty_chunks)

	var out: Array[Vector2i] = []
	out.assign(dirty_chunks.keys())
	return out


func remove_emitter(cell: Vector3i) -> Array[Vector2i]:
	if not _emitters.has(cell):
		return []
	var prev: Vector3i = _emitters[cell]
	_emitters.erase(cell)
	var dirty_chunks: Dictionary = {}
	if _chunks.has(_cell_to_chunk(cell)):
		for ch in 3:
			if prev[ch] > 0:
				_clear_and_reprop_block_channel(ch, [cell], dirty_chunks)
	var out: Array[Vector2i] = []
	out.assign(dirty_chunks.keys())
	return out


## Incremental update after blocks are placed or removed at `cells`.
## Returns the list of chunks whose light values changed and need remeshing.
func on_blocks_changed(cells: Array[Vector3i]) -> Array[Vector2i]:
	if _chunks.is_empty() or cells.is_empty():
		return []

	var dirty_chunks: Dictionary = {}
	var sky_clear_seeds: Array[Vector3i] = []
	var sky_add_seeds: Array[Vector3i] = []
	var blk_clear_seeds: Array = [[], [], []]
	var blk_add_seeds: Array = [[], [], []]

	for cell: Vector3i in cells:
		var chunk := _cell_to_chunk(cell)
		var cd := _chunks.get(chunk, null) as ChunkLightData
		if cd == null:
			continue
		cd.ensure_y(cell.y)

		var eff_em: Vector3i = _effective_emitter_rgb(cell)
		var cur_blk: Vector3i = get_block_light_rgb(cell)

		if blocks_vertical_sky(cell):
			var old_sky: int = get_sky_light(cell)
			if old_sky > 0:
				sky_clear_seeds.append(cell)
				if old_sky == MAX_LIGHT:
					var y: int = cell.y - 1
					while y >= cd.min_y:
						var below := Vector3i(cell.x, y, cell.z)
						if blocks_vertical_sky(below):
							break
						if get_sky_light(below) == MAX_LIGHT:
							sky_clear_seeds.append(below)
						else:
							break
						y -= 1
			for ch in 3:
				if cur_blk[ch] > eff_em[ch]:
					(blk_clear_seeds[ch] as Array).append(cell)
				if eff_em[ch] > 0:
					_set_block_channel(cell, ch, eff_em[ch], dirty_chunks)
					(blk_add_seeds[ch] as Array).append(cell)
		else:
			var above_sky: int = get_sky_light(cell + Vector3i(0, 1, 0))
			if above_sky == MAX_LIGHT:
				var y: int = cell.y
				while y >= cd.min_y:
					var col_cell := Vector3i(cell.x, y, cell.z)
					if blocks_vertical_sky(col_cell):
						break
					_set_sky_light(col_cell, MAX_LIGHT, dirty_chunks)
					sky_add_seeds.append(col_cell)
					y -= 1
			else:
				for d: Vector3i in DIRS_6:
					var nb: Vector3i = cell + d
					if not _chunks.has(_cell_to_chunk(nb)):
						continue
					var step_decay: int = SKY_DECAY_VERTICAL if d.y != 0 else SKY_DECAY_LATERAL
					if get_sky_light(nb) > step_decay:
						sky_add_seeds.append(nb)

			for ch in 3:
				if cur_blk[ch] > eff_em[ch]:
					(blk_clear_seeds[ch] as Array).append(cell)
				if eff_em[ch] > 0:
					_set_block_channel(cell, ch, eff_em[ch], dirty_chunks)
					(blk_add_seeds[ch] as Array).append(cell)
				for d: Vector3i in DIRS_6:
					var nb: Vector3i = cell + d
					if _chunks.has(_cell_to_chunk(nb)) and _get_block_channel(nb, ch) > 1:
						(blk_add_seeds[ch] as Array).append(nb)

	if not sky_clear_seeds.is_empty():
		_clear_and_reprop_sky(sky_clear_seeds, dirty_chunks)
	if not sky_add_seeds.is_empty():
		_flood_sky(sky_add_seeds, dirty_chunks)
	for ch in 3:
		var cs: Array = blk_clear_seeds[ch]
		if not cs.is_empty():
			var typed_cs: Array[Vector3i] = []
			typed_cs.assign(cs)
			_clear_and_reprop_block_channel(ch, typed_cs, dirty_chunks)
		var as_arr: Array = blk_add_seeds[ch]
		if not as_arr.is_empty():
			var typed_as: Array[Vector3i] = []
			typed_as.assign(as_arr)
			_flood_block_channel(ch, typed_as, dirty_chunks)

	var out: Array[Vector2i] = []
	out.assign(dirty_chunks.keys())
	return out


func _flood_sky(queue: Array[Vector3i], dirty_chunks: Dictionary) -> void:
	var head: int = 0
	while head < queue.size():
		var cell: Vector3i = queue[head]
		head += 1
		var lv: int = get_sky_light(cell)
		if lv <= 1:
			continue
		for d: Vector3i in DIRS_6:
			var step_decay: int = SKY_DECAY_VERTICAL if d.y != 0 else SKY_DECAY_LATERAL
			var next_lv: int = lv - step_decay
			if next_lv <= 0:
				continue
			var nb: Vector3i = cell + d
			var nchunk := _cell_to_chunk(nb)
			if not _chunks.has(nchunk):
				continue
			if not _can_pass_light(cell, nb, d):
				continue
			if get_sky_light(nb) < next_lv:
				if _set_sky_light(nb, next_lv, dirty_chunks):
					queue.append(nb)


func _flood_block_channel(ch: int, queue: Array[Vector3i], dirty_chunks: Dictionary) -> void:
	var head: int = 0
	while head < queue.size():
		var cell: Vector3i = queue[head]
		head += 1
		var lv: int = _get_block_channel(cell, ch)
		if lv <= 1:
			continue
		var next_lv: int = lv - 1
		for d: Vector3i in DIRS_6:
			var nb: Vector3i = cell + d
			var nchunk := _cell_to_chunk(nb)
			if not _chunks.has(nchunk):
				continue
			if not _can_pass_light(cell, nb, d):
				continue
			if _get_block_channel(nb, ch) < next_lv:
				if _set_block_channel(nb, ch, next_lv, dirty_chunks):
					queue.append(nb)


## 2-pass PlanetSmith/Minecraft removal BFS for sky light.
func _clear_and_reprop_sky(seeds: Array[Vector3i], dirty_chunks: Dictionary) -> void:
	var clear_cells: Array[Vector3i] = []
	var clear_vals: PackedInt32Array = PackedInt32Array()
	var reprop_queue: Array[Vector3i] = []

	for cell: Vector3i in seeds:
		var old_v: int = get_sky_light(cell)
		if old_v > 0:
			_set_sky_light(cell, 0, dirty_chunks)
			clear_cells.append(cell)
			clear_vals.append(old_v)

	var head: int = 0
	while head < clear_cells.size():
		var cell: Vector3i = clear_cells[head]
		var old_v: int = clear_vals[head]
		head += 1
		for d: Vector3i in DIRS_6:
			var nb: Vector3i = cell + d
			if not _chunks.has(_cell_to_chunk(nb)):
				continue
			var nb_v: int = get_sky_light(nb)
			if nb_v == 0:
				continue
			if nb_v < old_v:
				_set_sky_light(nb, 0, dirty_chunks)
				clear_cells.append(nb)
				clear_vals.append(nb_v)
			else:
				reprop_queue.append(nb)

	if not reprop_queue.is_empty():
		_flood_sky(reprop_queue, dirty_chunks)


## 2-pass PlanetSmith/Minecraft removal BFS for one RGB block-light channel (0=R, 1=G, 2=B).
func _clear_and_reprop_block_channel(
	ch: int,
	seeds: Array[Vector3i],
	dirty_chunks: Dictionary
) -> void:
	var clear_cells: Array[Vector3i] = []
	var clear_vals: PackedInt32Array = PackedInt32Array()
	var reprop_queue: Array[Vector3i] = []
	var cleared_set: Dictionary = {}

	for cell: Vector3i in seeds:
		var old_v: int = _get_block_channel(cell, ch)
		if old_v > 0:
			_set_block_channel(cell, ch, 0, dirty_chunks)
			clear_cells.append(cell)
			clear_vals.append(old_v)
			cleared_set[cell] = true

	var head: int = 0
	while head < clear_cells.size():
		var cell: Vector3i = clear_cells[head]
		var old_v: int = clear_vals[head]
		head += 1
		for d: Vector3i in DIRS_6:
			var nb: Vector3i = cell + d
			if not _chunks.has(_cell_to_chunk(nb)):
				continue
			var nb_v: int = _get_block_channel(nb, ch)
			if nb_v == 0:
				continue
			if nb_v < old_v:
				_set_block_channel(nb, ch, 0, dirty_chunks)
				clear_cells.append(nb)
				clear_vals.append(nb_v)
				cleared_set[nb] = true
			else:
				reprop_queue.append(nb)

	# Restore any surviving dynamic emitters or emissive blocks inside the cleared wave.
	for c_cell: Vector3i in cleared_set:
		var eff_v: int = _effective_emitter_rgb(c_cell)[ch]
		if eff_v > 0:
			_set_block_channel(c_cell, ch, eff_v, dirty_chunks)
			reprop_queue.append(c_cell)

	if not reprop_queue.is_empty():
		_flood_block_channel(ch, reprop_queue, dirty_chunks)


## True when `center_chunk` and all computed chunks in its 3x3 neighborhood have
## uniform open skylight (no roofs/caves/shadowed air and no block-light emitters).
func is_neighborhood_uniform_sky(center_chunk: Vector2i) -> bool:
	var center_cd := _chunks.get(center_chunk, null) as ChunkLightData
	if center_cd == null or not center_cd.is_uniform_open_sky:
		return false
	for dz in range(-1, 2):
		for dx in range(-1, 2):
			if dx == 0 and dz == 0:
				continue
			var ncd := _chunks.get(Vector2i(center_chunk.x + dx, center_chunk.y + dz), null) as ChunkLightData
			if ncd != null and not ncd.is_uniform_open_sky:
				return false
	return true


## Thread-safe 3x3 chunk light snapshot for background ChunkMesher worker jobs.
func export_chunk_snapshot(center_chunk: Vector2i) -> Dictionary:
	var snap: Dictionary = {}
	for dz in range(-1, 2):
		for dx in range(-1, 2):
			var ck := Vector2i(center_chunk.x + dx, center_chunk.y + dz)
			var cd := _chunks.get(ck, null) as ChunkLightData
			if cd != null and cd.height > 0:
				snap[ck] = {
					"min_y": cd.min_y,
					"max_y": cd.max_y,
					"data": cd.data.duplicate(),
				}
	return snap

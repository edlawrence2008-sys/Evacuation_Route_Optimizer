class_name VoxelLightEngine
extends RefCounted

## Dual-channel (4-bit Sky Light + 4-bit Block Light) voxel lighting engine.
##
## Inspired by Minecraft / PlanetSmith voxel flood-fill lighting:
##   - High nibble (bits 4..7): sky_light (0..15). Open-air columns receive 15
##     straight down with zero decay; lateral/enclosed propagation decays by 1
##     per air voxel so interiors, hallways, and basements naturally darken.
##   - Low nibble  (bits 0..3): block_light (0..15). Registered emitters (lamps,
##     fluorescent lights, fires) flood outward with decay 1 per voxel.
##   - Light removal uses a 2-pass clear-and-repropagate BFS so overlapping
##     light sources are cleanly restored without dark artifacts.
##
## Light is stored sparsely per 16x16 chunk column over its active Y span
## (`1 byte / cell`), so memory follows world content rather than empty air.

const CHUNK_SIZE: int = 16
const MAX_LIGHT: int = 15
const SKY_DECAY_LATERAL: int = 1
const SKY_DECAY_VERTICAL: int = 1
const SKY_SHIFT: int = 4
const BLOCK_MASK: int = 0x0F
const SKY_MASK: int = 0xF0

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
	var data: PackedByteArray = PackedByteArray()

	func init_range(y_min: int, y_max: int, fill_sky: bool = false) -> void:
		min_y = y_min
		max_y = maxi(y_min, y_max)
		height = max_y - min_y + 1
		data.resize(CHUNK_SIZE * CHUNK_SIZE * height)
		data.fill(SKY_MASK if fill_sky else 0)

	func ensure_y(y: int) -> void:
		if height == 0:
			init_range(y - 2, y + 4, false)
			return
		if y >= min_y and y <= max_y:
			return
		var new_min: int = mini(min_y, y - 2)
		var new_max: int = maxi(max_y, y + 4)
		var new_h: int = new_max - new_min + 1
		var new_data := PackedByteArray()
		new_data.resize(CHUNK_SIZE * CHUNK_SIZE * new_h)
		new_data.fill(0)
		var stride: int = CHUNK_SIZE * CHUNK_SIZE
		for old_y in range(min_y, max_y + 1):
			var old_off: int = (old_y - min_y) * stride
			var new_off: int = (old_y - new_min) * stride
			for i in stride:
				new_data[new_off + i] = data[old_off + i]
		# Newly exposed air above old max_y starts at full sky light.
		for ny in range(max_y + 1, new_max + 1):
			var off: int = (ny - new_min) * stride
			for i in stride:
				new_data[off + i] = SKY_MASK
		min_y = new_min
		max_y = new_max
		height = new_h
		data = new_data

	func index_of(lx: int, y: int, lz: int) -> int:
		return ((y - min_y) * CHUNK_SIZE + lz) * CHUNK_SIZE + lx


var _grid: Node
var _chunks: Dictionary = {} # Vector2i -> ChunkLightData
var _emitters: Dictionary = {} # Vector3i -> int (1..15)
var _opaque_cache: Dictionary = {} # item_id -> bool


func _init(grid: Node) -> void:
	_grid = grid


func clear() -> void:
	_chunks.clear()
	_emitters.clear()
	_opaque_cache.clear()


## Drops computed chunk light tables and opacity cache while preserving
## registered emitters, forcing a clean recompute on the next mesh pass.
func clear_chunks() -> void:
	_chunks.clear()
	_opaque_cache.clear()


func invalidate_items() -> void:
	_opaque_cache.clear()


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
	# In a slab/panel/stair cell, light should still be blocked from vertical sky
	# fallthrough, while non-block mesh rendering samples neighboring air light.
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
		):
			opaque = false
	_opaque_cache[item] = opaque
	return opaque


func get_light_byte(cell: Vector3i) -> int:
	var chunk := _cell_to_chunk(cell)
	var cd := _chunks.get(chunk, null) as ChunkLightData
	if cd == null or cd.height == 0:
		return SKY_MASK
	if cell.y > cd.max_y:
		return SKY_MASK
	if cell.y < cd.min_y:
		return 0
	var lx: int = posmod(cell.x, CHUNK_SIZE)
	var lz: int = posmod(cell.z, CHUNK_SIZE)
	return cd.data[cd.index_of(lx, cell.y, lz)]


func get_sky_light(cell: Vector3i) -> int:
	return (get_light_byte(cell) >> SKY_SHIFT) & 0x0F


func get_block_light(cell: Vector3i) -> int:
	return get_light_byte(cell) & BLOCK_MASK


func _set_sky_light(cell: Vector3i, val: int, dirty_chunks: Dictionary) -> bool:
	var chunk := _cell_to_chunk(cell)
	var cd := _chunks.get(chunk, null) as ChunkLightData
	if cd == null:
		return false
	if cell.y < cd.min_y or cell.y > cd.max_y:
		cd.ensure_y(cell.y)
	var lx: int = posmod(cell.x, CHUNK_SIZE)
	var lz: int = posmod(cell.z, CHUNK_SIZE)
	var idx: int = cd.index_of(lx, cell.y, lz)
	var cur: int = cd.data[idx]
	var next_b: int = (cur & BLOCK_MASK) | ((clampi(val, 0, MAX_LIGHT) << SKY_SHIFT) & SKY_MASK)
	if cur == next_b:
		return false
	cd.data[idx] = next_b
	if val < MAX_LIGHT:
		cd.is_uniform_open_sky = false
	_mark_cell_dirty_chunks(cell, chunk, lx, lz, dirty_chunks)
	return true


func _set_block_light(cell: Vector3i, val: int, dirty_chunks: Dictionary) -> bool:
	var chunk := _cell_to_chunk(cell)
	var cd := _chunks.get(chunk, null) as ChunkLightData
	if cd == null:
		return false
	if cell.y < cd.min_y or cell.y > cd.max_y:
		cd.ensure_y(cell.y)
	var lx: int = posmod(cell.x, CHUNK_SIZE)
	var lz: int = posmod(cell.z, CHUNK_SIZE)
	var idx: int = cd.index_of(lx, cell.y, lz)
	var cur: int = cd.data[idx]
	var next_b: int = (cur & SKY_MASK) | (clampi(val, 0, MAX_LIGHT) & BLOCK_MASK)
	if cur == next_b:
		return false
	cd.data[idx] = next_b
	if val > 0:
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


## Computes initial skylight + local emitter block light for `chunk` over
## `[y_min, y_max]`. Safe to call lazily before meshing a chunk.
## Pre-computes skylight and emitter block light across all supplied chunks
## (`chunk: Vector2i -> Vector2i(y_min, y_max)`) in two passes (all columns
## first, then cross-chunk flood-fill) so every chunk border is 100% seamless
## before ChunkMesher starts rebuilding meshes.
func precompute_chunks(chunk_bounds: Dictionary) -> void:
	clear_chunks()
	if chunk_bounds.is_empty():
		return

	var dirty_chunks: Dictionary = {}
	var sky_queue: Array[Vector3i] = []
	var shadowed_chunks: Array[Vector2i] = []

	# Pass 1: allocate and trace direct top-down skylight for every chunk.
	for chunk_v: Variant in chunk_bounds:
		var chunk: Vector2i = chunk_v
		var bounds: Vector2i = chunk_bounds[chunk]
		var cd := ChunkLightData.new()
		cd.init_range(bounds.x - 1, bounds.y + 2, false)
		_chunks[chunk] = cd

		var base_x: int = chunk.x * CHUNK_SIZE
		var base_z: int = chunk.y * CHUNK_SIZE
		var has_shadowed_air: bool = false
		for lz in CHUNK_SIZE:
			var wz: int = base_z + lz
			for lx in CHUNK_SIZE:
				var wx: int = base_x + lx
				var lit: bool = true
				for y in range(cd.max_y, cd.min_y - 1, -1):
					var idx: int = ((y - cd.min_y) * CHUNK_SIZE + lz) * CHUNK_SIZE + lx
					if is_cell_opaque(Vector3i(wx, y, wz)):
						lit = false
					elif lit:
						cd.data[idx] = SKY_MASK
					else:
						has_shadowed_air = true
		cd.is_uniform_open_sky = not has_shadowed_air
		if has_shadowed_air:
			shadowed_chunks.append(chunk)

	# Pass 2: seed & flood cross-chunk skylight for all shadowed chunks.
	for chunk: Vector2i in shadowed_chunks:
		var cd := _chunks[chunk] as ChunkLightData
		var base_x: int = chunk.x * CHUNK_SIZE
		var base_z: int = chunk.y * CHUNK_SIZE
		var stride: int = CHUNK_SIZE * CHUNK_SIZE
		for y in range(cd.min_y, cd.max_y + 1):
			var y_off: int = (y - cd.min_y) * stride
			for lz in CHUNK_SIZE:
				var wz: int = base_z + lz
				var z_off: int = y_off + lz * CHUNK_SIZE
				for lx in CHUNK_SIZE:
					if cd.data[z_off + lx] != 0:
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

	# Pass 3: flood all registered block-light emitters.
	if not _emitters.is_empty():
		var blk_queue: Array[Vector3i] = []
		for em_cell: Vector3i in _emitters:
			if _chunks.has(_cell_to_chunk(em_cell)):
				_set_block_light(em_cell, int(_emitters[em_cell]), dirty_chunks)
				blk_queue.append(em_cell)
		if not blk_queue.is_empty():
			_flood_block(blk_queue, dirty_chunks)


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
	var stride: int = CHUNK_SIZE * CHUNK_SIZE
	var total: int = stride * cd.height
	var opaque_flags := PackedByteArray()
	opaque_flags.resize(total)
	opaque_flags.fill(0)

	# 1. Single-pass top-down skylight column scan + local opacity cache.
	# Tracks whether any shadowed air cell exists below an opaque roof.
	var has_shadowed_air: bool = false
	var max_opaque_y: int = cd.min_y - 1
	for lz in CHUNK_SIZE:
		var wz: int = base_z + lz
		for lx in CHUNK_SIZE:
			var wx: int = base_x + lx
			var lit: bool = true
			for y in range(cd.max_y, cd.min_y - 1, -1):
				var idx: int = ((y - cd.min_y) * CHUNK_SIZE + lz) * CHUNK_SIZE + lx
				var is_op: bool = is_cell_opaque(Vector3i(wx, y, wz))
				if is_op:
					opaque_flags[idx] = 1
					lit = false
					if y > max_opaque_y:
						max_opaque_y = y
				elif lit:
					cd.data[idx] = SKY_MASK
				else:
					has_shadowed_air = true

	# 2. Only seed & run sky flood-fill if this chunk actually has shadowed air
	#    (roofs, caves, interiors) or borders an already-computed neighbor chunk
	#    with shadowed air. Open outdoor terrain chunks skip this completely!
	if has_shadowed_air and max_opaque_y >= cd.min_y:
		var scan_top: int = mini(cd.max_y, max_opaque_y + 1)
		for y in range(cd.min_y, scan_top + 1):
			var y_off: int = (y - cd.min_y) * stride
			for lz in CHUNK_SIZE:
				var wz: int = base_z + lz
				var z_off: int = y_off + lz * CHUNK_SIZE
				for lx in CHUNK_SIZE:
					var idx: int = z_off + lx
					if opaque_flags[idx] != 0 or cd.data[idx] != 0:
						continue
					# Shadowed air cell: seed any lit neighbor around it (only from
					# already-computed chunks so uncomputed neighbors never leak sky=15).
					var wx: int = base_x + lx
					var cell := Vector3i(wx, y, wz)
					for d: Vector3i in DIRS_6:
						var nb: Vector3i = cell + d
						if not _chunks.has(_cell_to_chunk(nb)):
							continue
						var step_decay: int = SKY_DECAY_VERTICAL if d.y != 0 else SKY_DECAY_LATERAL
						if get_sky_light(nb) > step_decay:
							sky_queue.append(nb)

	# 2b. If this chunk has open-sky cells along a border touching an already-computed
	#     shadowed neighbor chunk, seed those border cells so real doorways/windows
	#     flood into the neighbor regardless of chunk load order.
	for d2: Vector2i in [Vector2i(-1, 0), Vector2i(1, 0), Vector2i(0, -1), Vector2i(0, 1)]:
		var nck: Vector2i = chunk + d2
		var ncd := _chunks.get(nck, null) as ChunkLightData
		if ncd == null or ncd.is_uniform_open_sky:
			continue
		var y_lo: int = maxi(cd.min_y, ncd.min_y)
		var y_hi: int = mini(cd.max_y, ncd.max_y)
		if y_lo > y_hi:
			continue
		for y in range(y_lo, y_hi + 1):
			var y_off: int = (y - cd.min_y) * stride
			if d2.x != 0:
				var lx_b: int = 0 if d2.x < 0 else (CHUNK_SIZE - 1)
				var wx_b: int = base_x + lx_b
				for lz_b in CHUNK_SIZE:
					var idx_b: int = y_off + lz_b * CHUNK_SIZE + lx_b
					var lv_b: int = (cd.data[idx_b] >> SKY_SHIFT) & 0x0F
					if lv_b > SKY_DECAY_LATERAL:
						var nb_b := Vector3i(wx_b + d2.x, y, base_z + lz_b)
						if not is_cell_opaque(nb_b) and get_sky_light(nb_b) < lv_b - SKY_DECAY_LATERAL:
							sky_queue.append(Vector3i(wx_b, y, base_z + lz_b))
			else:
				var lz_b: int = 0 if d2.y < 0 else (CHUNK_SIZE - 1)
				var wz_b: int = base_z + lz_b
				var z_off_b: int = y_off + lz_b * CHUNK_SIZE
				for lx_b in CHUNK_SIZE:
					var lv_b: int = (cd.data[z_off_b + lx_b] >> SKY_SHIFT) & 0x0F
					if lv_b > SKY_DECAY_LATERAL:
						var nb_b := Vector3i(base_x + lx_b, y, wz_b + d2.y)
						if not is_cell_opaque(nb_b) and get_sky_light(nb_b) < lv_b - SKY_DECAY_LATERAL:
							sky_queue.append(Vector3i(base_x + lx_b, y, wz_b))

	if not sky_queue.is_empty():
		_flood_sky(sky_queue, dirty_chunks)

	# 3. Re-propagate any registered block-light emitters within reach of this chunk.
	var has_emitters: bool = false
	if not _emitters.is_empty():
		var blk_queue: Array[Vector3i] = []
		for em_cell: Vector3i in _emitters:
			if (
				em_cell.x >= base_x - MAX_LIGHT
				and em_cell.x < base_x + CHUNK_SIZE + MAX_LIGHT
				and em_cell.z >= base_z - MAX_LIGHT
				and em_cell.z < base_z + CHUNK_SIZE + MAX_LIGHT
			):
				has_emitters = true
				var lv: int = int(_emitters[em_cell])
				_set_block_light(em_cell, lv, dirty_chunks)
				blk_queue.append(em_cell)
		if not blk_queue.is_empty():
			_flood_block(blk_queue, dirty_chunks)

	cd.is_uniform_open_sky = (not has_shadowed_air) and (not has_emitters)
	# Only dirty a neighbor chunk when it was previously marked uniform open sky
	# and now borders a non-uniform chunk (avoids refresh storms on queue_all()).
	if not cd.is_uniform_open_sky:
		for d2: Vector2i in [Vector2i(-1, 0), Vector2i(1, 0), Vector2i(0, -1), Vector2i(0, 1)]:
			var nck: Vector2i = chunk + d2
			var ncd := _chunks.get(nck, null) as ChunkLightData
			if ncd != null and ncd.is_uniform_open_sky:
				dirty_chunks[nck] = true

	var out: Array[Vector2i] = []
	out.assign(dirty_chunks.keys())
	return out


func set_emitter(cell: Vector3i, level: int) -> Array[Vector2i]:
	var clamped: int = clampi(level, 0, MAX_LIGHT)
	if clamped <= 0:
		return remove_emitter(cell)
	var prev: int = int(_emitters.get(cell, 0))
	if prev == clamped and get_block_light(cell) >= clamped:
		return []

	var dirty_chunks: Dictionary = {}
	if prev > clamped:
		_emitters[cell] = clamped
		_clear_and_reprop_block([cell], dirty_chunks)
	else:
		_emitters[cell] = clamped
		if _chunks.has(_cell_to_chunk(cell)):
			_set_block_light(cell, clamped, dirty_chunks)
			_flood_block([cell], dirty_chunks)

	var out: Array[Vector2i] = []
	out.assign(dirty_chunks.keys())
	return out


func remove_emitter(cell: Vector3i) -> Array[Vector2i]:
	if not _emitters.has(cell):
		return []
	_emitters.erase(cell)
	var dirty_chunks: Dictionary = {}
	if _chunks.has(_cell_to_chunk(cell)):
		_clear_and_reprop_block([cell], dirty_chunks)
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
	var blk_clear_seeds: Array[Vector3i] = []
	var blk_add_seeds: Array[Vector3i] = []

	for cell: Vector3i in cells:
		var chunk := _cell_to_chunk(cell)
		var cd := _chunks.get(chunk, null) as ChunkLightData
		if cd == null:
			continue
		cd.ensure_y(cell.y)

		if is_cell_opaque(cell):
			# Block became opaque: clear sky & block light here and in any
			# direct sky column shadowed underneath it.
			var old_sky: int = get_sky_light(cell)
			if old_sky > 0:
				sky_clear_seeds.append(cell)
				if old_sky == MAX_LIGHT:
					var y: int = cell.y - 1
					while y >= cd.min_y:
						var below := Vector3i(cell.x, y, cell.z)
						if is_cell_opaque(below):
							break
						if get_sky_light(below) == MAX_LIGHT:
							sky_clear_seeds.append(below)
						else:
							break
						y -= 1
			if get_block_light(cell) > 0:
				blk_clear_seeds.append(cell)
		else:
			# Block became transparent: restore direct skylight if open above,
			# and seed sky/block flood-fill from neighbors.
			var above_sky: int = get_sky_light(cell + Vector3i(0, 1, 0))
			if above_sky == MAX_LIGHT:
				var y: int = cell.y
				while y >= cd.min_y:
					var col_cell := Vector3i(cell.x, y, cell.z)
					if is_cell_opaque(col_cell):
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

			if _emitters.has(cell):
				_set_block_light(cell, int(_emitters[cell]), dirty_chunks)
				blk_add_seeds.append(cell)
			for d: Vector3i in DIRS_6:
				var nb: Vector3i = cell + d
				if get_block_light(nb) > 1:
					blk_add_seeds.append(nb)

	if not sky_clear_seeds.is_empty():
		_clear_and_reprop_sky(sky_clear_seeds, dirty_chunks)
	if not sky_add_seeds.is_empty():
		_flood_sky(sky_add_seeds, dirty_chunks)
	if not blk_clear_seeds.is_empty():
		_clear_and_reprop_block(blk_clear_seeds, dirty_chunks)
	if not blk_add_seeds.is_empty():
		_flood_block(blk_add_seeds, dirty_chunks)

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
			if is_cell_opaque(nb):
				continue
			if get_sky_light(nb) < next_lv:
				if _set_sky_light(nb, next_lv, dirty_chunks):
					queue.append(nb)


func _flood_block(queue: Array[Vector3i], dirty_chunks: Dictionary) -> void:
	var head: int = 0
	while head < queue.size():
		var cell: Vector3i = queue[head]
		head += 1
		var lv: int = get_block_light(cell)
		if lv <= 1:
			continue
		var next_lv: int = lv - 1
		for d: Vector3i in DIRS_6:
			var nb: Vector3i = cell + d
			var nchunk := _cell_to_chunk(nb)
			if not _chunks.has(nchunk):
				continue
			if is_cell_opaque(nb):
				continue
			if get_block_light(nb) < next_lv:
				if _set_block_light(nb, next_lv, dirty_chunks):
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


## 2-pass PlanetSmith/Minecraft removal BFS for block light.
func _clear_and_reprop_block(seeds: Array[Vector3i], dirty_chunks: Dictionary) -> void:
	var clear_cells: Array[Vector3i] = []
	var clear_vals: PackedInt32Array = PackedInt32Array()
	var reprop_queue: Array[Vector3i] = []
	var cleared_set: Dictionary = {}

	for cell: Vector3i in seeds:
		var old_v: int = get_block_light(cell)
		if old_v > 0:
			_set_block_light(cell, 0, dirty_chunks)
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
			var nb_v: int = get_block_light(nb)
			if nb_v == 0:
				continue
			if nb_v < old_v:
				_set_block_light(nb, 0, dirty_chunks)
				clear_cells.append(nb)
				clear_vals.append(nb_v)
				cleared_set[nb] = true
			else:
				reprop_queue.append(nb)

	# Restore any surviving emitters that happened to sit inside the cleared wave.
	for em_cell: Vector3i in _emitters:
		if cleared_set.has(em_cell) and not is_cell_opaque(em_cell):
			var lv: int = int(_emitters[em_cell])
			_set_block_light(em_cell, lv, dirty_chunks)
			reprop_queue.append(em_cell)

	if not reprop_queue.is_empty():
		_flood_block(reprop_queue, dirty_chunks)


## Smooth 4-neighbor corner light sample returned as Vector2i(sky_0_255, blk_0_255)
## for Mesh.ARRAY_CUSTOM0 (RG8_UNORM).
func sample_vertex_light_bytes(
	outside: Vector3i,
	u_axis: int,
	v_axis: int,
	du: int,
	dv: int
) -> Vector2i:
	var b0: int = get_light_byte(outside)
	var sky_sum: int = (b0 >> SKY_SHIFT) & 0x0F
	var blk_sum: int = b0 & BLOCK_MASK
	var count: int = 1

	var side_u: Vector3i = outside
	side_u[u_axis] += du
	var side_v: Vector3i = outside
	side_v[v_axis] += dv
	var u_open: bool = not is_cell_opaque(side_u)
	var v_open: bool = not is_cell_opaque(side_v)

	if u_open:
		var bu: int = get_light_byte(side_u)
		sky_sum += (bu >> SKY_SHIFT) & 0x0F
		blk_sum += bu & BLOCK_MASK
		count += 1
	if v_open:
		var bv: int = get_light_byte(side_v)
		sky_sum += (bv >> SKY_SHIFT) & 0x0F
		blk_sum += bv & BLOCK_MASK
		count += 1
	if u_open or v_open:
		var diag: Vector3i = outside
		diag[u_axis] += du
		diag[v_axis] += dv
		if not is_cell_opaque(diag):
			var bd: int = get_light_byte(diag)
			sky_sum += (bd >> SKY_SHIFT) & 0x0F
			blk_sum += bd & BLOCK_MASK
			count += 1

	var sky_byte: int = clampi(int(roundf((float(sky_sum) / float(count)) * (255.0 / 15.0))), 0, 255)
	var blk_byte: int = clampi(int(roundf((float(blk_sum) / float(count)) * (255.0 / 15.0))), 0, 255)
	return Vector2i(sky_byte, blk_byte)


## True when `center_chunk` and all computed chunks in its 3x3 neighborhood have
## uniform open skylight (no roofs/caves/shadowed air and no block-light emitters).
## ChunkMesher can safely route these chunks through C++ TerrainNative at full speed.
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

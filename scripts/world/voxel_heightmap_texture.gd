class_name VoxelHeightmapTexture
extends RefCounted

## Lightweight 2D FORMAT_RF ImageTexture storing the highest solid voxel top Y
## (in world space) per X/Z column inside a square window around a center point.
##
## Uses zero-allocation top-down chunk queries (`NavGridMap.fill_chunk_top_y`),
## incremental per-chunk updates via NavGridMap signals, and budgeted chunk
## baking so emitters never cause frame hitches.

const EMPTY_HEIGHT: float = -10000.0
const EMPTY_INT_Y: int = -2147483648
const CHUNKS_PER_TICK: int = 4

var texture: ImageTexture = null
var origin_xz: Vector2 = Vector2.ZERO
var extent: float = 128.0
var size: int = 128

var _image: Image = null
var _heights: PackedFloat32Array = PackedFloat32Array()
var _chunk_top_buf: PackedInt32Array = PackedInt32Array()
var _cached_grid: NavGridMap = null
var _non_solid_items: Dictionary = {}
var _min_cx: int = 0
var _min_cz: int = 0
var _max_cx: int = 0
var _max_cz: int = 0
var _c_min := Vector2i.ZERO
var _c_max := Vector2i.ZERO
var _initialized: bool = false
var _last_center_cell := Vector3i(999999, 0, 999999)
var _dirty_chunks: Dictionary = {}  # Vector2i -> true
var _upload_pending: bool = false
var _cooldown: float = 0.0


func _init() -> void:
	_chunk_top_buf.resize(256)


static func find_grid(from_node: Node) -> NavGridMap:
	if from_node == null:
		return null
	var tree := from_node.get_tree()
	if tree == null or tree.current_scene == null:
		return null
	var by_group := tree.get_first_node_in_group(&"nav_grid")
	if by_group is NavGridMap:
		return by_group as NavGridMap
	return _search_grid(tree.current_scene)


static func _search_grid(root: Node) -> NavGridMap:
	if root is NavGridMap:
		return root as NavGridMap
	for child: Node in root.get_children():
		var found := _search_grid(child)
		if found != null:
			return found
	return null


## Advances budgeted heightmap updates. Returns true ONLY when the GPU texture
## was created or updated (so callers only rebind shader uniforms on change).
func tick(
	from_node: Node,
	center_world: Vector3,
	tex_size: int,
	delta: float
) -> bool:
	if _cached_grid == null or not is_instance_valid(_cached_grid):
		var found := find_grid(from_node)
		if found == null or found.mesh_library == null:
			return false
		_bind_grid(found)

	var grid := _cached_grid
	var clamped_size := maxi(16, tex_size)
	var center_cell := grid.local_to_map(grid.to_local(center_world))
	var moved_far := (
		absi(center_cell.x - _last_center_cell.x) >= 8
		or absi(center_cell.z - _last_center_cell.z) >= 8
	)

	if not _initialized or size != clamped_size or moved_far:
		_reset_window(center_cell, clamped_size)

	if _dirty_chunks.is_empty():
		if _upload_pending:
			_upload_pending = false
			_upload_texture()
			return true
		return false

	_cooldown -= delta
	if _cooldown > 0.0:
		return false

	var processed := 0
	var keys := _dirty_chunks.keys()
	for k: Variant in keys:
		var chunk := k as Vector2i
		_dirty_chunks.erase(chunk)
		_bake_chunk(chunk)
		_upload_pending = true
		processed += 1
		if processed >= CHUNKS_PER_TICK:
			break

	if _dirty_chunks.is_empty() and _upload_pending:
		_upload_pending = false
		_upload_texture()
		_cooldown = 0.25
		return true

	return false


func _bind_grid(grid: NavGridMap) -> void:
	_cached_grid = grid
	_rebuild_non_solid_set(grid)
	if not grid.blocks_placed.is_connected(_on_blocks_changed):
		grid.blocks_placed.connect(_on_blocks_changed)
	if not grid.blocks_removed.is_connected(_on_blocks_removed):
		grid.blocks_removed.connect(_on_blocks_removed)
	if not grid.chunk_loaded.is_connected(_on_chunk_changed):
		grid.chunk_loaded.connect(_on_chunk_changed)
	if not grid.chunk_unloaded.is_connected(_on_chunk_changed):
		grid.chunk_unloaded.connect(_on_chunk_changed)


func _rebuild_non_solid_set(grid: NavGridMap) -> void:
	_non_solid_items.clear()
	var lib := grid.mesh_library
	if lib == null:
		return
	for id: int in lib.get_item_list():
		var lower := String(lib.get_item_name(id)).to_lower()
		if lower.begins_with("navmarker") or lower.begins_with("water_"):
			_non_solid_items[id] = true


func _reset_window(center_cell: Vector3i, clamped_size: int) -> void:
	var grid := _cached_grid
	var cs := grid.cell_size
	var half := clamped_size >> 1

	size = clamped_size
	_last_center_cell = center_cell
	_min_cx = center_cell.x - half
	_min_cz = center_cell.z - half
	_max_cx = _min_cx + size - 1
	_max_cz = _min_cz + size - 1

	if _image == null or _image.get_width() != size:
		_image = Image.create(size, size, false, Image.FORMAT_RF)
	if _heights.size() != size * size:
		_heights.resize(size * size)
	_heights.fill(EMPTY_HEIGHT)

	_c_min = NavGridMap.cell_to_chunk(Vector3i(_min_cx, 0, _min_cz))
	_c_max = NavGridMap.cell_to_chunk(Vector3i(_max_cx, 0, _max_cz))

	_dirty_chunks.clear()
	for cx in range(_c_min.x, _c_max.x + 1):
		for cz in range(_c_min.y, _c_max.y + 1):
			_dirty_chunks[Vector2i(cx, cz)] = true

	var min_local := grid.map_to_local(Vector3i(_min_cx, 0, _min_cz))
	min_local.x -= cs.x * 0.5
	min_local.z -= cs.z * 0.5
	var min_world := grid.global_transform * min_local
	origin_xz = Vector2(min_world.x, min_world.z)
	extent = float(size) * maxf(cs.x, cs.z)
	_initialized = true
	_upload_pending = true


func _bake_chunk(chunk: Vector2i) -> void:
	if _cached_grid == null:
		return
	var grid := _cached_grid
	grid.fill_chunk_top_y(chunk, _chunk_top_buf, EMPTY_INT_Y, _non_solid_items)

	var base_x: int = chunk.x * NavGridMap.CHUNK_SIZE
	var base_z: int = chunk.y * NavGridMap.CHUNK_SIZE
	var lx_start: int = maxi(0, _min_cx - base_x)
	var lx_end: int = mini(NavGridMap.CHUNK_SIZE - 1, _max_cx - base_x)
	var lz_start: int = maxi(0, _min_cz - base_z)
	var lz_end: int = mini(NavGridMap.CHUNK_SIZE - 1, _max_cz - base_z)
	if lx_start > lx_end or lz_start > lz_end:
		return

	var cs_y: float = grid.cell_size.y
	var y_origin: float = grid.global_position.y + cs_y
	# map_to_local(0, y, 0).y + cs_y * 0.5 == (y + 1.0) * cs_y when cell_center_y is true.
	if not grid.cell_center_y:
		y_origin = grid.global_position.y + cs_y * 0.5

	for lz in range(lz_start, lz_end + 1):
		var iz: int = base_z + lz - _min_cz
		var row_off: int = iz * size - _min_cx + base_x
		var buf_row: int = lz << 4
		for lx in range(lx_start, lx_end + 1):
			var top_cell_y: int = _chunk_top_buf[buf_row | lx]
			_heights[row_off + lx] = (
				EMPTY_HEIGHT
				if top_cell_y == EMPTY_INT_Y
				else y_origin + float(top_cell_y) * cs_y
			)


func _upload_texture() -> void:
	_image.set_data(size, size, false, Image.FORMAT_RF, _heights.to_byte_array())
	if texture == null or texture.get_width() != size:
		texture = ImageTexture.create_from_image(_image)
	else:
		texture.update(_image)


func _on_blocks_changed(cells: Array[Vector3i], _item: int) -> void:
	var seen: Dictionary = {}
	for cell: Vector3i in cells:
		var chunk: Vector2i = NavGridMap.cell_to_chunk(cell)
		if seen.has(chunk):
			continue
		seen[chunk] = true
		_mark_chunk_if_in_bounds(chunk)


func _on_blocks_removed(cells: Array[Vector3i]) -> void:
	var seen: Dictionary = {}
	for cell: Vector3i in cells:
		var chunk: Vector2i = NavGridMap.cell_to_chunk(cell)
		if seen.has(chunk):
			continue
		seen[chunk] = true
		_mark_chunk_if_in_bounds(chunk)


func _on_chunk_changed(chunk: Vector2i) -> void:
	_mark_chunk_if_in_bounds(chunk)


func _mark_chunk_if_in_bounds(chunk: Vector2i) -> void:
	if not _initialized:
		return
	if (
		chunk.x >= _c_min.x
		and chunk.x <= _c_max.x
		and chunk.y >= _c_min.y
		and chunk.y <= _c_max.y
	):
		_dirty_chunks[chunk] = true

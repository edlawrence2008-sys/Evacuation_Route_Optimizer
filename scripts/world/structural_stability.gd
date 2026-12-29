class_name StructuralStability
extends RefCounted

## Deterministic support field for the voxel world.
##
## Model (matches the design in docs/STRUCTURAL_INTEGRITY.md):
##   - Bedrock and other anchored materials are roots with infinite reach.
##   - Support propagates straight up with no loss, so a pillar keeps the
##     reach of its anchor at every height.
##   - Each lateral step costs 1. A concrete face at 8 supports 7 next to it.
##   - A cell's value is min(incoming, material reach). Wood next to concrete 8
##     still caps at 4.
##   - 0 means unsupported. It does not support anything above it either.
##
## Evaluation is windowed: an edit can only change cells within
## `max_reach` lateral steps, and a cell at that distance can only receive from
## a column at most another `max_reach` farther out. The window is therefore
## `2 * max_reach` columns wide, which keeps an edit bounded even in a huge
## world. Cells outside the window are not needed: with values capped at
## `max_reach`, a cell more than `2 * max_reach` away can contribute at most 0.
##
## The grid is accessed through duck typing (no NavGridMap type reference) to
## avoid a script cycle with gridmap.gd.

const MATERIALS = preload("res://scripts/block_materials.gd")

const STABILITY_ANCHORED: int = MATERIALS.STABILITY_ANCHORED
const STABILITY_UNSUPPORTED: int = MATERIALS.STABILITY_UNSUPPORTED
const MAX_WINDOW_CELLS: int = 60000

const DIR_UP := Vector3i(0, 1, 0)
const DIR_DOWN := Vector3i(0, -1, 0)

const DIRS_6: Array[Vector3i] = [
	DIR_UP,
	DIR_DOWN,
	Vector3i(1, 0, 0),
	Vector3i(-1, 0, 0),
	Vector3i(0, 0, 1),
	Vector3i(0, 0, -1),
]

const DIRS_LATERAL: Array[Vector3i] = [
	Vector3i(1, 0, 0),
	Vector3i(-1, 0, 0),
	Vector3i(0, 0, 1),
	Vector3i(0, 0, -1),
]

var _grid: Node
var _reach_cache: Dictionary = {}
var _anchor_cache: Dictionary = {}
var _max_reach: int = 0
var _buckets: Array = []
var _raw: PackedInt32Array = PackedInt32Array()
var _caps: PackedInt32Array = PackedInt32Array()


func _init(grid: Node) -> void:
	_grid = grid
	_buckets.resize(STABILITY_ANCHORED + 1)
	for index in _buckets.size():
		_buckets[index] = []


## Drops cached item lookups. Editor tools call this after rebuilding blocks.
func invalidate_items() -> void:
	_reach_cache.clear()
	_anchor_cache.clear()
	_max_reach = 0


func max_reach() -> int:
	if _max_reach <= 0:
		_max_reach = maxi(1, MATERIALS.max_stability_reach())
	return _max_reach


func overhang_support_enabled() -> bool:
	if _grid != null and "overhang_support_enabled" in _grid:
		return bool(_grid.overhang_support_enabled)
	return true


## Lateral distance at which an edit can still change support.
func decision_radius() -> int:
	return max_reach()


## How far the evaluation window reaches. See the class comment for the proof.
func window_radius() -> int:
	return max_reach() * 2


func reach_of(item: int) -> int:
	var cached: Variant = _reach_cache.get(item, null)
	if cached != null:
		return int(cached)

	var value: int = MATERIALS.FALLBACK_STABILITY_REACH
	var library: MeshLibrary = _grid.mesh_library
	if library != null and library.get_item_list().has(item):
		value = MATERIALS.stability_reach_for_item(
			String(library.get_item_name(item))
		)
	_reach_cache[item] = value
	return value


func is_anchor(item: int) -> bool:
	var cached: Variant = _anchor_cache.get(item, null)
	if cached != null:
		return bool(cached)

	var value := false
	var library: MeshLibrary = _grid.mesh_library
	if library != null and library.get_item_list().has(item):
		value = MATERIALS.is_anchored(String(library.get_item_name(item)))
	_anchor_cache[item] = value
	return value


## Evaluates the support window around `center`. `center` may be solid (a
## query or a fresh placement) or air (a cell that was just removed).
##
## Returns:
##   values      {Vector3i: int}  support for every cell in the window
##   cells       Array[Vector3i]  the window's solid cells
##   unsupported Array[Vector3i]  zero-valued cells within decision radius
##   aborted     bool             true when the window exceeded its cell cap
func evaluate_around(center: Vector3i, extra_seeds: Array[Vector3i] = []) -> Dictionary:
	# Fast path (post-removal): if `center` and the cell directly above it are
	# air, and every solid lateral neighbor (plus the cell directly below when
	# overhang support is enabled) is already anchored straight down to bedrock,
	# no cell's support could have depended on `center` — zero collapses possible.
	if extra_seeds.is_empty() and int(_grid.get_block_item(center)) < 0 and int(_grid.get_block_item(center + DIR_UP)) < 0:
		var all_neighbors_anchored: bool = true
		var dummy_items: Dictionary = {}
		var dummy_cache: Dictionary = {}
		var dummy_neg_cache: Dictionary = {}
		if overhang_support_enabled():
			var down: Vector3i = center + DIR_DOWN
			var down_item: int = int(_grid.get_block_item(down))
			if down_item >= 0:
				dummy_items[down] = down_item
				if not _is_column_anchored_below(down.x, down.z, down.y, dummy_items, dummy_cache, dummy_neg_cache):
					all_neighbors_anchored = false
		if all_neighbors_anchored:
			for offset: Vector3i in DIRS_LATERAL:
				var nb: Vector3i = center + offset
				var nb_item: int = int(_grid.get_block_item(nb))
				if nb_item >= 0:
					dummy_items[nb] = nb_item
					if not _is_column_anchored_below(nb.x, nb.z, nb.y, dummy_items, dummy_cache, dummy_neg_cache):
						all_neighbors_anchored = false
						break
		if all_neighbors_anchored:
			return {
				"values": {},
				"cells": [],
				"unsupported": [],
				"aborted": false,
			}

	var radius: int = window_radius()
	var collected: Dictionary = _collect_window(center, radius, extra_seeds)
	var cells: Array[Vector3i] = collected["cells"]

	if bool(collected["aborted"]):
		return {
			"values": {},
			"cells": cells,
			"unsupported": [],
			"aborted": true,
		}

	var values: Dictionary = _relax(cells, collected["items"], collected.get("anchors", {}))
	var decision: int = decision_radius()
	var center_column := Vector2i(center.x, center.z)
	var unsupported: Array[Vector3i] = []

	# Only report zeros within one decision radius of the center. Values near
	# the window edge can be underestimated because their support lies outside
	# the evaluated window. The caller selects centers so every edited cell is
	# within this radius of one center, which is what covers a long batch.
	for cell: Vector3i in cells:
		if int(values[cell]) > STABILITY_UNSUPPORTED:
			continue
		if _column_distance(cell, center_column) <= decision:
			unsupported.append(cell)

	return {
		"values": values,
		"cells": cells,
		"unsupported": unsupported,
		"aborted": false,
	}


## True when `cell` is an anchor or rests on an unbroken solid column down to
## an anchor. Callers processing a batch can pass shared `col_cache` /
## `neg_cache` dictionaries to avoid redundant vertical scans in the same column.
func is_cell_anchored_below(
	cell: Vector3i,
	col_cache: Dictionary = {},
	neg_cache: Dictionary = {}
) -> bool:
	var item: int = int(_grid.get_block_item(cell))
	if item < 0:
		return false
	if is_anchor(item):
		return true
	var items: Dictionary = {cell: item}
	return _is_column_anchored_below(cell.x, cell.z, cell.y, items, col_cache, neg_cache)


## Support value of one solid cell, or -1 when the cell is empty/air.
func stability_at(cell: Vector3i) -> int:
	var item: int = int(_grid.get_block_item(cell))
	if item < 0:
		return -1
	if is_anchor(item):
		return STABILITY_ANCHORED
	var items: Dictionary = {cell: item}
	var col_cache: Dictionary = {}
	var neg_cache: Dictionary = {}
	if _is_column_anchored_below(cell.x, cell.z, cell.y, items, col_cache, neg_cache):
		return reach_of(item)
	var result: Dictionary = evaluate_around(cell)
	return int(result["values"].get(cell, -1))


## Support field for an explicit set of cells. Used by the debug overlay: the
## caller passes the cells it wants to draw plus enough margin that the draw
## area is not on the set's boundary. Cells outside the set are treated as air.
func field_for_cells(
	cells: Array[Vector3i],
	extra_anchors: Array[Vector3i] = []
) -> Dictionary:
	var solid: Array[Vector3i] = []
	var items: Dictionary = {}
	var anchors: Dictionary = {}

	for cell: Vector3i in extra_anchors:
		anchors[cell] = true

	for cell: Vector3i in cells:
		var item: int = int(_grid.get_block_item(cell))
		if item < 0:
			continue
		solid.append(cell)
		items[cell] = item

	return _relax(solid, items, anchors)


func _column_distance(cell: Vector3i, column: Vector2i) -> int:
	return absi(cell.x - column.x) + absi(cell.z - column.y)


## Connected solid cells around `center` within `radius` columns.
## Stops descending in columns below `center.y` as soon as a cell is proven
## solidly anchored straight down to bedrock/anchor, avoiding 60k-cell floods
## deep into natural terrain while staying 100% equivalent for all cells >= center.y.
func _collect_window(center: Vector3i, radius: int, extra_seeds: Array[Vector3i] = []) -> Dictionary:
	var cells: Array[Vector3i] = []
	var seen: Dictionary = {}
	var items: Dictionary = {}
	var anchors: Dictionary = {}
	var anchored_col_cache: Dictionary = {}
	var unanchored_col_cache: Dictionary = {}
	var stack: Array[Vector3i] = []
	var center_column := Vector2i(center.x, center.z)

	var center_item: int = int(_grid.get_block_item(center))
	if center_item >= 0:
		items[center] = center_item
		stack.append(center)

	for offset: Vector3i in DIRS_6:
		var neighbour: Vector3i = center + offset
		if items.has(neighbour):
			continue
		var item: int = int(_grid.get_block_item(neighbour))
		if item >= 0:
			items[neighbour] = item
			stack.append(neighbour)

	for seed_cell: Vector3i in extra_seeds:
		if items.has(seed_cell):
			continue
		if _column_distance(seed_cell, center_column) > radius:
			continue
		var s_item: int = int(_grid.get_block_item(seed_cell))
		if s_item >= 0:
			items[seed_cell] = s_item
			stack.append(seed_cell)

	while not stack.is_empty():
		var cell: Vector3i = stack.pop_back()
		if seen.has(cell):
			continue
		if _column_distance(cell, center_column) > radius:
			continue

		seen[cell] = true
		cells.append(cell)

		if cells.size() >= MAX_WINDOW_CELLS:
			return {"cells": cells, "items": items, "anchors": anchors, "aborted": true}

		var in_center_upper_col: bool = (cell.x == center.x and cell.z == center.z and cell.y >= center.y)
		if not in_center_upper_col:
			if _is_column_anchored_below(cell.x, cell.z, cell.y, items, anchored_col_cache, unanchored_col_cache):
				anchors[cell] = true
				continue

		var cell_reach: int = reach_of(int(items.get(cell, -1)))

		for offset: Vector3i in DIRS_6:
			var neighbour: Vector3i = cell + offset
			if seen.has(neighbour) or items.has(neighbour):
				continue
			var item: int = int(_grid.get_block_item(neighbour))
			if item >= 0:
				# Lateral support requires capped reach > 1, so two adjacent reach <= 1
				# blocks (such as natural soil/rock over caves) can never support each other.
				# Dragged placement batches are seeded directly via `extra_seeds`.
				if offset.y == 0 and cell_reach <= 1 and reach_of(item) <= 1:
					continue
				items[neighbour] = item
				stack.append(neighbour)

	return {"cells": cells, "items": items, "anchors": anchors, "aborted": false}


func _is_column_anchored_below(
	x: int,
	z: int,
	start_y: int,
	items: Dictionary,
	col_cache: Dictionary,
	neg_cache: Dictionary
) -> bool:
	var col_key := Vector2i(x, z)
	var stop_y: int = -256
	var hit_cached_anchor: bool = false
	if col_cache.has(col_key):
		var span: Vector2i = col_cache[col_key]
		if start_y <= span.x and start_y >= span.y:
			return true
		if start_y > span.x:
			stop_y = span.x
			hit_cached_anchor = true

	var hit_cached_neg: bool = false
	if not hit_cached_anchor and neg_cache.has(col_key):
		var nspan: Vector2i = neg_cache[col_key]
		if start_y <= nspan.x and start_y >= nspan.y:
			return false
		if start_y > nspan.x:
			stop_y = nspan.x
			hit_cached_neg = true

	if not hit_cached_anchor and not hit_cached_neg:
		var min_y_floor: int = int(_grid.min_block_y) if _grid.get("min_block_y") != null else -256
		if _grid.has_method("get_chunk_lowest_block_y") and _grid.has_method("cell_to_chunk"):
			var low_y: int = int(_grid.get_chunk_lowest_block_y(_grid.cell_to_chunk(Vector3i(x, start_y, z))))
			if low_y > min_y_floor and low_y <= start_y:
				min_y_floor = low_y
		stop_y = min_y_floor

	for y in range(start_y, stop_y - 1, -1):
		var probe := Vector3i(x, y, z)
		var item: int = int(items[probe]) if items.has(probe) else int(_grid.get_block_item(probe))
		if item < 0:
			neg_cache[col_key] = Vector2i(start_y, y)
			return false
		if hit_cached_anchor and y == stop_y:
			var old_span: Vector2i = col_cache[col_key]
			col_cache[col_key] = Vector2i(start_y, old_span.y)
			return true
		if hit_cached_neg and y == stop_y:
			var old_nspan: Vector2i = neg_cache[col_key]
			neg_cache[col_key] = Vector2i(start_y, old_nspan.y)
			return false
		if is_anchor(item):
			col_cache[col_key] = Vector2i(start_y, y)
			return true
	neg_cache[col_key] = Vector2i(start_y, stop_y)
	return false


## Highest-first relaxation over the supplied cell set.
##
## Two values are tracked per cell:
##   raw[cell]    support arriving from an anchor or a lateral neighbour
##   value[cell]  raw capped by the cell's own material reach (what is shown)
##
## Vertical edges carry `raw` unchanged: a grass block on bedrock displays 1
## because it can only span one block sideways, but it still passes the column's
## full support to the concrete built on top. Capping vertically as well would
## make every structure on natural ground start at 1.
##
## Lateral edges spend one point from the neighbour's *capped* value, which is
## what makes wood beside concrete 8 become 4 and then 3.
func _relax(
	cells: Array[Vector3i],
	items: Dictionary,
	extra_anchors: Dictionary = {}
) -> Dictionary:
	var n: int = cells.size()
	if n == 0:
		return {}

	_raw.resize(n)
	_caps.resize(n)
	var cell_to_idx: Dictionary = {}
	var buckets: Array = _buckets
	var anchor_bucket: Array = buckets[STABILITY_ANCHORED]

	for i in n:
		var cell: Vector3i = cells[i]
		cell_to_idx[cell] = i
		var item: int = int(items.get(cell, -1))
		_caps[i] = reach_of(item)
		if extra_anchors.has(cell) or is_anchor(item):
			_raw[i] = STABILITY_ANCHORED
			anchor_bucket.append(i)
		else:
			_raw[i] = STABILITY_UNSUPPORTED

	var index: int = STABILITY_ANCHORED
	var allow_overhang: bool = overhang_support_enabled()

	while index >= 1:
		var bucket: Array = buckets[index]

		if bucket.is_empty():
			index -= 1
			continue

		var idx: int = int(bucket.pop_back())
		if _raw[idx] != index:
			continue

		var cell: Vector3i = cells[idx]
		var capped: int = mini(index, _caps[idx])

		# Vertical: no loss and no cap by the intermediate block. A pillar keeps
		# the column's support all the way up regardless of its material.
		var up_idx: int = int(cell_to_idx.get(cell + DIR_UP, -1))
		if up_idx >= 0 and index > _raw[up_idx]:
			_raw[up_idx] = index
			buckets[index].append(up_idx)

		# Lateral and downward overhang: one step costs one point and uses this
		# block's capped reach. Reach-1 materials (dirt/grass/glass) still stop here.
		if capped <= 1:
			continue

		var candidate: int = capped - 1
		var cand_bucket: Array = buckets[candidate]
		if allow_overhang:
			var down_idx: int = int(cell_to_idx.get(cell + DIR_DOWN, -1))
			if down_idx >= 0 and candidate > _raw[down_idx]:
				_raw[down_idx] = candidate
				cand_bucket.append(down_idx)

		for offset: Vector3i in DIRS_LATERAL:
			var nb_idx: int = int(cell_to_idx.get(cell + offset, -1))
			if nb_idx >= 0 and candidate > _raw[nb_idx]:
				_raw[nb_idx] = candidate
				cand_bucket.append(nb_idx)

	var values: Dictionary = {}
	for i in n:
		values[cells[i]] = mini(_raw[i], _caps[i])

	return values

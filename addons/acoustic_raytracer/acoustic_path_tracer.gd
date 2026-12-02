class_name AcousticPathTracer
extends RefCounted

## Traces indirect acoustic air paths around walls, through doorways, and down
## corridors when direct line-of-sight between a sound source and listener is
## blocked.
##
## Backend priority:
##   1. Fast Voxel Air-A* via NavGridMap (group "grid_map", O(1) RAM lookups,
##      cached per (source_cell, listener_cell, world_version) and invalidated
##      automatically on block_placed / block_removed / structure_collapsed).
##   2. Standalone Physics Ray Diffraction fallback (1-bounce corner/edge probe)
##      for scenes without a GridMap.

const NEIGHBORS_6: Array[Vector3i] = [
	Vector3i(1, 0, 0),
	Vector3i(-1, 0, 0),
	Vector3i(0, 1, 0),
	Vector3i(0, -1, 0),
	Vector3i(0, 0, 1),
	Vector3i(0, 0, -1),
]

## Maximum A* voxel expansions per query (prevents stalls in sealed rooms).
var max_expansions: int = 256
## Maximum acoustic path length relative to max_distance.
var max_path_distance: float = 48.0
## Maximum cached (source_cell, listener_cell) entries.
var max_cache_entries: int = 128

var _grid_map: Node = null
var _world_version: int = 0
var _cache: Dictionary = {}
var _cache_order: Array = []


## Binds to the active NavGridMap (if any) and subscribes to geometry-change
## signals so cached acoustic paths stay accurate during live building/collapse.
func bind_grid_map(grid_map: Node) -> void:
	if _grid_map == grid_map:
		return
	_unbind_grid_map()
	_grid_map = grid_map
	_world_version += 1
	_cache.clear()
	_cache_order.clear()
	if _grid_map == null or not is_instance_valid(_grid_map):
		return
	if _grid_map.has_signal("block_placed") and not _grid_map.is_connected("block_placed", _on_world_changed):
		_grid_map.connect("block_placed", _on_world_changed)
	if _grid_map.has_signal("block_removed") and not _grid_map.is_connected("block_removed", _on_world_changed):
		_grid_map.connect("block_removed", _on_world_changed)
	if _grid_map.has_signal("structure_collapsed") and not _grid_map.is_connected("structure_collapsed", _on_world_changed):
		_grid_map.connect("structure_collapsed", _on_world_changed)


func auto_bind_from_tree(tree: SceneTree) -> void:
	if _grid_map != null and is_instance_valid(_grid_map) and _grid_map.is_inside_tree():
		return
	if tree == null:
		return
	var gm: Node = tree.get_first_node_in_group("grid_map")
	if gm != null:
		bind_grid_map(gm)


func invalidate_cache() -> void:
	_world_version += 1
	_cache.clear()
	_cache_order.clear()


func _unbind_grid_map() -> void:
	if _grid_map == null or not is_instance_valid(_grid_map):
		return
	if _grid_map.has_signal("block_placed") and _grid_map.is_connected("block_placed", _on_world_changed):
		_grid_map.disconnect("block_placed", _on_world_changed)
	if _grid_map.has_signal("block_removed") and _grid_map.is_connected("block_removed", _on_world_changed):
		_grid_map.disconnect("block_removed", _on_world_changed)
	if _grid_map.has_signal("structure_collapsed") and _grid_map.is_connected("structure_collapsed", _on_world_changed):
		_grid_map.disconnect("structure_collapsed", _on_world_changed)


func _on_world_changed(_a: Variant = null, _b: Variant = null) -> void:
	_world_version += 1
	_cache.clear()
	_cache_order.clear()


## Traces an indirect acoustic path from `source_pos` to `listener_pos`.
## Returns a Dictionary:
##   {
##     "found": bool,
##     "points": PackedVector3Array,       # source -> ...corners... -> listener
##     "path_length": float,
##     "direct_distance": float,
##     "bend_angle_rad": float,            # sum of turn angles along path
##     "virtual_source_pos": Vector3,      # last visible corner/doorway from listener
##   }
func trace_path(
	space_state: PhysicsDirectSpaceState3D,
	source_pos: Vector3,
	listener_pos: Vector3,
	collision_mask: int,
	max_dist: float,
	exclude: Array[RID] = []
) -> Dictionary:
	var direct_dist: float = source_pos.distance_to(listener_pos)
	var limit_dist: float = minf(max_dist, max_path_distance)
	if direct_dist > limit_dist or direct_dist < 0.05:
		return _empty_result(source_pos, direct_dist)

	if _can_use_voxel_backend():
		return _trace_voxel_path(space_state, source_pos, listener_pos, collision_mask, limit_dist, exclude)

	return _trace_physics_fallback(space_state, source_pos, listener_pos, collision_mask, limit_dist, exclude)


func _can_use_voxel_backend() -> bool:
	return (
		_grid_map != null
		and is_instance_valid(_grid_map)
		and _grid_map is GridMap
		and _grid_map.has_method("get_block_item")
	)


func _trace_voxel_path(
	space_state: PhysicsDirectSpaceState3D,
	source_pos: Vector3,
	listener_pos: Vector3,
	collision_mask: int,
	limit_dist: float,
	exclude: Array[RID]
) -> Dictionary:
	var gm: GridMap = _grid_map as GridMap
	var direct_dist: float = source_pos.distance_to(listener_pos)

	var start_cell: Vector3i = _find_nearest_air_cell(gm, gm.local_to_map(gm.to_local(source_pos)))
	var goal_cell: Vector3i = _find_nearest_air_cell(gm, gm.local_to_map(gm.to_local(listener_pos)))
	if start_cell == Vector3i(2147483647, 0, 0) or goal_cell == Vector3i(2147483647, 0, 0):
		return _empty_result(source_pos, direct_dist)

	# Check cache keyed by (start_cell, goal_cell, _world_version).
	var cache_key: Array = [start_cell, goal_cell, _world_version]
	if _cache.has(cache_key):
		var cached: Dictionary = _cache[cache_key]
		if not (cached["found"] as bool):
			return _empty_result(source_pos, direct_dist)
		return _finalize_world_path(
			cached["raw_points"] as PackedVector3Array,
			source_pos,
			listener_pos,
			space_state,
			collision_mask,
			exclude
		)

	var cell_size_avg: float = (gm.cell_size.x + gm.cell_size.y + gm.cell_size.z) / 3.0
	var max_cells_dist: float = limit_dist / maxf(cell_size_avg, 0.25)

	var voxel_cells: Array[Vector3i] = _astar_air_voxels(gm, start_cell, goal_cell, max_cells_dist)
	if voxel_cells.is_empty():
		_store_cache(cache_key, {"found": false})
		return _empty_result(source_pos, direct_dist)

	# Convert voxel centers to world positions.
	var raw_points := PackedVector3Array()
	raw_points.resize(voxel_cells.size())
	for i in range(voxel_cells.size()):
		raw_points[i] = gm.to_global(gm.map_to_local(voxel_cells[i]))

	# Simplify via voxel/physics string-pulling before caching so repeated lookups are tiny.
	var simplified: PackedVector3Array = _simplify_path(raw_points, space_state, collision_mask, exclude)
	_store_cache(cache_key, {"found": true, "raw_points": simplified})

	return _finalize_world_path(simplified, source_pos, listener_pos, space_state, collision_mask, exclude)


func _astar_air_voxels(
	gm: GridMap,
	start: Vector3i,
	goal: Vector3i,
	max_cost: float
) -> Array[Vector3i]:
	if start == goal:
		return [start]

	# Binary min-heap of [f_score, Vector3i]
	var open_heap: Array = []
	var came_from: Dictionary = {}
	var g_score: Dictionary = {start: 0.0}
	var closed: Dictionary = {}

	_heap_push(open_heap, _heuristic(start, goal), start)

	var expansions: int = 0
	while not open_heap.is_empty() and expansions < max_expansions:
		var current: Vector3i = _heap_pop(open_heap)
		if closed.has(current):
			continue
		closed[current] = true
		expansions += 1

		if current == goal:
			return _reconstruct_cells(came_from, current)

		var cur_g: float = float(g_score[current])
		for offset in NEIGHBORS_6:
			var nxt: Vector3i = current + offset
			if closed.has(nxt):
				continue
			if not _is_air_cell(gm, nxt):
				continue
			var tentative_g: float = cur_g + 1.0
			if tentative_g > max_cost:
				continue
			var prev_g: float = float(g_score.get(nxt, INF))
			if tentative_g < prev_g:
				came_from[nxt] = current
				g_score[nxt] = tentative_g
				var f: float = tentative_g + _heuristic(nxt, goal) * 1.08
				_heap_push(open_heap, f, nxt)

	return []


func _is_air_cell(gm: GridMap, cell: Vector3i) -> bool:
	var item: int = int(gm.call("get_block_item", cell))
	if item == GridMap.INVALID_CELL_ITEM:
		return true
	if gm.has_method("is_nav_marker_item") and bool(gm.call("is_nav_marker_item", item)):
		return true
	return false


func _find_nearest_air_cell(gm: GridMap, cell: Vector3i) -> Vector3i:
	if _is_air_cell(gm, cell):
		return cell
	for offset in NEIGHBORS_6:
		var cand: Vector3i = cell + offset
		if _is_air_cell(gm, cand):
			return cand
	return Vector3i(2147483647, 0, 0)


func _reconstruct_cells(came_from: Dictionary, current: Vector3i) -> Array[Vector3i]:
	var rev: Array[Vector3i] = [current]
	var c: Vector3i = current
	while came_from.has(c):
		c = came_from[c]
		rev.append(c)
	rev.reverse()
	return rev


func _simplify_path(
	raw: PackedVector3Array,
	space_state: PhysicsDirectSpaceState3D,
	collision_mask: int,
	exclude: Array[RID]
) -> PackedVector3Array:
	if raw.size() <= 2 or space_state == null:
		return raw

	var out := PackedVector3Array()
	out.append(raw[0])
	var anchor_idx: int = 0
	var n: int = raw.size()

	while anchor_idx < n - 1:
		var furthest: int = anchor_idx + 1
		# Greedy forward visibility check (bounded step stride for speed).
		for test_idx in range(n - 1, anchor_idx + 1, -1):
			if _has_los(space_state, raw[anchor_idx], raw[test_idx], collision_mask, exclude):
				furthest = test_idx
				break
		out.append(raw[furthest])
		anchor_idx = furthest

	return out


func _finalize_world_path(
	waypoints: PackedVector3Array,
	source_pos: Vector3,
	listener_pos: Vector3,
	space_state: PhysicsDirectSpaceState3D,
	collision_mask: int,
	exclude: Array[RID]
) -> Dictionary:
	var direct_dist: float = source_pos.distance_to(listener_pos)
	var pts := PackedVector3Array()
	pts.append(source_pos)
	for i in range(waypoints.size()):
		var p: Vector3 = waypoints[i]
		if p.distance_squared_to(pts[pts.size() - 1]) > 0.04:
			pts.append(p)
	if listener_pos.distance_squared_to(pts[pts.size() - 1]) > 0.04:
		pts.append(listener_pos)

	var total_len: float = 0.0
	var total_bend: float = 0.0
	var prev_dir := Vector3.ZERO
	for i in range(1, pts.size()):
		var seg: Vector3 = pts[i] - pts[i - 1]
		var seg_len: float = seg.length()
		if seg_len < 0.001:
			continue
		total_len += seg_len
		var dir: Vector3 = seg / seg_len
		if prev_dir != Vector3.ZERO:
			total_bend += prev_dir.angle_to(dir)
		prev_dir = dir

	# Virtual source position = the earliest point along the path (closest to
	# source) that still has clear line-of-sight to the listener — i.e., the
	# doorway or corner the sound emerges from!
	var virtual_pos: Vector3 = pts[pts.size() - 2] if pts.size() >= 2 else source_pos
	if space_state != null and pts.size() >= 3:
		for i in range(pts.size() - 2, 0, -1):
			if _has_los(space_state, pts[i], listener_pos, collision_mask, exclude):
				virtual_pos = pts[i]
			else:
				break

	return {
		"found": true,
		"points": pts,
		"path_length": total_len,
		"direct_distance": direct_dist,
		"bend_angle_rad": total_bend,
		"virtual_source_pos": virtual_pos,
	}


## Standalone physics-only fallback when no NavGridMap is present.
## Probes perpendicular corner offsets around the midpoint / obstacle normal to
## find the shortest unobstructed 2-segment path.
func _trace_physics_fallback(
	space_state: PhysicsDirectSpaceState3D,
	source_pos: Vector3,
	listener_pos: Vector3,
	collision_mask: int,
	limit_dist: float,
	exclude: Array[RID]
) -> Dictionary:
	var direct_dist: float = source_pos.distance_to(listener_pos)
	if space_state == null:
		return _empty_result(source_pos, direct_dist)

	var to_listener: Vector3 = listener_pos - source_pos
	var dir: Vector3 = to_listener.normalized()
	var right: Vector3 = dir.cross(Vector3.UP)
	if right.length_squared() < 0.001:
		right = Vector3.RIGHT
	else:
		right = right.normalized()
	var up: Vector3 = right.cross(dir).normalized()

	var mid: Vector3 = (source_pos + listener_pos) * 0.5
	var probe_dirs: Array[Vector3] = [right, -right, up, -up, (right + up).normalized(), (-right + up).normalized()]
	var probe_radii: Array[float] = [1.8, 3.6, 6.0]

	var best_corner: Vector3 = Vector3.ZERO
	var best_len: float = INF

	for radius in probe_radii:
		for pdir in probe_dirs:
			var candidate: Vector3 = mid + pdir * radius
			var seg_len: float = source_pos.distance_to(candidate) + candidate.distance_to(listener_pos)
			if seg_len >= best_len or seg_len > limit_dist:
				continue
			if _has_los(space_state, source_pos, candidate, collision_mask, exclude) and _has_los(space_state, candidate, listener_pos, collision_mask, exclude):
				best_len = seg_len
				best_corner = candidate
		if best_len < INF:
			break

	if best_len == INF:
		return _empty_result(source_pos, direct_dist)

	var pts := PackedVector3Array([source_pos, best_corner, listener_pos])
	var d1: Vector3 = (best_corner - source_pos).normalized()
	var d2: Vector3 = (listener_pos - best_corner).normalized()
	return {
		"found": true,
		"points": pts,
		"path_length": best_len,
		"direct_distance": direct_dist,
		"bend_angle_rad": d1.angle_to(d2),
		"virtual_source_pos": best_corner,
	}


func _has_los(
	space_state: PhysicsDirectSpaceState3D,
	from_pos: Vector3,
	to_pos: Vector3,
	collision_mask: int,
	exclude: Array[RID]
) -> bool:
	var query := PhysicsRayQueryParameters3D.create(from_pos, to_pos, collision_mask, exclude)
	query.hit_from_inside = false
	var hit: Dictionary = space_state.intersect_ray(query)
	return hit.is_empty()


func _store_cache(key: Array, value: Dictionary) -> void:
	if not _cache.has(key):
		_cache_order.append(key)
		if _cache_order.size() > max_cache_entries:
			var oldest: Variant = _cache_order.pop_front()
			_cache.erase(oldest)
	_cache[key] = value


static func _heuristic(a: Vector3i, b: Vector3i) -> float:
	return float(absi(a.x - b.x) + absi(a.y - b.y) + absi(a.z - b.z))


static func _empty_result(source_pos: Vector3, direct_dist: float) -> Dictionary:
	return {
		"found": false,
		"points": PackedVector3Array(),
		"path_length": direct_dist,
		"direct_distance": direct_dist,
		"bend_angle_rad": 0.0,
		"virtual_source_pos": source_pos,
	}


static func _heap_push(heap: Array, priority: float, item: Vector3i) -> void:
	heap.append([priority, item])
	var idx: int = heap.size() - 1
	while idx > 0:
		var parent: int = (idx - 1) >> 1
		if float(heap[idx][0]) < float(heap[parent][0]):
			var tmp: Variant = heap[idx]
			heap[idx] = heap[parent]
			heap[parent] = tmp
			idx = parent
		else:
			break


static func _heap_pop(heap: Array) -> Vector3i:
	var top: Vector3i = heap[0][1]
	var last: Variant = heap.pop_back()
	if not heap.is_empty():
		heap[0] = last
		var n: int = heap.size()
		var idx: int = 0
		while true:
			var left: int = (idx << 1) + 1
			var right: int = left + 1
			var smallest: int = idx
			if left < n and float(heap[left][0]) < float(heap[smallest][0]):
				smallest = left
			if right < n and float(heap[right][0]) < float(heap[smallest][0]):
				smallest = right
			if smallest != idx:
				var tmp: Variant = heap[idx]
				heap[idx] = heap[smallest]
				heap[smallest] = tmp
				idx = smallest
			else:
				break
	return top

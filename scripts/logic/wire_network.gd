extends Node

## Central manager for 16x16-texel Painted Wires (floor/wall/ceiling/corners)
## and Hanging Wires (Verlet rope splines on planes).
##
## - Stores painted wires sparsely per (cell: Vector3i, face: int) as a 256-byte
##   bitmask (16x16 texels per 1m block face).
## - Rebuilds chunk meshes with 2D greedy micro-quad merging (1 draw call/chunk).
## - Solves connected binary on/off nets across 3D inner/outer corners and
##   hanging-wire bridges, pushing power changes through LogicNetwork.

const HANGING_WIRE_SCRIPT := preload("res://scripts/logic/hanging_wire.gd")
const PAINTED_WIRE_SHADER := preload("res://shaders/painted_wire.gdshader")

const TEXELS_PER_BLOCK: int = 16
const FACE_TEXEL_COUNT: int = 256
const CHUNK_SIZE: int = 16
const SURFACE_LIFT: float = 0.004
const DEVICE_SCAN_INTERVAL: float = 0.5

const COLOR_OFF := Color(0.42, 0.08, 0.06, 0.0)
const COLOR_ON := Color(1.0, 0.25, 0.12, 1.0)

## Orthonormal right-handed basis per face (0..5: +X, -X, +Y, -Y, +Z, -Z).
## Note: u x v == n for all 6 faces.
const FACE_NORMALS: Array[Vector3i] = [
	Vector3i(1, 0, 0),
	Vector3i(-1, 0, 0),
	Vector3i(0, 1, 0),
	Vector3i(0, -1, 0),
	Vector3i(0, 0, 1),
	Vector3i(0, 0, -1),
]
const FACE_U_AXES: Array[Vector3i] = [
	Vector3i(0, 0, -1),
	Vector3i(0, 0, 1),
	Vector3i(1, 0, 0),
	Vector3i(1, 0, 0),
	Vector3i(1, 0, 0),
	Vector3i(-1, 0, 0),
]
const FACE_V_AXES: Array[Vector3i] = [
	Vector3i(0, 1, 0),
	Vector3i(0, 1, 0),
	Vector3i(0, 0, -1),
	Vector3i(0, 0, 1),
	Vector3i(0, 1, 0),
	Vector3i(0, 1, 0),
]
const CARDINAL_2D: Array[Vector2i] = [
	Vector2i(1, 0),
	Vector2i(-1, 0),
	Vector2i(0, 1),
	Vector2i(0, -1),
]

## Sparse painted faces: [cell: Vector3i, face: int] -> PackedByteArray(256)
var _faces: Dictionary = {}
## Chunk index: Vector2i -> Dictionary{[cell, face] -> true}
var _chunk_faces: Dictionary = {}
## Chunk MeshInstance3D cache: Vector2i -> MeshInstance3D
var _chunk_meshes: Dictionary = {}
var _dirty_chunks: Dictionary = {}
## Per-SubLevel painted wire surfaces:
## int(sublevel.get_instance_id()) -> {"sublevel": SubLevel, "faces": Dictionary, "mesh_instance": MeshInstance3D, "dirty": bool}
var _sublevel_surfaces: Dictionary = {}
## [int(sub_id), cell: Vector3i, face: int, u: int, v: int] -> int(net_id)
var _sublevel_texel_to_net: Dictionary = {}

## Hanging wires (conductive) and normal physical rope constraints in the active world.
var _hanging_wires: Array = []
var _ropes: Array = []
var _next_hanging_id: int = 1

## Circuit net caches.
var _texel_to_net: Dictionary = {} # [cell, face, u, v] -> int
var _net_powered: PackedByteArray = PackedByteArray()
var _net_receivers: Dictionary = {} # net_id -> Array[{"comp": Node, "input": int}]
var _net_sources: Dictionary = {}   # net_id -> Array[Node]
var _net_hanging: Dictionary = {}   # net_id -> Array[HangingWire]
var _outlet_records: Array = []     # Array[{"placeable": Node3D, "port": Node, "host_cell": Vector3i}]
var _coupled_receivers: Dictionary = {} # [int(instance_id), int(input_idx)] -> {"comp": Node, "input": int}
var _connected_sources: Dictionary = {} # int(instance_id) -> Node
var _last_receiver_sent: Dictionary = {} # [int(instance_id), int(input_idx)] -> bool

var _topology_dirty: bool = false
var _power_dirty: bool = false
var _device_scan_timer: float = 0.0
var _last_placeable_count: int = -1

var _visual_root: Node3D = null
var _wire_material: ShaderMaterial = null
var _preview_mesh_instance: MeshInstance3D = null
var _preview_mesh: ImmediateMesh = null
var _status_layer: CanvasLayer = null
var _status_label: Label = null

var _grid: GridMap = null
var _connected_grid: GridMap = null


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_ensure_visual_root()


func _process(delta: float) -> void:
	_ensure_grid()

	# Periodically check if new placeables (switches/bulbs/alarms) were placed or removed.
	_device_scan_timer += delta
	if _device_scan_timer >= DEVICE_SCAN_INTERVAL:
		_device_scan_timer = 0.0
		if not _faces.is_empty() or not _hanging_wires.is_empty() or not _sublevel_surfaces.is_empty():
			var placeable_count: int = get_tree().get_nodes_in_group("placeables").size()
			if placeable_count != _last_placeable_count:
				_last_placeable_count = placeable_count
				_topology_dirty = true

	if _topology_dirty:
		_topology_dirty = false
		_rebuild_nets()
		_power_dirty = true

	if _power_dirty:
		_power_dirty = false
		_evaluate_power()

	if not _dirty_chunks.is_empty():
		var chunks: Array = _dirty_chunks.keys()
		_dirty_chunks.clear()
		for chunk: Vector2i in chunks:
			_rebuild_chunk_mesh(chunk)

	if not _sublevel_surfaces.is_empty():
		_rebuild_dirty_sublevel_meshes()


func _physics_process(delta: float) -> void:
	for hw in _hanging_wires:
		if is_instance_valid(hw):
			hw.step_physics(delta)
	for rope in _ropes:
		if is_instance_valid(rope):
			rope.step_physics(delta)


# ==============================================================================
# GRID LIFECYCLE
# ==============================================================================

func bind_grid_map(grid: GridMap) -> void:
	if _connected_grid == grid:
		return
	_unbind_grid_map()
	_grid = grid
	_connected_grid = grid
	clear_all()
	if _connected_grid == null or not is_instance_valid(_connected_grid):
		return
	if _connected_grid.has_signal("blocks_placed") and not _connected_grid.is_connected("blocks_placed", _on_blocks_placed):
		_connected_grid.connect("blocks_placed", _on_blocks_placed)
	if _connected_grid.has_signal("blocks_removed") and not _connected_grid.is_connected("blocks_removed", _on_blocks_removed):
		_connected_grid.connect("blocks_removed", _on_blocks_removed)
	if _connected_grid.has_signal("structure_collapsed") and not _connected_grid.is_connected("structure_collapsed", _on_structure_collapsed):
		_connected_grid.connect("structure_collapsed", _on_structure_collapsed)


func _ensure_grid() -> void:
	var tree: SceneTree = get_tree()
	if tree == null:
		return
	var found: Node = tree.get_first_node_in_group("grid_map")
	if found is GridMap:
		var gm: GridMap = found as GridMap
		if gm != _connected_grid:
			bind_grid_map(gm)
	elif _connected_grid != null and not is_instance_valid(_connected_grid):
		_unbind_grid_map()
		_grid = null
		clear_all()


func _unbind_grid_map() -> void:
	if _connected_grid == null or not is_instance_valid(_connected_grid):
		_connected_grid = null
		return
	if _connected_grid.has_signal("blocks_placed") and _connected_grid.is_connected("blocks_placed", _on_blocks_placed):
		_connected_grid.disconnect("blocks_placed", _on_blocks_placed)
	if _connected_grid.has_signal("blocks_removed") and _connected_grid.is_connected("blocks_removed", _on_blocks_removed):
		_connected_grid.disconnect("blocks_removed", _on_blocks_removed)
	if _connected_grid.has_signal("structure_collapsed") and _connected_grid.is_connected("structure_collapsed", _on_structure_collapsed):
		_connected_grid.disconnect("structure_collapsed", _on_structure_collapsed)
	_connected_grid = null


func _on_blocks_placed(cells: Array[Vector3i], _item: int) -> void:
	if _faces.is_empty():
		return
	# Strip painted wires on adjacent neighbor faces that are now covered by these blocks.
	for cell: Vector3i in cells:
		for face_idx in range(6):
			var adj_cell: Vector3i = cell + FACE_NORMALS[face_idx]
			var opp_face: int = face_idx ^ 1
			var fkey: Array = [adj_cell, opp_face]
			if _faces.has(fkey):
				_remove_face_internal(adj_cell, opp_face)


func _on_blocks_removed(cells: Array[Vector3i]) -> void:
	if _faces.is_empty() and _hanging_wires.is_empty() and _ropes.is_empty():
		return
	for cell: Vector3i in cells:
		_strip_cell_wires(cell)


func _on_structure_collapsed(cells: Array[Vector3i], _style: int) -> void:
	if _faces.is_empty() and _hanging_wires.is_empty() and _ropes.is_empty():
		return
	for cell in cells:
		_strip_cell_wires(cell)


func _strip_cell_wires(cell: Vector3i) -> void:
	if _faces.is_empty() and _hanging_wires.is_empty() and _ropes.is_empty():
		return
	var changed: bool = false
	if not _faces.is_empty():
		for face_idx in range(6):
			if _remove_face_internal(cell, face_idx):
				changed = true

	for i in range(_hanging_wires.size() - 1, -1, -1):
		var hw = _hanging_wires[i]
		if not is_instance_valid(hw):
			_hanging_wires.remove_at(i)
			changed = true
			continue
		if (hw.has_cell_a and hw.cell_a == cell) or (hw.has_cell_b and hw.cell_b == cell):
			hw.queue_free()
			_hanging_wires.remove_at(i)
			changed = true

	for i in range(_ropes.size() - 1, -1, -1):
		var rp = _ropes[i]
		if not is_instance_valid(rp):
			_ropes.remove_at(i)
			continue
		if (rp.has_cell_a and rp.cell_a == cell) or (rp.has_cell_b and rp.cell_b == cell):
			rp.queue_free()
			_ropes.remove_at(i)

	if changed:
		_topology_dirty = true


# ==============================================================================
# RAYCAST & TEXEL PROJECTION
# ==============================================================================

func raycast_surface(actor: Node, origin: Vector3, direction: Vector3, max_dist: float = 24.0) -> Dictionary:
	_ensure_grid()
	if _grid == null or not is_instance_valid(_grid):
		return {"valid": false}
	var world: World3D = _grid.get_world_3d()
	if world == null:
		return {"valid": false}

	var dir_n: Vector3 = direction.normalized()
	var end: Vector3 = origin + dir_n * max_dist
	var query := PhysicsRayQueryParameters3D.create(origin, end)
	query.collide_with_bodies = true
	query.collide_with_areas = false
	query.collision_mask = 1 | SubLevel.SUBLEVEL_LAYER
	if actor is CollisionObject3D:
		query.exclude = [(actor as CollisionObject3D).get_rid()]

	var hit: Dictionary = world.direct_space_state.intersect_ray(query)
	if hit.is_empty():
		return {"valid": false}

	var hit_pos: Vector3 = hit["position"]
	var hit_normal: Vector3 = (hit["normal"] as Vector3).normalized()
	var collider: Object = hit.get("collider")
	var sublevel := VoxelCellHost.find_sublevel(collider as Node) if collider is Node else null

	if sublevel != null:
		var host := VoxelCellHost.new(sublevel)
		var local_normal: Vector3 = host.world_to_local_dir(hit_normal).normalized()
		var sub_face: int = _normal_to_face(local_normal)
		if sub_face < 0:
			return {"valid": false}
		var sub_cell: Vector3i = host.hit_cell(hit_pos, hit_normal)
		if not host.has_cell(sub_cell):
			return {"valid": false}
		var sub_cs: Vector3 = host.cell_size()
		var sub_rel_local: Vector3 = sublevel.to_local(hit_pos) - host.cell_center_local(sub_cell)
		var sub_uv := _uv_from_rel(sub_rel_local, sub_cs, sub_face)
		return {
			"valid": true,
			"sublevel": sublevel,
			"cell": sub_cell,
			"face": sub_face,
			"u": sub_uv.x,
			"v": sub_uv.y,
			"hit_pos": hit_pos,
			"world_pos": texel_to_world_on_sublevel(sublevel, sub_cell, sub_face, sub_uv.x, sub_uv.y),
			"normal": hit_normal,
		}

	var face: int = _normal_to_face(hit_normal)
	if face < 0:
		return {"valid": false}

	# Nudge slightly inside the block so boundary hits resolve to the hit block.
	var inside_world: Vector3 = hit_pos - hit_normal * 0.05
	var cell: Vector3i = _grid.local_to_map(_grid.to_local(inside_world))
	if not _is_solid_cell(cell):
		return {"valid": false}

	var center_local: Vector3 = _grid.map_to_local(cell)
	var rel_local: Vector3 = _grid.to_local(hit_pos) - center_local
	var cs: Vector3 = _grid.cell_size
	var uv := _uv_from_rel(rel_local, cs, face)

	return {
		"valid": true,
		"sublevel": null,
		"cell": cell,
		"face": face,
		"u": uv.x,
		"v": uv.y,
		"hit_pos": hit_pos,
		"world_pos": texel_to_world(cell, face, uv.x, uv.y),
		"normal": hit_normal,
	}


func _uv_from_rel(rel_local: Vector3, cs: Vector3, face: int) -> Vector2i:
	var u_vec := Vector3(FACE_U_AXES[face])
	var v_vec := Vector3(FACE_V_AXES[face])
	var u_size: float = maxf(absf(u_vec.dot(cs)), 0.001)
	var v_size: float = maxf(absf(v_vec.dot(cs)), 0.001)
	var u_norm: float = clampf(rel_local.dot(u_vec) / u_size + 0.5, 0.0, 0.9999)
	var v_norm: float = clampf(rel_local.dot(v_vec) / v_size + 0.5, 0.0, 0.9999)
	return Vector2i(
		clampi(int(floor(u_norm * float(TEXELS_PER_BLOCK))), 0, TEXELS_PER_BLOCK - 1),
		clampi(int(floor(v_norm * float(TEXELS_PER_BLOCK))), 0, TEXELS_PER_BLOCK - 1)
	)


func texel_to_world_on_sublevel(
	sublevel: SubLevel,
	cell: Vector3i,
	face: int,
	u: int,
	v: int
) -> Vector3:
	if sublevel == null or not is_instance_valid(sublevel):
		return Vector3.ZERO
	var cs: Vector3 = sublevel.block_size
	var center_local: Vector3 = sublevel.cell_center_local(cell)
	return sublevel.to_global(_texel_local_pos(center_local, cs, face, u, v, SURFACE_LIFT))


func _texel_local_pos(
	center_local: Vector3,
	cs: Vector3,
	face: int,
	u: int,
	v: int,
	lift: float
) -> Vector3:
	var n_vec := Vector3(FACE_NORMALS[face])
	var u_vec := Vector3(FACE_U_AXES[face])
	var v_vec := Vector3(FACE_V_AXES[face])
	var n_half: float = absf(n_vec.dot(cs)) * 0.5
	var u_size: float = absf(u_vec.dot(cs))
	var v_size: float = absf(v_vec.dot(cs))
	var u_off: float = ((float(u) + 0.5) / float(TEXELS_PER_BLOCK) - 0.5) * u_size
	var v_off: float = ((float(v) + 0.5) / float(TEXELS_PER_BLOCK) - 0.5) * v_size
	return center_local + n_vec * (n_half + lift) + u_vec * u_off + v_vec * v_off


func texel_to_world(cell: Vector3i, face: int, u: int, v: int) -> Vector3:
	if _grid == null or not is_instance_valid(_grid):
		return Vector3(cell) + Vector3(0.5, 0.5, 0.5)
	var cs: Vector3 = _grid.cell_size
	var center_local: Vector3 = _grid.map_to_local(cell)
	var n_vec := Vector3(FACE_NORMALS[face])
	var u_vec := Vector3(FACE_U_AXES[face])
	var v_vec := Vector3(FACE_V_AXES[face])

	var n_half: float = absf(n_vec.dot(cs)) * 0.5
	var u_size: float = absf(u_vec.dot(cs))
	var v_size: float = absf(v_vec.dot(cs))

	var u_off: float = ((float(u) + 0.5) / float(TEXELS_PER_BLOCK) - 0.5) * u_size
	var v_off: float = ((float(v) + 0.5) / float(TEXELS_PER_BLOCK) - 0.5) * v_size
	var local_pos: Vector3 = center_local + n_vec * (n_half + SURFACE_LIFT) + u_vec * u_off + v_vec * v_off
	return _grid.to_global(local_pos)


# ==============================================================================
# PAINTED WIRE MUTATION API
# ==============================================================================

func paint_texel(cell: Vector3i, face: int, u: int, v: int, radius: int = 0) -> bool:
	if face < 0 or face > 5:
		return false
	if _grid != null and is_instance_valid(_grid) and not _is_solid_cell(cell):
		return false

	var changed: bool = false
	for dv in range(-radius, radius + 1):
		for du in range(-radius, radius + 1):
			var nu: int = u + du
			var nv: int = v + dv
			if nu < 0 or nu >= TEXELS_PER_BLOCK or nv < 0 or nv >= TEXELS_PER_BLOCK:
				continue
			if _set_texel_raw(cell, face, nu, nv, 1):
				changed = true

	if changed:
		_mark_chunk_dirty(_cell_to_chunk(cell))
		_topology_dirty = true
	return changed


func paint_texels_batch(texels: Array, radius: int = 0) -> bool:
	var any_changed: bool = false
	var dirty_chunks: Dictionary = {}
	for tkey in texels:
		if not (tkey is Array) or (tkey as Array).size() < 4:
			continue
		var cell: Vector3i = tkey[0]
		var face: int = int(tkey[1])
		var u: int = int(tkey[2])
		var v: int = int(tkey[3])
		if face < 0 or face > 5:
			continue
		if _grid != null and is_instance_valid(_grid) and not _is_solid_cell(cell):
			continue
		for dv in range(-radius, radius + 1):
			for du in range(-radius, radius + 1):
				var nu: int = u + du
				var nv: int = v + dv
				if nu < 0 or nu >= TEXELS_PER_BLOCK or nv < 0 or nv >= TEXELS_PER_BLOCK:
					continue
				if _set_texel_raw(cell, face, nu, nv, 1):
					any_changed = true
					dirty_chunks[_cell_to_chunk(cell)] = true

	if any_changed:
		for c: Vector2i in dirty_chunks:
			_mark_chunk_dirty(c)
		_topology_dirty = true
	return any_changed


func paint_line_on_face(cell: Vector3i, face: int, u0: int, v0: int, u1: int, v1: int, radius: int = 0) -> bool:
	var dx: int = absi(u1 - u0)
	var dy: int = -absi(v1 - v0)
	var sx: int = 1 if u0 < u1 else -1
	var sy: int = 1 if v0 < v1 else -1
	var err: int = dx + dy
	var x: int = u0
	var y: int = v0
	var any_changed: bool = false

	while true:
		if paint_texel(cell, face, x, y, radius):
			any_changed = true
		if x == u1 and y == v1:
			break
		var e2: int = 2 * err
		if e2 >= dy:
			err += dy
			x += sx
		if e2 <= dx:
			err += dx
			y += sy

	return any_changed


func erase_texel(cell: Vector3i, face: int, u: int, v: int, radius: int = 0) -> bool:
	if face < 0 or face > 5:
		return false
	var fkey: Array = [cell, face]
	if not _faces.has(fkey):
		return false

	var changed: bool = false
	for dv in range(-radius, radius + 1):
		for du in range(-radius, radius + 1):
			var nu: int = u + du
			var nv: int = v + dv
			if nu < 0 or nu >= TEXELS_PER_BLOCK or nv < 0 or nv >= TEXELS_PER_BLOCK:
				continue
			if _set_texel_raw(cell, face, nu, nv, 0):
				changed = true

	if changed:
		_mark_chunk_dirty(_cell_to_chunk(cell))
		_topology_dirty = true
	return changed


func has_wire_texel(cell: Vector3i, face: int, u: int, v: int) -> bool:
	if face < 0 or face > 5 or u < 0 or u >= TEXELS_PER_BLOCK or v < 0 or v >= TEXELS_PER_BLOCK:
		return false
	var grid_bytes: Variant = _faces.get([cell, face])
	if grid_bytes == null:
		return false
	return (grid_bytes as PackedByteArray)[v * TEXELS_PER_BLOCK + u] != 0


func is_texel_powered(cell: Vector3i, face: int, u: int, v: int) -> bool:
	var net_id: int = int(_texel_to_net.get([cell, face, u, v], -1))
	if net_id < 0 or net_id >= _net_powered.size():
		return false
	return _net_powered[net_id] != 0


func _get_or_create_sublevel_surface(sublevel: SubLevel) -> Dictionary:
	var sid: int = sublevel.get_instance_id()
	if not _sublevel_surfaces.has(sid):
		_sublevel_surfaces[sid] = {
			"sublevel": sublevel,
			"faces": {},
			"mesh_instance": null,
			"dirty": false,
		}
	return _sublevel_surfaces[sid]


func paint_sublevel_texel(
	sublevel: SubLevel,
	cell: Vector3i,
	face: int,
	u: int,
	v: int,
	radius: int = 0
) -> bool:
	if sublevel == null or not is_instance_valid(sublevel) or face < 0 or face > 5:
		return false
	if not sublevel.has_block(cell):
		return false
	var surf: Dictionary = _get_or_create_sublevel_surface(sublevel)
	var faces_map: Dictionary = surf["faces"]
	var changed: bool = false
	for dv in range(-radius, radius + 1):
		for du in range(-radius, radius + 1):
			var nu: int = u + du
			var nv: int = v + dv
			if nu < 0 or nu >= TEXELS_PER_BLOCK or nv < 0 or nv >= TEXELS_PER_BLOCK:
				continue
			if _set_texel_in_map(faces_map, cell, face, nu, nv, 1):
				changed = true
	if changed:
		surf["dirty"] = true
		_topology_dirty = true
	return changed


func paint_sublevel_line_on_face(
	sublevel: SubLevel,
	cell: Vector3i,
	face: int,
	u0: int,
	v0: int,
	u1: int,
	v1: int,
	radius: int = 0
) -> bool:
	if sublevel == null or not is_instance_valid(sublevel) or face < 0 or face > 5:
		return false
	if not sublevel.has_block(cell):
		return false
	var steps: int = maxi(absi(u1 - u0), absi(v1 - v0))
	if steps == 0:
		return paint_sublevel_texel(sublevel, cell, face, u0, v0, radius)
	var surf: Dictionary = _get_or_create_sublevel_surface(sublevel)
	var faces_map: Dictionary = surf["faces"]
	var changed: bool = false
	for i in range(steps + 1):
		var t: float = float(i) / float(steps)
		var cu: int = int(round(lerpf(float(u0), float(u1), t)))
		var cv: int = int(round(lerpf(float(v0), float(v1), t)))
		for dv in range(-radius, radius + 1):
			for du in range(-radius, radius + 1):
				var nu: int = cu + du
				var nv: int = cv + dv
				if nu < 0 or nu >= TEXELS_PER_BLOCK or nv < 0 or nv >= TEXELS_PER_BLOCK:
					continue
				if _set_texel_in_map(faces_map, cell, face, nu, nv, 1):
					changed = true
	if changed:
		surf["dirty"] = true
		_topology_dirty = true
	return changed


func erase_sublevel_texel(
	sublevel: SubLevel,
	cell: Vector3i,
	face: int,
	u: int,
	v: int,
	radius: int = 0
) -> bool:
	if sublevel == null or not is_instance_valid(sublevel) or face < 0 or face > 5:
		return false
	var sid: int = sublevel.get_instance_id()
	if not _sublevel_surfaces.has(sid):
		return false
	var surf: Dictionary = _sublevel_surfaces[sid]
	var faces_map: Dictionary = surf["faces"]
	var changed: bool = false
	for dv in range(-radius, radius + 1):
		for du in range(-radius, radius + 1):
			var nu: int = u + du
			var nv: int = v + dv
			if nu < 0 or nu >= TEXELS_PER_BLOCK or nv < 0 or nv >= TEXELS_PER_BLOCK:
				continue
			if _set_texel_in_map(faces_map, cell, face, nu, nv, 0):
				changed = true
	if changed:
		surf["dirty"] = true
		_topology_dirty = true
	return changed


func has_sublevel_wire_texel(
	sublevel: SubLevel,
	cell: Vector3i,
	face: int,
	u: int,
	v: int
) -> bool:
	if sublevel == null or not is_instance_valid(sublevel):
		return false
	var sid: int = sublevel.get_instance_id()
	if not _sublevel_surfaces.has(sid):
		return false
	return _has_texel_in_map((_sublevel_surfaces[sid] as Dictionary)["faces"], cell, face, u, v)


func is_sublevel_texel_powered(
	sublevel: SubLevel,
	cell: Vector3i,
	face: int,
	u: int,
	v: int
) -> bool:
	if sublevel == null or not is_instance_valid(sublevel):
		return false
	var key: Array = [sublevel.get_instance_id(), cell, face, u, v]
	if not _sublevel_texel_to_net.has(key):
		return false
	var nid: int = int(_sublevel_texel_to_net[key])
	return nid >= 0 and nid < _net_powered.size() and _net_powered[nid] != 0


func _has_texel_in_map(faces_map: Dictionary, cell: Vector3i, face: int, u: int, v: int) -> bool:
	if u < 0 or u >= TEXELS_PER_BLOCK or v < 0 or v >= TEXELS_PER_BLOCK or face < 0 or face > 5:
		return false
	var fkey: Array = [cell, face]
	if not faces_map.has(fkey):
		return false
	var bytes: PackedByteArray = faces_map[fkey]
	return bytes[v * TEXELS_PER_BLOCK + u] != 0


func _set_texel_in_map(faces_map: Dictionary, cell: Vector3i, face: int, u: int, v: int, val: int) -> bool:
	var fkey: Array = [cell, face]
	var bytes: PackedByteArray
	if faces_map.has(fkey):
		bytes = faces_map[fkey]
	else:
		if val == 0:
			return false
		bytes = PackedByteArray()
		bytes.resize(FACE_TEXEL_COUNT)
		bytes.fill(0)
		faces_map[fkey] = bytes

	var idx: int = v * TEXELS_PER_BLOCK + u
	if int(bytes[idx]) == val:
		return false
	bytes[idx] = val

	if val == 0:
		var any_set := false
		for b in bytes:
			if b != 0:
				any_set = true
				break
		if not any_set:
			faces_map.erase(fkey)
	return true


func _set_texel_raw(cell: Vector3i, face: int, u: int, v: int, val: int) -> bool:
	var fkey: Array = [cell, face]
	var bytes: PackedByteArray
	if _faces.has(fkey):
		bytes = _faces[fkey]
	else:
		if val == 0:
			return false
		bytes = PackedByteArray()
		bytes.resize(FACE_TEXEL_COUNT)
		bytes.fill(0)
		_faces[fkey] = bytes
		var chunk: Vector2i = _cell_to_chunk(cell)
		if not _chunk_faces.has(chunk):
			_chunk_faces[chunk] = {}
		(_chunk_faces[chunk] as Dictionary)[fkey] = true

	var idx: int = v * TEXELS_PER_BLOCK + u
	if int(bytes[idx]) == val:
		return false
	bytes[idx] = val

	if val == 0:
		var any_left: bool = false
		for b in bytes:
			if b != 0:
				any_left = true
				break
		if not any_left:
			_faces.erase(fkey)
			var chunk: Vector2i = _cell_to_chunk(cell)
			if _chunk_faces.has(chunk):
				(_chunk_faces[chunk] as Dictionary).erase(fkey)
				if (_chunk_faces[chunk] as Dictionary).is_empty():
					_chunk_faces.erase(chunk)
	return true


func _remove_face_internal(cell: Vector3i, face: int) -> bool:
	var fkey: Array = [cell, face]
	if not _faces.has(fkey):
		return false
	_faces.erase(fkey)
	var chunk: Vector2i = _cell_to_chunk(cell)
	if _chunk_faces.has(chunk):
		(_chunk_faces[chunk] as Dictionary).erase(fkey)
		if (_chunk_faces[chunk] as Dictionary).is_empty():
			_chunk_faces.erase(chunk)
	_mark_chunk_dirty(chunk)
	return true


# ==============================================================================
# HANGING WIRE API
# ==============================================================================

func add_hanging_wire(
	a: Vector3,
	b: Vector3,
	slack: float = 1.12,
	meta_a: Dictionary = {},
	meta_b: Dictionary = {},
	body_a: RigidBody3D = null,
	local_a: Vector3 = Vector3.ZERO,
	body_b: RigidBody3D = null,
	local_b: Vector3 = Vector3.ZERO
) -> Node:
	_ensure_visual_root()
	var hw := HANGING_WIRE_SCRIPT.new()
	hw.wire_id = _next_hanging_id
	_next_hanging_id += 1
	hw.name = "HangingWire_%d" % hw.wire_id
	hw.is_conductive = true
	hw.enable_boid_perch = true
	hw.set_anchors_metadata(meta_a, meta_b)
	hw.set_body_attachments(body_a, local_a, body_b, local_b)
	_visual_root.add_child(hw)
	hw.setup(a, b, slack, 12)
	_hanging_wires.append(hw)
	_topology_dirty = true
	return hw


func add_rope_constraint(
	a: Vector3,
	b: Vector3,
	slack: float = 1.08,
	meta_a: Dictionary = {},
	meta_b: Dictionary = {},
	body_a: RigidBody3D = null,
	local_a: Vector3 = Vector3.ZERO,
	body_b: RigidBody3D = null,
	local_b: Vector3 = Vector3.ZERO
) -> Node:
	_ensure_visual_root()
	var rp := HANGING_WIRE_SCRIPT.new()
	rp.wire_id = _next_hanging_id
	_next_hanging_id += 1
	rp.name = "RopeConstraint_%d" % rp.wire_id
	rp.is_conductive = false
	rp.enable_boid_perch = false
	rp.set_anchors_metadata(meta_a, meta_b)
	rp.set_body_attachments(body_a, local_a, body_b, local_b)
	_visual_root.add_child(rp)
	rp.setup(a, b, slack, 12)
	_ropes.append(rp)
	return rp


func remove_nearest_hanging_wire(origin: Vector3, direction: Vector3, max_dist: float = 0.7) -> bool:
	var best_idx: int = -1
	var best_is_rope: bool = false
	var best_dist: float = max_dist
	for i in range(_hanging_wires.size()):
		var hw = _hanging_wires[i]
		if not is_instance_valid(hw):
			continue
		var d: float = hw.distance_to_ray(origin, direction)
		if d < best_dist:
			best_dist = d
			best_idx = i
			best_is_rope = false

	for i in range(_ropes.size()):
		var rp = _ropes[i]
		if not is_instance_valid(rp):
			continue
		var d: float = rp.distance_to_ray(origin, direction)
		if d < best_dist:
			best_dist = d
			best_idx = i
			best_is_rope = true

	if best_idx < 0:
		return false
	if best_is_rope:
		var r_target = _ropes[best_idx]
		_ropes.remove_at(best_idx)
		if is_instance_valid(r_target):
			r_target.queue_free()
		return true
	var target = _hanging_wires[best_idx]
	_hanging_wires.remove_at(best_idx)
	if is_instance_valid(target):
		target.queue_free()
	_topology_dirty = true
	return true


## Returns -1 if no hanging wire is near the ray, 0 if unpowered, 1 if powered.
func get_hanging_wire_power_near(origin: Vector3, direction: Vector3, max_dist: float = 0.75) -> int:
	var best_hw = null
	var best_dist: float = max_dist
	for hw in _hanging_wires:
		if not is_instance_valid(hw):
			continue
		var d: float = hw.distance_to_ray(origin, direction)
		if d < best_dist:
			best_dist = d
			best_hw = hw
	if best_hw == null:
		return -1
	return 1 if bool(best_hw.powered) else 0


func get_hanging_wires() -> Array:
	return _hanging_wires


# ==============================================================================
# 3D CORNER-WRAPPING ADJACENCY & NET SOLVER
# ==============================================================================

## Returns connected wire neighbor keys [cell, face, u, v] for a painted texel,
## wrapping seamlessly across inner 90-degree corners (floor -> wall),
## flat block seams, and outer 90-degree corners (around ledges/pillars).
func get_wire_neighbors(cell: Vector3i, face: int, u: int, v: int) -> Array:
	return _get_surface_neighbors(cell, face, u, v, true)


func _get_surface_neighbors(cell: Vector3i, face: int, u: int, v: int, require_wire: bool) -> Array:
	var result: Array = []
	var n_i: Vector3i = FACE_NORMALS[face]
	var u_i: Vector3i = FACE_U_AXES[face]
	var v_i: Vector3i = FACE_V_AXES[face]

	var n_f := Vector3(n_i)
	var u_f := Vector3(u_i)
	var v_f := Vector3(v_i)

	var p_unit: Vector3 = (
		Vector3(cell)
		+ n_f * 0.5
		+ u_f * ((float(u) + 0.5) / float(TEXELS_PER_BLOCK) - 0.5)
		+ v_f * ((float(v) + 0.5) / float(TEXELS_PER_BLOCK) - 0.5)
	)
	var step_texel: float = 1.0 / float(TEXELS_PER_BLOCK)

	for step in CARDINAL_2D:
		var nu: int = u + step.x
		var nv: int = v + step.y
		if nu >= 0 and nu < TEXELS_PER_BLOCK and nv >= 0 and nv < TEXELS_PER_BLOCK:
			if not require_wire or has_wire_texel(cell, face, nu, nv):
				result.append([cell, face, nu, nv])
			continue

		var step_i: Vector3i = u_i * step.x + v_i * step.y
		var step_f := Vector3(step_i)

		# 1. Inner 90-degree corner (floor -> wall, wall -> ceiling)
		var inner_cell: Vector3i = cell + n_i + step_i
		if _is_solid_cell(inner_cell):
			var inner_face: int = _normal_to_face(-step_f)
			var rel_inner: Vector3 = p_unit + n_f * (0.5 * step_texel) - Vector3(inner_cell)
			var uv_inner: Vector2i = _project_rel_to_uv(rel_inner, inner_face)
			if not require_wire or has_wire_texel(inner_cell, inner_face, uv_inner.x, uv_inner.y):
				result.append([inner_cell, inner_face, uv_inner.x, uv_inner.y])
			continue

		# 2. Flat continuation onto adjacent block's same face
		var flat_cell: Vector3i = cell + step_i
		if _is_solid_cell(flat_cell) and not _is_solid_cell(flat_cell + n_i):
			var rel_flat: Vector3 = p_unit + step_f * step_texel - Vector3(flat_cell)
			var uv_flat: Vector2i = _project_rel_to_uv(rel_flat, face)
			if not require_wire or has_wire_texel(flat_cell, face, uv_flat.x, uv_flat.y):
				result.append([flat_cell, face, uv_flat.x, uv_flat.y])
			continue

		# 3. Outer 90-degree corner around the edge of the same block
		if not _is_solid_cell(flat_cell):
			var outer_face: int = _normal_to_face(step_f)
			var rel_outer: Vector3 = p_unit - n_f * (0.5 * step_texel) - Vector3(cell)
			var uv_outer: Vector2i = _project_rel_to_uv(rel_outer, outer_face)
			if not require_wire or has_wire_texel(cell, outer_face, uv_outer.x, uv_outer.y):
				result.append([cell, outer_face, uv_outer.x, uv_outer.y])

	return result


## Finds a shortest 3D surface texel path between two block-face texels,
## wrapping around inner/outer corners across floors, walls, and ceilings.
func trace_surface_path(
	start_cell: Vector3i,
	start_face: int,
	start_u: int,
	start_v: int,
	end_cell: Vector3i,
	end_face: int,
	end_u: int,
	end_v: int,
	max_expansions: int = 3500
) -> Array:
	var start_key: Array = [start_cell, start_face, start_u, start_v]
	var goal_key: Array = [end_cell, end_face, end_u, end_v]
	if start_key == goal_key:
		return [start_key]

	# Fast-path for same cell & face: crisp L-shaped Manhattan route.
	if start_cell == end_cell and start_face == end_face:
		var pts: Array = []
		var cu: int = start_u
		var cv: int = start_v
		pts.append([start_cell, start_face, cu, cv])
		while cu != end_u:
			cu += 1 if end_u > cu else -1
			pts.append([start_cell, start_face, cu, cv])
		while cv != end_v:
			cv += 1 if end_v > cv else -1
			pts.append([start_cell, start_face, cu, cv])
		return pts

	var goal_world: Vector3 = texel_to_world(end_cell, end_face, end_u, end_v)
	var texel_scale: float = float(TEXELS_PER_BLOCK)

	var heap: Array = [] # [f_score, key, prev_dir]
	var came_from: Dictionary = {}
	var g_score: Dictionary = {start_key: 0.0}
	var closed: Dictionary = {}

	var h0: float = texel_to_world(start_cell, start_face, start_u, start_v).distance_to(goal_world) * texel_scale
	_path_heap_push(heap, h0 * 1.15, start_key, Vector3.ZERO)

	var expansions: int = 0
	while not heap.is_empty() and expansions < max_expansions:
		var top: Array = _path_heap_pop(heap)
		var cur: Array = top[1]
		var prev_dir: Vector3 = top[2]
		if closed.has(cur):
			continue
		closed[cur] = true
		expansions += 1

		if cur == goal_key:
			var rev: Array = [cur]
			var c: Array = cur
			while came_from.has(c):
				c = came_from[c]
				rev.append(c)
			rev.reverse()
			return rev

		var cur_g: float = float(g_score[cur])
		var cur_w: Vector3 = texel_to_world(cur[0], int(cur[1]), int(cur[2]), int(cur[3]))
		var neighbors: Array = _get_surface_neighbors(cur[0], int(cur[1]), int(cur[2]), int(cur[3]), false)
		for nb: Array in neighbors:
			if closed.has(nb):
				continue
			var nb_w: Vector3 = texel_to_world(nb[0], int(nb[1]), int(nb[2]), int(nb[3]))
			var step_dir: Vector3 = (nb_w - cur_w).normalized()
			var turn_penalty: float = 0.08 if (prev_dir != Vector3.ZERO and prev_dir.dot(step_dir) < 0.9) else 0.0
			var tentative_g: float = cur_g + 1.0 + turn_penalty
			if tentative_g < float(g_score.get(nb, INF)):
				came_from[nb] = cur
				g_score[nb] = tentative_g
				var h: float = nb_w.distance_to(goal_world) * texel_scale
				_path_heap_push(heap, tentative_g + h * 1.15, nb, step_dir)

	return []


static func _path_heap_push(heap: Array, priority: float, key: Array, dir: Vector3) -> void:
	heap.append([priority, key, dir])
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


static func _path_heap_pop(heap: Array) -> Array:
	var top: Array = heap[0]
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


func force_rebuild_and_evaluate() -> void:
	_topology_dirty = false
	_power_dirty = false
	_rebuild_nets()
	_evaluate_power()


func _rebuild_nets() -> void:
	var old_texel_to_net: Dictionary = _texel_to_net.duplicate()
	var old_net_powered: PackedByteArray = _net_powered.duplicate()

	_texel_to_net.clear()
	_net_receivers.clear()
	_net_sources.clear()
	_net_hanging.clear()
	_net_powered.clear()
	_outlet_records.clear()

	# Gather all painted texel keys and index painted texels per block cell (for outlets).
	var all_texels: Array = []
	var texels_in_cell: Dictionary = {} # Vector3i -> Array[texel_key]
	for fkey: Array in _faces:
		var cell: Vector3i = fkey[0]
		var face: int = int(fkey[1])
		var bytes: PackedByteArray = _faces[fkey]
		for idx in range(FACE_TEXEL_COUNT):
			if bytes[idx] != 0:
				@warning_ignore("integer_division")
				var v: int = idx / TEXELS_PER_BLOCK
				var u: int = idx % TEXELS_PER_BLOCK
				var tkey: Array = [cell, face, u, v]
				all_texels.append(tkey)
				if not texels_in_cell.has(cell):
					texels_in_cell[cell] = []
				(texels_in_cell[cell] as Array).append(tkey)

	# Build bridge adjacency across painted texels (from hanging wires AND through-block outlets).
	var bridge_adj: Dictionary = {} # texel_key -> Array[texel_key]
	_collect_outlets()

	# Bridge all 6 faces of any block hosting a THROUGH_BLOCK outlet.
	var outlet_cells: Dictionary = {} # Vector3i -> Array[outlet_record]
	for orec: Dictionary in _outlet_records:
		var hcell: Vector3i = orec["host_cell"]
		if not outlet_cells.has(hcell):
			outlet_cells[hcell] = []
		(outlet_cells[hcell] as Array).append(orec)
		if texels_in_cell.has(hcell):
			var ctexels: Array = texels_in_cell[hcell]
			if ctexels.size() >= 2:
				var rep: Array = ctexels[0]
				for k in range(1, ctexels.size()):
					_add_bridge_edge(bridge_adj, rep, ctexels[k])

	var hw_texels_a: Array = []
	var hw_texels_b: Array = []
	var hw_outlet_cells: Array = [] # per valid_hw -> Array[Vector3i]
	var valid_hws: Array = []

	for hw in _hanging_wires:
		if not is_instance_valid(hw):
			continue
		valid_hws.append(hw)
		var ta: Array = _find_texels_near_endpoint(hw.anchor_a, hw.has_cell_a, hw.cell_a, hw.face_a, hw.u_a, hw.v_a)
		var tb: Array = _find_texels_near_endpoint(hw.anchor_b, hw.has_cell_b, hw.cell_b, hw.face_b, hw.u_b, hw.v_b)

		# If an endpoint touches a THROUGH_BLOCK outlet (or its host cell), bridge into that block's texels.
		var touched_cells: Array[Vector3i] = []
		for hcell: Vector3i in outlet_cells:
			var matches_a: bool = hw.has_cell_a and hw.cell_a == hcell
			var matches_b: bool = hw.has_cell_b and hw.cell_b == hcell
			if not matches_a or not matches_b:
				for orec: Dictionary in outlet_cells[hcell]:
					var ppos: Vector3 = (orec["port"] as Node3D).global_position
					if ppos.distance_squared_to(hw.anchor_a) <= 0.2025: # 0.45^2
						matches_a = true
					if ppos.distance_squared_to(hw.anchor_b) <= 0.2025:
						matches_b = true
			if matches_a or matches_b:
				touched_cells.append(hcell)
				if texels_in_cell.has(hcell):
					var ctexels: Array = texels_in_cell[hcell]
					if matches_a and not ctexels.is_empty():
						ta.append(ctexels[0])
					if matches_b and not ctexels.is_empty():
						tb.append(ctexels[0])

		hw_texels_a.append(ta)
		hw_texels_b.append(tb)
		hw_outlet_cells.append(touched_cells)

		if not ta.is_empty() and not tb.is_empty():
			var rep_a: Array = ta[0]
			var rep_b: Array = tb[0]
			_add_bridge_edge(bridge_adj, rep_a, rep_b)
			for t in ta:
				_add_bridge_edge(bridge_adj, rep_a, t)
			for t in tb:
				_add_bridge_edge(bridge_adj, rep_b, t)

	# BFS over painted texels to assign net IDs.
	var next_net: int = 0
	for start_key: Array in all_texels:
		if _texel_to_net.has(start_key):
			continue
		var net_id: int = next_net
		next_net += 1
		var queue: Array = [start_key]
		_texel_to_net[start_key] = net_id

		var head: int = 0
		while head < queue.size():
			var cur: Array = queue[head]
			head += 1

			var neighbors: Array = get_wire_neighbors(cur[0], int(cur[1]), int(cur[2]), int(cur[3]))
			for nb: Array in neighbors:
				if not _texel_to_net.has(nb):
					_texel_to_net[nb] = net_id
					queue.append(nb)

			if bridge_adj.has(cur):
				for b_nb: Array in bridge_adj[cur]:
					if not _texel_to_net.has(b_nb):
						_texel_to_net[b_nb] = net_id
						queue.append(b_nb)

	# Assign hanging wires to existing nets, or create/merge standalone cable nets.
	var standalone_hws: Array = []
	var standalone_hw_cells: Array = []
	for hi in range(valid_hws.size()):
		var hw = valid_hws[hi]
		var ta: Array = hw_texels_a[hi]
		var tb: Array = hw_texels_b[hi]
		var assigned_net: int = -1
		if not ta.is_empty() and _texel_to_net.has(ta[0]):
			assigned_net = int(_texel_to_net[ta[0]])
		elif not tb.is_empty() and _texel_to_net.has(tb[0]):
			assigned_net = int(_texel_to_net[tb[0]])

		if assigned_net >= 0:
			if not _net_hanging.has(assigned_net):
				_net_hanging[assigned_net] = []
			(_net_hanging[assigned_net] as Array).append(hw)
		else:
			standalone_hws.append(hw)
			standalone_hw_cells.append(hw_outlet_cells[hi])

	# Group standalone hanging wires whose endpoints meet within 0.4 m OR share a through-block outlet cell.
	var hw_visited: Dictionary = {}
	for i in range(standalone_hws.size()):
		if hw_visited.has(i):
			continue
		var net_id: int = next_net
		next_net += 1
		_net_hanging[net_id] = []
		var q: Array[int] = [i]
		hw_visited[i] = true
		while not q.is_empty():
			var idx: int = q.pop_front()
			var h = standalone_hws[idx]
			var cells_i: Array = standalone_hw_cells[idx]
			(_net_hanging[net_id] as Array).append(h)
			for j in range(standalone_hws.size()):
				if hw_visited.has(j):
					continue
				var h2 = standalone_hws[j]
				var shares_outlet: bool = false
				for hc: Vector3i in cells_i:
					if (standalone_hw_cells[j] as Array).has(hc):
						shares_outlet = true
						break
				if shares_outlet or _hanging_endpoints_touch(h, h2, 0.4):
					hw_visited[j] = true
					q.append(j)

	next_net = _rebuild_sublevel_nets(next_net)

	_net_powered.resize(next_net)
	_net_powered.fill(0)

	# Bind LogicComponents from placeables to touching nets.
	_bind_logic_devices(next_net, texels_in_cell)

	# Mark any chunks whose texel net power visibility might change.
	for tkey: Array in _texel_to_net:
		var old_n: int = int(old_texel_to_net.get(tkey, -1))
		var was_on: bool = old_n >= 0 and old_n < old_net_powered.size() and old_net_powered[old_n] != 0
		if was_on:
			_mark_chunk_dirty(_cell_to_chunk(tkey[0]))


func _rebuild_sublevel_nets(next_net: int) -> int:
	_sublevel_texel_to_net.clear()
	for sid_val: Variant in _sublevel_surfaces.keys():
		var sid: int = int(sid_val)
		var surf: Dictionary = _sublevel_surfaces[sid]
		var sublevel: Variant = surf.get("sublevel")
		if sublevel == null or not is_instance_valid(sublevel):
			_sublevel_surfaces.erase(sid)
			continue
		var sub := sublevel as SubLevel
		var faces_map: Dictionary = surf["faces"]
		var all_sub_texels: Array = []
		for fkey: Array in faces_map:
			var cell: Vector3i = fkey[0]
			var face: int = int(fkey[1])
			var bytes: PackedByteArray = faces_map[fkey]
			for idx in range(FACE_TEXEL_COUNT):
				if bytes[idx] != 0:
					@warning_ignore("integer_division")
					var v: int = idx / TEXELS_PER_BLOCK
					var u: int = idx % TEXELS_PER_BLOCK
					all_sub_texels.append([cell, face, u, v])

		for start_local: Array in all_sub_texels:
			var full_start: Array = [sid, start_local[0], start_local[1], start_local[2], start_local[3]]
			if _sublevel_texel_to_net.has(full_start):
				continue
			var net_id: int = next_net
			next_net += 1
			var queue: Array = [start_local]
			_sublevel_texel_to_net[full_start] = net_id
			while not queue.is_empty():
				var cur: Array = queue.pop_front()
				var neighbors := _get_sublevel_surface_neighbors(
					sub,
					faces_map,
					cur[0],
					int(cur[1]),
					int(cur[2]),
					int(cur[3])
				)
				for nb: Array in neighbors:
					var full_nb: Array = [sid, nb[0], nb[1], nb[2], nb[3]]
					if not _sublevel_texel_to_net.has(full_nb):
						_sublevel_texel_to_net[full_nb] = net_id
						queue.append(nb)
	return next_net


func _get_sublevel_surface_neighbors(
	sublevel: SubLevel,
	faces_map: Dictionary,
	cell: Vector3i,
	face: int,
	u: int,
	v: int
) -> Array:
	var result: Array = []
	var n_i: Vector3i = FACE_NORMALS[face]
	var u_i: Vector3i = FACE_U_AXES[face]
	var v_i: Vector3i = FACE_V_AXES[face]
	var n_f := Vector3(n_i)
	var p_unit: Vector3 = (
		Vector3(cell)
		+ n_f * 0.5
		+ Vector3(u_i) * ((float(u) + 0.5) / float(TEXELS_PER_BLOCK) - 0.5)
		+ Vector3(v_i) * ((float(v) + 0.5) / float(TEXELS_PER_BLOCK) - 0.5)
	)
	var step_texel: float = 1.0 / float(TEXELS_PER_BLOCK)

	for step in CARDINAL_2D:
		var nu: int = u + step.x
		var nv: int = v + step.y
		if nu >= 0 and nu < TEXELS_PER_BLOCK and nv >= 0 and nv < TEXELS_PER_BLOCK:
			if _has_texel_in_map(faces_map, cell, face, nu, nv):
				result.append([cell, face, nu, nv])
			continue

		var step_i: Vector3i = u_i * step.x + v_i * step.y
		var step_f := Vector3(step_i)

		var inner_cell: Vector3i = cell + n_i + step_i
		if sublevel.has_block(inner_cell):
			var inner_face: int = _normal_to_face(-step_f)
			var rel_inner: Vector3 = p_unit + n_f * (0.5 * step_texel) - Vector3(inner_cell)
			var uv_inner: Vector2i = _project_rel_to_uv(rel_inner, inner_face)
			if _has_texel_in_map(faces_map, inner_cell, inner_face, uv_inner.x, uv_inner.y):
				result.append([inner_cell, inner_face, uv_inner.x, uv_inner.y])
			continue

		var flat_cell: Vector3i = cell + step_i
		if sublevel.has_block(flat_cell) and not sublevel.has_block(flat_cell + n_i):
			var rel_flat: Vector3 = p_unit + step_f * step_texel - Vector3(flat_cell)
			var uv_flat: Vector2i = _project_rel_to_uv(rel_flat, face)
			if _has_texel_in_map(faces_map, flat_cell, face, uv_flat.x, uv_flat.y):
				result.append([flat_cell, face, uv_flat.x, uv_flat.y])
			continue

		if not sublevel.has_block(flat_cell):
			var outer_face: int = _normal_to_face(step_f)
			var rel_outer: Vector3 = p_unit - n_f * (0.5 * step_texel) - Vector3(cell)
			var uv_outer: Vector2i = _project_rel_to_uv(rel_outer, outer_face)
			if _has_texel_in_map(faces_map, cell, outer_face, uv_outer.x, uv_outer.y):
				result.append([cell, outer_face, uv_outer.x, uv_outer.y])

	return result


func _collect_outlets() -> void:
	var tree: SceneTree = get_tree()
	if tree == null:
		return
	for node in tree.get_nodes_in_group("placeables"):
		if not is_instance_valid(node) or not (node is Node3D):
			continue
		for port in _find_wire_ports(node):
			if int(port.get("role")) == 2: # THROUGH_BLOCK
				var host_cell: Vector3i = _resolve_outlet_host_cell(port)
				_outlet_records.append({
					"placeable": node,
					"port": port,
					"host_cell": host_cell,
				})


func _resolve_outlet_host_cell(port: Node3D) -> Vector3i:
	if _grid == null or not is_instance_valid(_grid):
		return Vector3i.ZERO
	var back_pos: Vector3 = port.global_position - port.global_transform.basis.y.normalized() * 0.18
	var cell: Vector3i = _grid.local_to_map(_grid.to_local(back_pos))
	if _is_solid_cell(cell):
		return cell
	var at_pos: Vector3i = _grid.local_to_map(_grid.to_local(port.global_position))
	if _is_solid_cell(at_pos):
		return at_pos
	var best_cell: Vector3i = cell
	var best_d2: float = INF
	for face_idx in range(6):
		var cand: Vector3i = at_pos + FACE_NORMALS[face_idx]
		if _is_solid_cell(cand):
			var cworld: Vector3 = _grid.to_global(_grid.map_to_local(cand))
			var d2: float = cworld.distance_squared_to(port.global_position)
			if d2 < best_d2:
				best_d2 = d2
				best_cell = cand
	return best_cell


func _find_wire_ports(root: Node) -> Array[Node3D]:
	var out: Array[Node3D] = []
	for child in root.find_children("*", "", true, false):
		if child is Node3D and child.has_method("resolve_target_component") and "role" in child:
			out.append(child as Node3D)
	return out


func _bind_logic_devices(net_count: int, texels_in_cell: Dictionary = {}) -> void:
	var tree: SceneTree = get_tree()
	if tree == null or net_count == 0:
		_clear_all_device_couplings()
		return

	# Build spatial lookup of texel world positions per cell & adjacent cells.
	var cell_to_nets: Dictionary = {} # Vector3i -> Dictionary{net_id -> Array[Vector3]}
	for tkey: Array in _texel_to_net:
		var cell: Vector3i = tkey[0]
		var face: int = int(tkey[1])
		var u: int = int(tkey[2])
		var v: int = int(tkey[3])
		var net_id: int = int(_texel_to_net[tkey])
		var wpos: Vector3 = texel_to_world(cell, face, u, v)

		# Register in both the painted block's cell and the air cell in front of the face.
		for target_cell: Vector3i in [cell, cell + FACE_NORMALS[face]]:
			if not cell_to_nets.has(target_cell):
				cell_to_nets[target_cell] = {}
			var net_dict: Dictionary = cell_to_nets[target_cell]
			if not net_dict.has(net_id):
				net_dict[net_id] = []
			(net_dict[net_id] as Array).append(wpos)

	if _grid != null and is_instance_valid(_grid):
		for stkey: Array in _sublevel_texel_to_net:
			var sid: int = int(stkey[0])
			var surf: Dictionary = _sublevel_surfaces.get(sid, {})
			var sub := surf.get("sublevel") as SubLevel
			if sub == null or not is_instance_valid(sub):
				continue
			var wpos: Vector3 = texel_to_world_on_sublevel(
				sub,
				stkey[1],
				int(stkey[2]),
				int(stkey[3]),
				int(stkey[4])
			)
			var net_id: int = int(_sublevel_texel_to_net[stkey])
			var target_cell: Vector3i = _grid.local_to_map(_grid.to_local(wpos))
			if not cell_to_nets.has(target_cell):
				cell_to_nets[target_cell] = {}
			var net_dict: Dictionary = cell_to_nets[target_cell]
			if not net_dict.has(net_id):
				net_dict[net_id] = []
			(net_dict[net_id] as Array).append(wpos)

	var placeables: Array = tree.get_nodes_in_group("placeables")
	_last_placeable_count = placeables.size()

	var new_coupled_receivers: Dictionary = {}
	var new_connected_sources: Dictionary = {}

	for node in placeables:
		if not is_instance_valid(node) or not (node is Node3D):
			continue

		var ports: Array[Node3D] = _find_wire_ports(node)
		var io_ports: Array[Node3D] = []
		var has_through_port: bool = false
		for p in ports:
			var r: int = int(p.get("role"))
			if r == 2:
				has_through_port = true
			else:
				io_ports.append(p)

		if not io_ports.is_empty():
			# Multi-port device (Switch, Logic Gate, Speaker, Evac Monitor, Security Camera)
			for p in io_ports:
				var comp: Node = p.call("resolve_target_component")
				if comp == null or not is_instance_valid(comp):
					continue
				var rad: float = float(p.get("coupling_radius"))
				var port_touching_nets: Array[int] = _find_nets_touching_world_pos(
					p.global_position,
					cell_to_nets,
					rad,
					maxf(rad + 0.14, 0.38)
				)
				if port_touching_nets.is_empty():
					continue

				var p_role: int = int(p.get("role"))
				if p_role == 0: # INPUT
					var input_idx: int = int(p.get("input_index"))
					var rkey: Array = [comp.get_instance_id(), input_idx]
					new_coupled_receivers[rkey] = {"comp": comp, "input": input_idx}
					for nid in port_touching_nets:
						if not _net_receivers.has(nid):
							_net_receivers[nid] = []
						(_net_receivers[nid] as Array).append({"comp": comp, "input": input_idx})
				elif p_role == 1 and bool(comp.get("output_enabled")): # OUTPUT
					var cid: int = comp.get_instance_id()
					new_connected_sources[cid] = comp
					if not _connected_sources.has(cid):
						if not comp.is_connected("output_changed", _on_source_output_changed):
							comp.connect("output_changed", _on_source_output_changed)
					for nid in port_touching_nets:
						if not _net_sources.has(nid):
							_net_sources[nid] = []
						(_net_sources[nid] as Array).append(comp)
			continue

		# Legacy single-port or through-block devices
		var comps: Array[Node] = _find_logic_components(node)
		if comps.is_empty():
			continue

		var dev_pos: Vector3 = (node as Node3D).global_position
		var touching_nets: Array[int] = _find_nets_touching_world_pos(dev_pos, cell_to_nets)
		if has_through_port:
			for p in ports:
				if int(p.get("role")) == 2:
					var hcell: Vector3i = _resolve_outlet_host_cell(p)
					if texels_in_cell.has(hcell):
						for tkey: Array in texels_in_cell[hcell]:
							if _texel_to_net.has(tkey):
								var tid: int = int(_texel_to_net[tkey])
								if not touching_nets.has(tid):
									touching_nets.append(tid)
		if touching_nets.is_empty():
			continue

		for comp: Node in comps:
			var cid: int = comp.get_instance_id()
			if comp.has_method("set_powered"):
				var rkey: Array = [cid, 0]
				new_coupled_receivers[rkey] = {"comp": comp, "input": 0}
				for nid in touching_nets:
					if not _net_receivers.has(nid):
						_net_receivers[nid] = []
					(_net_receivers[nid] as Array).append({"comp": comp, "input": 0})
			elif bool(comp.get("output_enabled")):
				new_connected_sources[cid] = comp
				if not _connected_sources.has(cid):
					if not comp.is_connected("output_changed", _on_source_output_changed):
						comp.connect("output_changed", _on_source_output_changed)
				for nid in touching_nets:
					if not _net_sources.has(nid):
						_net_sources[nid] = []
					(_net_sources[nid] as Array).append(comp)

	# Disconnect sources that are no longer touching any wire.
	for old_cid: int in _connected_sources:
		if not new_connected_sources.has(old_cid):
			var old_src: Variant = _connected_sources[old_cid]
			if is_instance_valid(old_src) and old_src.is_connected("output_changed", _on_source_output_changed):
				old_src.disconnect("output_changed", _on_source_output_changed)
	_connected_sources = new_connected_sources

	# Turn off and clear receivers/inputs whose wire was removed.
	var ln: Node = get_node_or_null("/root/LogicNetwork")
	for old_rkey: Array in _coupled_receivers:
		if not new_coupled_receivers.has(old_rkey):
			var old_entry: Dictionary = _coupled_receivers[old_rkey]
			var old_comp: Variant = old_entry.get("comp")
			var old_in: int = int(old_entry.get("input", 0))
			if is_instance_valid(old_comp) and ln != null:
				ln.call("post_input", old_comp, old_in, false)
			_last_receiver_sent.erase(old_rkey)
	_coupled_receivers = new_coupled_receivers


func _clear_all_device_couplings() -> void:
	for cid: int in _connected_sources:
		var src: Variant = _connected_sources[cid]
		if is_instance_valid(src) and src.is_connected("output_changed", _on_source_output_changed):
			src.disconnect("output_changed", _on_source_output_changed)
	var ln: Node = get_node_or_null("/root/LogicNetwork")
	for rkey: Array in _coupled_receivers:
		var entry: Dictionary = _coupled_receivers[rkey]
		var comp: Variant = entry.get("comp")
		var in_idx: int = int(entry.get("input", 0))
		if is_instance_valid(comp) and ln != null:
			ln.call("post_input", comp, in_idx, false)
	_connected_sources.clear()
	_coupled_receivers.clear()
	_last_receiver_sent.clear()


func _find_nets_touching_world_pos(
	world_pos: Vector3,
	cell_to_nets: Dictionary,
	painted_radius: float = 0.95,
	hanging_radius: float = 0.85
) -> Array[int]:
	var found: Dictionary = {}
	var painted_r2: float = painted_radius * painted_radius
	var hanging_r2: float = hanging_radius * hanging_radius

	# 1. Check painted texels in nearby cells within painted_radius.
	if _grid != null and is_instance_valid(_grid):
		var base_cell: Vector3i = _grid.local_to_map(_grid.to_local(world_pos))
		for dy in range(-1, 2):
			for dz in range(-1, 2):
				for dx in range(-1, 2):
					var c: Vector3i = base_cell + Vector3i(dx, dy, dz)
					if not cell_to_nets.has(c):
						continue
					var net_dict: Dictionary = cell_to_nets[c]
					for nid: int in net_dict:
						if found.has(nid):
							continue
						for pt: Vector3 in net_dict[nid]:
							if pt.distance_squared_to(world_pos) <= painted_r2:
								found[nid] = true
								break

	# 2. Check hanging wire endpoints within hanging_radius.
	for nid: int in _net_hanging:
		if found.has(nid):
			continue
		for hw in _net_hanging[nid]:
			if not is_instance_valid(hw):
				continue
			if hw.anchor_a.distance_squared_to(world_pos) <= hanging_r2 or hw.anchor_b.distance_squared_to(world_pos) <= hanging_r2:
				found[nid] = true
				break

	var out: Array[int] = []
	for nid: int in found:
		out.append(nid)
	return out


func _find_logic_components(root: Node) -> Array[Node]:
	var out: Array[Node] = []
	for child in root.find_children("*", "", true, false):
		if child.has_method("receive_input") and child.has_method("get_output"):
			out.append(child)
	return out


func _on_source_output_changed(_value: bool) -> void:
	_power_dirty = true


func _evaluate_power() -> void:
	var net_count: int = _net_powered.size()
	var changed_nets: Dictionary = {}

	for nid in range(net_count):
		var on: bool = false
		if _net_sources.has(nid):
			for src in _net_sources[nid]:
				if is_instance_valid(src) and src.get_output():
					on = true
					break
		var new_byte: int = 1 if on else 0
		if int(_net_powered[nid]) != new_byte:
			_net_powered[nid] = new_byte
			changed_nets[nid] = true

		# Update hanging wire shaders on this net.
		if _net_hanging.has(nid):
			for hw in _net_hanging[nid]:
				if is_instance_valid(hw):
					hw.set_powered(on)

	# Push power state to receivers (OR across all nets touching each (comp, input_idx)).
	var receiver_state: Dictionary = {} # [instance_id, input_idx] -> [comp, input_idx, bool]
	for nid in range(net_count):
		if not _net_receivers.has(nid):
			continue
		var on: bool = _net_powered[nid] != 0
		for rec: Dictionary in _net_receivers[nid]:
			var comp: Variant = rec.get("comp")
			if not is_instance_valid(comp):
				continue
			var in_idx: int = int(rec.get("input", 0))
			var rkey: Array = [comp.get_instance_id(), in_idx]
			if not receiver_state.has(rkey):
				receiver_state[rkey] = [comp, in_idx, on]
			elif on:
				receiver_state[rkey][2] = true

	var ln: Node = get_node_or_null("/root/LogicNetwork")
	for rkey: Array in receiver_state:
		var entry: Array = receiver_state[rkey]
		var comp: Node = entry[0]
		var in_idx: int = int(entry[1])
		var desired: bool = bool(entry[2])
		if not _last_receiver_sent.has(rkey) or bool(_last_receiver_sent[rkey]) != desired:
			_last_receiver_sent[rkey] = desired
			if ln != null:
				ln.call("post_input", comp, in_idx, desired)

	# Update outlet indicator LEDs based on whether any net on their host block/port is live.
	for orec: Dictionary in _outlet_records:
		var placeable: Variant = orec.get("placeable")
		var port: Variant = orec.get("port")
		if not is_instance_valid(placeable) or not placeable.has_method("set_powered"):
			continue
		var hcell: Vector3i = orec["host_cell"]
		var outlet_on: bool = false
		for tkey: Array in _texel_to_net:
			if tkey[0] == hcell:
				var nid: int = int(_texel_to_net[tkey])
				if nid >= 0 and nid < _net_powered.size() and _net_powered[nid] != 0:
					outlet_on = true
					break
		if not outlet_on and is_instance_valid(port):
			var ppos: Vector3 = (port as Node3D).global_position
			for nid in range(net_count):
				if _net_powered[nid] == 0 or not _net_hanging.has(nid):
					continue
				for hw in _net_hanging[nid]:
					if is_instance_valid(hw) and (hw.anchor_a.distance_squared_to(ppos) <= 0.2025 or hw.anchor_b.distance_squared_to(ppos) <= 0.2025):
						outlet_on = true
						break
				if outlet_on:
					break
		placeable.call("set_powered", outlet_on)

	# Dirty chunks and sublevel surfaces containing texels whose net power changed.
	if not changed_nets.is_empty():
		for tkey: Array in _texel_to_net:
			var nid: int = int(_texel_to_net[tkey])
			if changed_nets.has(nid):
				_mark_chunk_dirty(_cell_to_chunk(tkey[0]))
		for stkey: Array in _sublevel_texel_to_net:
			var nid: int = int(_sublevel_texel_to_net[stkey])
			if changed_nets.has(nid):
				var sid: int = int(stkey[0])
				if _sublevel_surfaces.has(sid):
					(_sublevel_surfaces[sid] as Dictionary)["dirty"] = true


func _find_texels_near_endpoint(
	pos: Vector3,
	has_cell: bool,
	cell: Vector3i,
	face: int,
	u: int,
	v: int
) -> Array:
	var out: Array = []
	if has_cell and face >= 0 and face <= 5:
		for dv in range(-1, 2):
			for du in range(-1, 2):
				var nu: int = u + du
				var nv: int = v + dv
				if has_wire_texel(cell, face, nu, nv):
					out.append([cell, face, nu, nv])
		if not out.is_empty():
			return out

	if _grid != null and is_instance_valid(_grid):
		var c: Vector3i = _grid.local_to_map(_grid.to_local(pos))
		for dy in range(-1, 2):
			for dz in range(-1, 2):
				for dx in range(-1, 2):
					var probe: Vector3i = c + Vector3i(dx, dy, dz)
					for f in range(6):
						var fkey: Array = [probe, f]
						if not _faces.has(fkey):
							continue
						var bytes: PackedByteArray = _faces[fkey]
						for idx in range(FACE_TEXEL_COUNT):
							if bytes[idx] == 0:
								continue
							@warning_ignore("integer_division")
							var tv: int = idx / TEXELS_PER_BLOCK
							var tu: int = idx % TEXELS_PER_BLOCK
							if texel_to_world(probe, f, tu, tv).distance_squared_to(pos) <= 0.09: # 0.30 m
								out.append([probe, f, tu, tv])
	return out


func _add_bridge_edge(adj: Dictionary, a: Array, b: Array) -> void:
	if a == b:
		return
	if not adj.has(a):
		adj[a] = []
	if not (adj[a] as Array).has(b):
		(adj[a] as Array).append(b)
	if not adj.has(b):
		adj[b] = []
	if not (adj[b] as Array).has(a):
		(adj[b] as Array).append(a)


func _hanging_endpoints_touch(h1, h2, radius: float) -> bool:
	var r2: float = radius * radius
	return (
		h1.anchor_a.distance_squared_to(h2.anchor_a) <= r2
		or h1.anchor_a.distance_squared_to(h2.anchor_b) <= r2
		or h1.anchor_b.distance_squared_to(h2.anchor_a) <= r2
		or h1.anchor_b.distance_squared_to(h2.anchor_b) <= r2
	)


# ==============================================================================
# CHUNKED GREEDY MICRO-QUAD MESHER
# ==============================================================================

func get_chunk_mesh(chunk: Vector2i) -> Mesh:
	var mi: MeshInstance3D = _chunk_meshes.get(chunk)
	if mi != null and is_instance_valid(mi):
		return mi.mesh
	return null


func force_rebuild_dirty_meshes() -> void:
	var chunks: Array = _dirty_chunks.keys()
	_dirty_chunks.clear()
	for chunk: Vector2i in chunks:
		_rebuild_chunk_mesh(chunk)
	if not _sublevel_surfaces.is_empty():
		_rebuild_dirty_sublevel_meshes()


func _mark_chunk_dirty(chunk: Vector2i) -> void:
	_dirty_chunks[chunk] = true


func _rebuild_chunk_mesh(chunk: Vector2i) -> void:
	_ensure_visual_root()
	if not _chunk_faces.has(chunk) or (_chunk_faces[chunk] as Dictionary).is_empty():
		if _chunk_meshes.has(chunk):
			var old_mi: MeshInstance3D = _chunk_meshes[chunk]
			_chunk_meshes.erase(chunk)
			if is_instance_valid(old_mi):
				old_mi.queue_free()
		return

	var cs: Vector3 = _grid.cell_size if (_grid != null and is_instance_valid(_grid)) else Vector3.ONE
	var face_dict: Dictionary = _chunk_faces[chunk]
	var arr_mesh := _build_faces_mesh(
		face_dict.keys(),
		_faces,
		cs,
		func(cell: Vector3i) -> Vector3:
			if _grid != null and is_instance_valid(_grid):
				return _grid.to_global(_grid.map_to_local(cell))
			return Vector3(cell) + Vector3(0.5, 0.5, 0.5),
		Callable(self, "is_texel_powered")
	)

	if arr_mesh == null:
		if _chunk_meshes.has(chunk):
			var empty_mi: MeshInstance3D = _chunk_meshes[chunk]
			_chunk_meshes.erase(chunk)
			if is_instance_valid(empty_mi):
				empty_mi.queue_free()
		return

	var mi: MeshInstance3D = _chunk_meshes.get(chunk)
	if mi == null or not is_instance_valid(mi):
		mi = MeshInstance3D.new()
		mi.name = "WireChunk_%d_%d" % [chunk.x, chunk.y]
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.material_override = _wire_material
		_visual_root.add_child(mi)
		_chunk_meshes[chunk] = mi
	mi.mesh = arr_mesh


func _rebuild_dirty_sublevel_meshes() -> void:
	_ensure_visual_root()
	for sid_val: Variant in _sublevel_surfaces.keys():
		var sid: int = int(sid_val)
		var surf: Dictionary = _sublevel_surfaces[sid]
		var sub := surf.get("sublevel") as SubLevel
		if sub == null or not is_instance_valid(sub):
			_sublevel_surfaces.erase(sid)
			continue
		if not bool(surf.get("dirty", false)):
			continue
		surf["dirty"] = false

		var faces_map: Dictionary = surf["faces"]
		for fkey: Array in faces_map.keys():
			if not sub.has_block(fkey[0]):
				faces_map.erase(fkey)

		var existing_mi: Variant = surf.get("mesh_instance")
		if faces_map.is_empty():
			if existing_mi != null and is_instance_valid(existing_mi):
				(existing_mi as Node).queue_free()
			_sublevel_surfaces.erase(sid)
			continue

		var arr_mesh := _build_faces_mesh(
			faces_map.keys(),
			faces_map,
			sub.block_size,
			func(cell: Vector3i) -> Vector3:
				return sub.cell_center_local(cell),
			func(cell: Vector3i, face: int, u: int, v: int) -> bool:
				return is_sublevel_texel_powered(sub, cell, face, u, v)
		)
		if arr_mesh == null:
			if existing_mi != null and is_instance_valid(existing_mi):
				(existing_mi as Node).queue_free()
			surf["mesh_instance"] = null
			continue

		var mi: MeshInstance3D = existing_mi as MeshInstance3D
		if mi == null or not is_instance_valid(mi):
			mi = MeshInstance3D.new()
			mi.name = "SubLevelPaintedWires"
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			mi.material_override = _wire_material
			sub.add_child(mi)
			surf["mesh_instance"] = mi
		mi.mesh = arr_mesh


## Shared 2D greedy micro-quad mesher used by both world wire chunks and
## local SubLevel wire surfaces.
func _build_faces_mesh(
	face_keys: Array,
	faces_map: Dictionary,
	cs: Vector3,
	cell_center_fn: Callable,
	is_powered_fn: Callable
) -> ArrayMesh:
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	var indices := PackedInt32Array()

	var visited := PackedByteArray()
	visited.resize(FACE_TEXEL_COUNT)

	for fkey: Array in face_keys:
		var bytes: PackedByteArray = faces_map.get(fkey, PackedByteArray())
		if bytes.size() != FACE_TEXEL_COUNT:
			continue
		var cell: Vector3i = fkey[0]
		var face: int = int(fkey[1])

		var n_vec := Vector3(FACE_NORMALS[face])
		var u_vec := Vector3(FACE_U_AXES[face])
		var v_vec := Vector3(FACE_V_AXES[face])

		var n_half: float = absf(n_vec.dot(cs)) * 0.5
		var u_size: float = absf(u_vec.dot(cs))
		var v_size: float = absf(v_vec.dot(cs))
		var texel_u: float = u_size / float(TEXELS_PER_BLOCK)
		var texel_v: float = v_size / float(TEXELS_PER_BLOCK)

		var center_pos: Vector3 = cell_center_fn.call(cell)
		var face_origin: Vector3 = (
			center_pos
			+ n_vec * (n_half + SURFACE_LIFT)
			- u_vec * (0.5 * u_size)
			- v_vec * (0.5 * v_size)
		)

		visited.fill(0)
		for row in range(TEXELS_PER_BLOCK):
			var col: int = 0
			while col < TEXELS_PER_BLOCK:
				var idx: int = row * TEXELS_PER_BLOCK + col
				if visited[idx] != 0 or bytes[idx] == 0:
					col += 1
					continue

				var powered_val: bool = bool(is_powered_fn.call(cell, face, col, row))

				var w: int = 1
				while col + w < TEXELS_PER_BLOCK:
					var nidx: int = row * TEXELS_PER_BLOCK + (col + w)
					if visited[nidx] != 0 or bytes[nidx] == 0:
						break
					if bool(is_powered_fn.call(cell, face, col + w, row)) != powered_val:
						break
					w += 1

				var h: int = 1
				while row + h < TEXELS_PER_BLOCK:
					var row_ok: bool = true
					for k in range(w):
						var ridx: int = (row + h) * TEXELS_PER_BLOCK + (col + k)
						if visited[ridx] != 0 or bytes[ridx] == 0:
							row_ok = false
							break
						if bool(is_powered_fn.call(cell, face, col + k, row + h)) != powered_val:
							row_ok = false
							break
					if not row_ok:
						break
					h += 1

				for yy in range(h):
					for xx in range(w):
						visited[(row + yy) * TEXELS_PER_BLOCK + (col + xx)] = 1

				var p00: Vector3 = face_origin + u_vec * (float(col) * texel_u) + v_vec * (float(row) * texel_v)
				var p10: Vector3 = p00 + u_vec * (float(w) * texel_u)
				var p11: Vector3 = p10 + v_vec * (float(h) * texel_v)
				var p01: Vector3 = p00 + v_vec * (float(h) * texel_v)

				var base_v: int = verts.size()
				verts.append(p00)
				verts.append(p10)
				verts.append(p11)
				verts.append(p01)

				for _i in range(4):
					normals.append(n_vec)
					colors.append(COLOR_ON if powered_val else COLOR_OFF)

				indices.append_array(PackedInt32Array([
					base_v, base_v + 2, base_v + 1,
					base_v, base_v + 3, base_v + 2,
				]))

				col += w

	if verts.is_empty():
		return null

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_INDEX] = indices

	var arr_mesh := ArrayMesh.new()
	arr_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return arr_mesh


# ==============================================================================
# LIVE TOOL PREVIEW OVERLAY
# ==============================================================================

func show_texel_preview(
	cell: Vector3i,
	face: int,
	u: int,
	v: int,
	radius: int = 0,
	status_text: String = "",
	preview_color: Color = Color(1.0, 0.45, 0.2, 0.95)
) -> void:
	_ensure_preview_mesh()
	_preview_mesh_instance.visible = true
	_preview_mesh.clear_surfaces()
	_update_status_badge(status_text, preview_color)

	var cs: Vector3 = _grid.cell_size if (_grid != null and is_instance_valid(_grid)) else Vector3.ONE
	var center_world: Vector3 = _grid.to_global(_grid.map_to_local(cell)) if (_grid != null and is_instance_valid(_grid)) else Vector3(cell) + Vector3(0.5, 0.5, 0.5)
	var n_vec := Vector3(FACE_NORMALS[face])
	var u_vec := Vector3(FACE_U_AXES[face])
	var v_vec := Vector3(FACE_V_AXES[face])

	var n_half: float = absf(n_vec.dot(cs)) * 0.5
	var u_size: float = absf(u_vec.dot(cs))
	var v_size: float = absf(v_vec.dot(cs))
	var texel_u: float = u_size / float(TEXELS_PER_BLOCK)
	var texel_v: float = v_size / float(TEXELS_PER_BLOCK)

	var u_min: int = maxi(0, u - radius)
	var u_max: int = mini(TEXELS_PER_BLOCK - 1, u + radius)
	var v_min: int = maxi(0, v - radius)
	var v_max: int = mini(TEXELS_PER_BLOCK - 1, v + radius)

	var face_origin: Vector3 = (
		center_world
		+ n_vec * (n_half + SURFACE_LIFT * 2.0)
		- u_vec * (0.5 * u_size)
		- v_vec * (0.5 * v_size)
	)
	var p00: Vector3 = face_origin + u_vec * (float(u_min) * texel_u) + v_vec * (float(v_min) * texel_v)
	var p10: Vector3 = face_origin + u_vec * (float(u_max + 1) * texel_u) + v_vec * (float(v_min) * texel_v)
	var p11: Vector3 = face_origin + u_vec * (float(u_max + 1) * texel_u) + v_vec * (float(v_max + 1) * texel_v)
	var p01: Vector3 = face_origin + u_vec * (float(u_min) * texel_u) + v_vec * (float(v_max + 1) * texel_v)

	_preview_mesh.surface_begin(Mesh.PRIMITIVE_LINES)
	_preview_mesh.surface_set_color(preview_color)
	for pair in [[p00, p10], [p10, p11], [p11, p01], [p01, p00]]:
		_preview_mesh.surface_add_vertex(pair[0])
		_preview_mesh.surface_add_vertex(pair[1])
	_preview_mesh.surface_end()


func show_sublevel_texel_preview(
	sublevel: SubLevel,
	cell: Vector3i,
	face: int,
	u: int,
	v: int,
	radius: int = 0,
	status_text: String = "",
	preview_color: Color = Color(1.0, 0.45, 0.2, 0.95)
) -> void:
	if sublevel == null or not is_instance_valid(sublevel):
		hide_preview()
		return
	_ensure_preview_mesh()
	_preview_mesh_instance.visible = true
	_preview_mesh.clear_surfaces()
	_update_status_badge(status_text, preview_color)

	var cs: Vector3 = sublevel.block_size
	var center_local: Vector3 = sublevel.cell_center_local(cell)
	var n_vec := Vector3(FACE_NORMALS[face])
	var u_vec := Vector3(FACE_U_AXES[face])
	var v_vec := Vector3(FACE_V_AXES[face])

	var n_half: float = absf(n_vec.dot(cs)) * 0.5
	var u_size: float = absf(u_vec.dot(cs))
	var v_size: float = absf(v_vec.dot(cs))
	var texel_u: float = u_size / float(TEXELS_PER_BLOCK)
	var texel_v: float = v_size / float(TEXELS_PER_BLOCK)

	var u_min: int = maxi(0, u - radius)
	var u_max: int = mini(TEXELS_PER_BLOCK - 1, u + radius)
	var v_min: int = maxi(0, v - radius)
	var v_max: int = mini(TEXELS_PER_BLOCK - 1, v + radius)

	var face_origin: Vector3 = (
		center_local
		+ n_vec * (n_half + SURFACE_LIFT * 2.0)
		- u_vec * (0.5 * u_size)
		- v_vec * (0.5 * v_size)
	)
	var p00: Vector3 = sublevel.to_global(face_origin + u_vec * (float(u_min) * texel_u) + v_vec * (float(v_min) * texel_v))
	var p10: Vector3 = sublevel.to_global(face_origin + u_vec * (float(u_max + 1) * texel_u) + v_vec * (float(v_min) * texel_v))
	var p11: Vector3 = sublevel.to_global(face_origin + u_vec * (float(u_max + 1) * texel_u) + v_vec * (float(v_max + 1) * texel_v))
	var p01: Vector3 = sublevel.to_global(face_origin + u_vec * (float(u_min) * texel_u) + v_vec * (float(v_max + 1) * texel_v))

	_preview_mesh.surface_begin(Mesh.PRIMITIVE_LINES)
	_preview_mesh.surface_set_color(preview_color)
	for pair in [[p00, p10], [p10, p11], [p11, p01], [p01, p00]]:
		_preview_mesh.surface_add_vertex(pair[0])
		_preview_mesh.surface_add_vertex(pair[1])
	_preview_mesh.surface_end()


func show_path_preview(
	texels: Array,
	status_text: String = "",
	preview_color: Color = Color(1.0, 0.45, 0.2, 0.95)
) -> void:
	_ensure_preview_mesh()
	if texels.size() < 2:
		if texels.size() == 1:
			var t0: Array = texels[0]
			show_texel_preview(t0[0], int(t0[1]), int(t0[2]), int(t0[3]), 0, status_text, preview_color)
		else:
			hide_preview()
		return
	_preview_mesh_instance.visible = true
	_preview_mesh.clear_surfaces()
	_update_status_badge(status_text, preview_color)

	_preview_mesh.surface_begin(Mesh.PRIMITIVE_LINE_STRIP)
	_preview_mesh.surface_set_color(preview_color)
	for tkey in texels:
		var wpos: Vector3 = texel_to_world(tkey[0], int(tkey[1]), int(tkey[2]), int(tkey[3]))
		var n_vec := Vector3(FACE_NORMALS[int(tkey[1])])
		_preview_mesh.surface_add_vertex(wpos + n_vec * SURFACE_LIFT)
	_preview_mesh.surface_end()


func show_hanging_preview(
	a: Vector3,
	b: Vector3,
	slack: float,
	status_text: String = "",
	preview_color: Color = Color(1.0, 0.55, 0.15, 0.95)
) -> void:
	_ensure_preview_mesh()
	_preview_mesh_instance.visible = true
	_preview_mesh.clear_surfaces()
	_update_status_badge(status_text, preview_color)

	var dist: float = a.distance_to(b)
	var sag: float = maxf(dist * (slack - 1.0) * 1.8, 0.08)
	var steps: int = 16

	_preview_mesh.surface_begin(Mesh.PRIMITIVE_LINE_STRIP)
	_preview_mesh.surface_set_color(preview_color)
	for i in range(steps + 1):
		var t: float = float(i) / float(steps)
		var pt: Vector3 = a.lerp(b, t)
		pt.y -= sin(t * PI) * sag
		_preview_mesh.surface_add_vertex(pt)
	_preview_mesh.surface_end()


func hide_preview() -> void:
	if _preview_mesh_instance != null and is_instance_valid(_preview_mesh_instance):
		_preview_mesh_instance.visible = false
	if _preview_mesh != null:
		_preview_mesh.clear_surfaces()
	_update_status_badge("", Color.WHITE)


func _update_status_badge(status_text: String, color: Color) -> void:
	if status_text.is_empty():
		if _status_layer != null and is_instance_valid(_status_layer):
			_status_layer.visible = false
		return
	if _status_layer == null or not is_instance_valid(_status_layer):
		_status_layer = CanvasLayer.new()
		_status_layer.layer = 40
		var center_box := CenterContainer.new()
		center_box.set_anchors_preset(Control.PRESET_BOTTOM_WIDE)
		center_box.offset_top = -125.0
		center_box.offset_bottom = -95.0
		center_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
		var panel := PanelContainer.new()
		panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_status_label = Label.new()
		_status_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		panel.add_child(_status_label)
		center_box.add_child(panel)
		_status_layer.add_child(center_box)
		add_child(_status_layer)
	_status_layer.visible = true
	_status_label.text = status_text
	_status_label.add_theme_color_override("font_color", color)


# ==============================================================================
# SAVE / LOAD & CLEAR
# ==============================================================================

func clear_all() -> void:
	_faces.clear()
	_chunk_faces.clear()
	_dirty_chunks.clear()
	_texel_to_net.clear()
	_net_powered.clear()
	_net_receivers.clear()
	_net_sources.clear()
	_net_hanging.clear()
	_outlet_records.clear()
	_clear_all_device_couplings()
	_topology_dirty = false
	_power_dirty = false

	for chunk: Vector2i in _chunk_meshes:
		var mi: MeshInstance3D = _chunk_meshes[chunk]
		if is_instance_valid(mi):
			mi.queue_free()
	_chunk_meshes.clear()

	for sid_val: Variant in _sublevel_surfaces:
		var surf: Dictionary = _sublevel_surfaces[sid_val]
		var smi: Variant = surf.get("mesh_instance")
		if smi != null and is_instance_valid(smi):
			(smi as Node).queue_free()
	_sublevel_surfaces.clear()
	_sublevel_texel_to_net.clear()

	for hw in _hanging_wires:
		if is_instance_valid(hw):
			hw.queue_free()
	_hanging_wires.clear()
	for rp in _ropes:
		if is_instance_valid(rp):
			rp.queue_free()
	_ropes.clear()
	hide_preview()


func collect_save_data() -> Dictionary:
	var faces_list: Array = []
	for fkey: Array in _faces:
		var cell: Vector3i = fkey[0]
		var face: int = int(fkey[1])
		var bytes: PackedByteArray = _faces[fkey]
		var indices: Array[int] = []
		for idx in range(FACE_TEXEL_COUNT):
			if bytes[idx] != 0:
				indices.append(idx)
		if not indices.is_empty():
			faces_list.append({
				"cell": [cell.x, cell.y, cell.z],
				"face": face,
				"pixels": indices,
			})

	var hanging_list: Array = []
	for hw in _hanging_wires:
		if is_instance_valid(hw):
			hanging_list.append(hw.to_dict())

	var rope_list: Array = []
	for rp in _ropes:
		if is_instance_valid(rp):
			rope_list.append(rp.to_dict())

	return {
		"version": 1,
		"faces": faces_list,
		"hanging": hanging_list,
		"ropes": rope_list,
	}


func restore_save_data(data: Variant) -> void:
	clear_all()
	if not (data is Dictionary) or (data as Dictionary).is_empty():
		return
	var dict: Dictionary = data as Dictionary
	_ensure_visual_root()

	for fentry in dict.get("faces", []):
		if not (fentry is Dictionary):
			continue
		var c_arr: Array = fentry.get("cell", [0, 0, 0])
		if c_arr.size() < 3:
			continue
		var cell := Vector3i(int(c_arr[0]), int(c_arr[1]), int(c_arr[2]))
		var face: int = int(fentry.get("face", 0))
		if face < 0 or face > 5:
			continue
		for p_idx in fentry.get("pixels", []):
			var idx: int = int(p_idx)
			if idx >= 0 and idx < FACE_TEXEL_COUNT:
				@warning_ignore("integer_division")
				var pv: int = idx / TEXELS_PER_BLOCK
				var pu: int = idx % TEXELS_PER_BLOCK
				_set_texel_raw(cell, face, pu, pv, 1)
		_mark_chunk_dirty(_cell_to_chunk(cell))

	for hentry in dict.get("hanging", []):
		if not (hentry is Dictionary):
			continue
		var hw := HANGING_WIRE_SCRIPT.from_dict(hentry as Dictionary)
		hw.wire_id = _next_hanging_id
		_next_hanging_id += 1
		hw.name = "HangingWire_%d" % hw.wire_id
		_visual_root.add_child(hw)
		if bool(hw.get("is_conductive")):
			_hanging_wires.append(hw)
		else:
			_ropes.append(hw)

	for rentry in dict.get("ropes", []):
		if not (rentry is Dictionary):
			continue
		var rp := HANGING_WIRE_SCRIPT.from_dict(rentry as Dictionary)
		rp.wire_id = _next_hanging_id
		_next_hanging_id += 1
		rp.name = "RopeConstraint_%d" % rp.wire_id
		rp.set("is_conductive", false)
		rp.set("enable_boid_perch", false)
		_visual_root.add_child(rp)
		_ropes.append(rp)

	force_rebuild_and_evaluate()
	force_rebuild_dirty_meshes()


# ==============================================================================
# HELPERS
# ==============================================================================

func _ensure_visual_root() -> void:
	if _visual_root != null and is_instance_valid(_visual_root):
		return
	_visual_root = Node3D.new()
	_visual_root.name = "WireVisualRoot"
	add_child(_visual_root)

	if _wire_material == null:
		_wire_material = ShaderMaterial.new()
		_wire_material.shader = PAINTED_WIRE_SHADER


func _ensure_preview_mesh() -> void:
	_ensure_visual_root()
	if _preview_mesh_instance != null and is_instance_valid(_preview_mesh_instance):
		return
	_preview_mesh = ImmediateMesh.new()
	_preview_mesh_instance = MeshInstance3D.new()
	_preview_mesh_instance.name = "WireToolPreview"
	_preview_mesh_instance.mesh = _preview_mesh
	_preview_mesh_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.vertex_color_use_as_albedo = true
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_preview_mesh_instance.material_override = mat
	_visual_root.add_child(_preview_mesh_instance)


func _is_solid_cell(cell: Vector3i) -> bool:
	if _grid == null or not is_instance_valid(_grid):
		return true
	var item: int = int(_grid.call("get_block_item", cell)) if _grid.has_method("get_block_item") else _grid.get_cell_item(cell)
	if item == GridMap.INVALID_CELL_ITEM:
		return false
	if _grid.has_method("is_nav_marker_item") and bool(_grid.call("is_nav_marker_item", item)):
		return false
	return true


static func _cell_to_chunk(cell: Vector3i) -> Vector2i:
	return Vector2i(floori(float(cell.x) / float(CHUNK_SIZE)), floori(float(cell.z) / float(CHUNK_SIZE)))


static func _normal_to_face(n: Vector3) -> int:
	var ax: float = absf(n.x)
	var ay: float = absf(n.y)
	var az: float = absf(n.z)
	if ax >= ay and ax >= az:
		return 0 if n.x >= 0.0 else 1
	elif ay >= ax and ay >= az:
		return 2 if n.y >= 0.0 else 3
	else:
		return 4 if n.z >= 0.0 else 5


static func _project_rel_to_uv(rel_unit: Vector3, face: int) -> Vector2i:
	var u_f := Vector3(FACE_U_AXES[face])
	var v_f := Vector3(FACE_V_AXES[face])
	var u_norm: float = clampf(rel_unit.dot(u_f) + 0.5, 0.0, 0.9999)
	var v_norm: float = clampf(rel_unit.dot(v_f) + 0.5, 0.0, 0.9999)
	return Vector2i(
		clampi(int(floor(u_norm * float(TEXELS_PER_BLOCK))), 0, TEXELS_PER_BLOCK - 1),
		clampi(int(floor(v_norm * float(TEXELS_PER_BLOCK))), 0, TEXELS_PER_BLOCK - 1)
	)

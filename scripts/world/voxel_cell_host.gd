class_name VoxelCellHost
extends RefCounted

## Unified read/write adapter over the two voxel containers in the project:
##   - NavGridMap: streamed world blocks (identity/static world frame)
##   - SubLevel:   local cells on a moving RigidBody3D
##
## Tools, fire simulation, brushes, and building code talk to this interface
## instead of branching on NavGridMap vs SubLevel. Storage, meshing, and local
## simulation share the same concepts while keeping physics and streaming
## specialized per host.

const DIRS_6: Array[Vector3i] = [
	Vector3i(0, 1, 0),
	Vector3i(0, -1, 0),
	Vector3i(1, 0, 0),
	Vector3i(-1, 0, 0),
	Vector3i(0, 0, 1),
	Vector3i(0, 0, -1),
]

var _host: Node


func _init(host_node: Node) -> void:
	_host = host_node


func is_valid() -> bool:
	return _host != null and is_instance_valid(_host)


func raw_host() -> Node:
	return _host


func is_sublevel() -> bool:
	return _host is SubLevel


func is_grid() -> bool:
	return _host is NavGridMap


func as_sublevel() -> SubLevel:
	return _host as SubLevel if _host is SubLevel else null


func as_grid() -> NavGridMap:
	return _host as NavGridMap if _host is NavGridMap else null


func get_transform_node() -> Node3D:
	return _host as Node3D if _host is Node3D else null


func mesh_library() -> MeshLibrary:
	if _host is SubLevel:
		return (_host as SubLevel).mesh_library
	if _host is NavGridMap:
		return (_host as NavGridMap).mesh_library
	return null


func orientation_basis(orientation: int) -> Basis:
	if _host is SubLevel:
		var sub := _host as SubLevel
		if sub.orientation_provider.is_valid():
			return sub.orientation_provider.call(orientation)
		return Basis.IDENTITY
	if _host is NavGridMap:
		return (_host as NavGridMap).get_orientation_basis(orientation)
	return Basis.IDENTITY


func can_edit() -> bool:
	if _host is SubLevel:
		return not (_host as SubLevel).nav_baked
	return _host is NavGridMap


func is_settled() -> bool:
	if _host is SubLevel:
		return (_host as SubLevel).is_settled()
	return _host is NavGridMap


func has_cell(cell: Vector3i) -> bool:
	if _host is SubLevel:
		return (_host as SubLevel).has_block(cell)
	if _host is NavGridMap:
		return (_host as NavGridMap).has_block(cell)
	return false


func item_at(cell: Vector3i) -> int:
	if _host is SubLevel:
		return (_host as SubLevel).get_block_item(cell)
	if _host is NavGridMap:
		return int((_host as NavGridMap).get_block_item(cell))
	return -1


func orientation_at(cell: Vector3i) -> int:
	if _host is SubLevel:
		return (_host as SubLevel).get_block_orientation(cell)
	if _host is NavGridMap:
		return int((_host as NavGridMap).get_block_orientation(cell))
	return 0


func color_at(cell: Vector3i) -> int:
	if _host is SubLevel:
		return (_host as SubLevel).get_block_color(cell)
	if _host is NavGridMap:
		return int((_host as NavGridMap).get_block_color(cell))
	return -1


func place_cell(
	cell: Vector3i,
	item: int,
	orientation: int = 0,
	color_index: int = -1
) -> bool:
	if _host is SubLevel:
		return (_host as SubLevel).add_cell(cell, item, orientation, color_index)
	if _host is NavGridMap:
		return (_host as NavGridMap).place_block(cell, item, orientation, color_index)
	return false


func remove_cell(cell: Vector3i, spawn_particles: bool = true) -> bool:
	if _host is SubLevel:
		return (_host as SubLevel).remove_cell(cell)
	if _host is NavGridMap:
		return (_host as NavGridMap).remove_block(cell, spawn_particles)
	return false


func place_cells(
	cells_to_place: Array[Vector3i],
	item: int,
	orientation: int = 0,
	color_index: int = -1,
	replace_existing: bool = false
) -> int:
	if cells_to_place.is_empty() or item < 0:
		return 0
	if _host is SubLevel:
		var sub := _host as SubLevel
		var updated: Dictionary = sub.cells.duplicate(true)
		var count: int = 0
		for cell: Vector3i in cells_to_place:
			if not replace_existing and updated.has(cell):
				continue
			updated[cell] = {
				"item": item,
				"orientation": orientation,
				"color": color_index,
			}
			count += 1
		if count > 0:
			sub.set_cells(updated)
		return count
	if _host is NavGridMap:
		var grid := _host as NavGridMap
		if replace_existing:
			var count: int = 0
			for cell: Vector3i in cells_to_place:
				if grid.place_block(cell, item, orientation, color_index):
					count += 1
			return count
		return grid.place_blocks(cells_to_place, item, orientation, color_index)
	return 0


func remove_cells(
	cells_to_remove: Array[Vector3i],
	spawn_particles: bool = true
) -> int:
	if cells_to_remove.is_empty():
		return 0
	if _host is SubLevel:
		var sub := _host as SubLevel
		var updated: Dictionary = sub.cells.duplicate(true)
		var removed: Array[Vector3i] = []
		for cell: Vector3i in cells_to_remove:
			if updated.erase(cell):
				removed.append(cell)
		if removed.is_empty():
			return 0
		sub.set_cells(updated)
		return removed.size()
	if _host is NavGridMap:
		return (_host as NavGridMap).remove_blocks(cells_to_remove, spawn_particles)
	return 0


func cell_center_local(cell: Vector3i) -> Vector3:
	if _host is SubLevel:
		return (_host as SubLevel).cell_center_local(cell)
	if _host is NavGridMap:
		return (_host as NavGridMap).map_to_local(cell)
	return Vector3.ZERO


func cell_center(cell: Vector3i) -> Vector3:
	if _host is SubLevel:
		var sub := _host as SubLevel
		return sub.to_global(sub.cell_center_local(cell))
	if _host is NavGridMap:
		var grid := _host as NavGridMap
		return grid.to_global(grid.map_to_local(cell))
	return Vector3.ZERO


func local_to_world(local_pos: Vector3) -> Vector3:
	var node := get_transform_node()
	return node.to_global(local_pos) if node != null else local_pos


func world_to_local(world_pos: Vector3) -> Vector3:
	var node := get_transform_node()
	return node.to_local(world_pos) if node != null else world_pos


func world_to_local_dir(world_dir: Vector3) -> Vector3:
	var node := get_transform_node()
	if node == null:
		return world_dir
	return node.global_transform.basis.inverse() * world_dir


func local_to_world_dir(local_dir: Vector3) -> Vector3:
	var node := get_transform_node()
	if node == null:
		return local_dir
	return node.global_transform.basis * local_dir


func local_face_normal(world_normal: Vector3) -> Vector3i:
	var local: Vector3 = world_to_local_dir(world_normal)
	var ax := absf(local.x)
	var ay := absf(local.y)
	var az := absf(local.z)
	if ax >= ay and ax >= az:
		return Vector3i(1 if local.x >= 0.0 else -1, 0, 0)
	if ay >= az:
		return Vector3i(0, 1 if local.y >= 0.0 else -1, 0)
	return Vector3i(0, 0, 1 if local.z >= 0.0 else -1)


func world_to_cell(world_position: Vector3) -> Vector3i:
	if _host is SubLevel:
		return (_host as SubLevel).local_cell_at_world(world_position)
	if _host is NavGridMap:
		return (_host as NavGridMap).world_to_cell(world_position)
	return Vector3i.ZERO


func hit_cell(hit_position: Vector3, hit_normal: Vector3) -> Vector3i:
	if _host is SubLevel:
		var sub := _host as SubLevel
		var inset: Vector3 = hit_position - hit_normal * 0.05
		var cell := sub.local_cell_at_world(inset)
		if sub.has_block(cell):
			return cell
		return sub.nearest_cell_to_world(inset)
	if _host is NavGridMap:
		return (_host as NavGridMap).get_hit_cell(hit_position, hit_normal)
	return Vector3i.ZERO


func cell_size() -> Vector3:
	if _host is SubLevel:
		return (_host as SubLevel).block_size
	if _host is NavGridMap:
		return (_host as NavGridMap).cell_size
	return Vector3.ONE


func cell_aabb(cell: Vector3i) -> AABB:
	var size := cell_size()
	return AABB(cell_center(cell) - size * 0.5, size)


## Walks up from any collider node to find an owning SubLevel, if any.
static func find_sublevel(node: Node) -> SubLevel:
	var current := node
	while current != null:
		if current is SubLevel:
			return current as SubLevel
		current = current.get_parent()
	return null


## Resolves a ray/shape collider to a VoxelCellHost (SubLevel if hit, else fallback_grid).
static func from_collider(
	collider: Object,
	fallback_grid: NavGridMap = null
) -> VoxelCellHost:
	if collider is Node:
		var sub := find_sublevel(collider as Node)
		if sub != null:
			return VoxelCellHost.new(sub)
		if collider is NavGridMap:
			return VoxelCellHost.new(collider as NavGridMap)
	if fallback_grid != null and is_instance_valid(fallback_grid):
		return VoxelCellHost.new(fallback_grid)
	return null


## Returns the world grid (if provided/found) plus every SubLevel whose world
## AABB intersects `aabb` (mirrors Sable's SubLevelContainer.queryIntersecting).
static func query_hosts_in_aabb(
	tree: SceneTree,
	aabb: AABB,
	fallback_grid: NavGridMap = null
) -> Array[VoxelCellHost]:
	var hosts: Array[VoxelCellHost] = []
	var grid := fallback_grid
	if grid == null and tree != null:
		grid = tree.get_first_node_in_group("grid_map") as NavGridMap
	if grid != null and is_instance_valid(grid):
		hosts.append(VoxelCellHost.new(grid))
	if tree != null:
		for node in tree.get_nodes_in_group("sublevels"):
			var sub := node as SubLevel
			if sub == null or not is_instance_valid(sub):
				continue
			if sub.world_aabb().intersects(aabb):
				hosts.append(VoxelCellHost.new(sub))
	return hosts


## Fast world-point solid check against live SubLevel bodies.
## Returns false immediately when SubLevel.live_count <= 0.
static func is_world_point_in_sublevel(
	tree: SceneTree,
	world_pos: Vector3
) -> bool:
	if SubLevel.live_count <= 0 or tree == null:
		return false
	for node in tree.get_nodes_in_group("sublevels"):
		var sub := node as SubLevel
		if sub == null or not is_instance_valid(sub):
			continue
		if sub.world_aabb().has_point(world_pos):
			if sub.has_block(sub.local_cell_at_world(world_pos)):
				return true
	return false


## Returns the world grid plus all live SubLevel hosts.
static func all_hosts(
	tree: SceneTree,
	fallback_grid: NavGridMap = null
) -> Array[VoxelCellHost]:
	var hosts: Array[VoxelCellHost] = []
	var grid := fallback_grid
	if grid == null and tree != null:
		grid = tree.get_first_node_in_group("grid_map") as NavGridMap
	if grid != null and is_instance_valid(grid):
		hosts.append(VoxelCellHost.new(grid))
	if tree != null:
		for node in tree.get_nodes_in_group("sublevels"):
			var sub := node as SubLevel
			if sub != null and is_instance_valid(sub):
				hosts.append(VoxelCellHost.new(sub))
	return hosts


## Shared Surface flood fill. `replace_mode` means the tool acts on solid cells
## (Replace/Clear/Flatten); otherwise it fills exposed empty cells on the face
## side. `host` may be a NavGridMap or SubLevel.
static func surface_cells(
	host: VoxelCellHost,
	target_cell: Vector3i,
	face: Vector3i,
	target_item: int,
	replace_mode: bool,
	radius: int
) -> Array[Vector3i]:
	if host == null or not host.is_valid() or target_item < 0:
		return []

	var axis := _face_axis(face)
	var start: Vector3i = target_cell if replace_mode else target_cell + face
	var offsets: Array[Vector3i] = []

	for dx in range(-1, 2):
		for dy in range(-1, 2):
			for dz in range(-1, 2):
				var offset := Vector3i(dx, dy, dz)
				if offset == Vector3i.ZERO:
					continue
				if offset[axis] != 0:
					continue
				if absi(dx) + absi(dy) + absi(dz) > 1:
					continue
				offsets.append(offset)

	var visited: Dictionary = {}
	var frontier: Array[Vector3i] = [start]
	var result: Array[Vector3i] = []

	while not frontier.is_empty():
		var current: Vector3i = frontier.pop_front()
		if visited.has(current):
			continue
		visited[current] = true
		if (current - start).length_squared() > radius * radius:
			continue

		if replace_mode:
			if not host.has_cell(current):
				continue
			if host.item_at(current) != target_item:
				continue
			if host.has_cell(current + face):
				continue
			result.append(current)
		else:
			if host.has_cell(current):
				continue
			var behind := current - face
			if not host.has_cell(behind):
				continue
			if host.item_at(behind) != target_item:
				continue
			result.append(current)

		for offset: Vector3i in offsets:
			frontier.append(current + offset)

	return result


## Shared Cluster flood fill: connected occupied cells of the same material.
static func cluster_cells(
	host: VoxelCellHost,
	target_cell: Vector3i,
	target_item: int,
	radius: int
) -> Array[Vector3i]:
	if host == null or not host.is_valid() or target_item < 0:
		return []

	var visited: Dictionary = {}
	var frontier: Array[Vector3i] = [target_cell]
	var result: Array[Vector3i] = []

	while not frontier.is_empty():
		var current: Vector3i = frontier.pop_front()
		if visited.has(current):
			continue
		visited[current] = true
		if (current - target_cell).length_squared() > radius * radius:
			continue
		if not host.has_cell(current):
			continue
		if host.item_at(current) != target_item:
			continue
		result.append(current)
		for offset: Vector3i in DIRS_6:
			frontier.append(current + offset)

	return result


static func _face_axis(face: Vector3i) -> int:
	if absi(face.x) > 0:
		return 0
	if absi(face.y) > 0:
		return 1
	return 2

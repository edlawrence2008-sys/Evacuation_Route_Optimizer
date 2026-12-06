class_name SubLevel
extends RigidBody3D

## A moving, editable block structure (the project's take on Sable sub-levels).
##
## Cells live in a local integer grid and move with the body. A sub-level can be
## built on, broken, and welded to another sub-level; it collides with the world
## and with other sub-levels through convex compound boxes. Custom Jolt
## narrowphase is not exposed to GDScript, so voxel-to-voxel contacts are the
## engine's own compound contacts; the greedy box merge keeps the shape count
## low (the practical stand-in for Teardown's contact filtering).
##
## Collision layer 5 (16) is in the player's mask (19). Agents use it through a
## kinematic ground probe and a chest-height obstacle probe, so they can stand
## on a body and cannot walk through a taller one; the nav graph they follow is
## still the world grid.

const SUBLEVEL_LAYER: int = 16
const MAX_COLLISION_SHAPES: int = 128
const STRUCTURAL_STABILITY = preload("res://scripts/world/structural_stability.gd")
const BLOCK_MATERIALS = preload("res://scripts/block_materials.gd")
const COLOR_PALETTE = preload("res://scripts/color_palette_db.gd")
const ASH_SETTLER = preload("res://scripts/world/ash_settler.gd")
const WORLD_FIRE = preload("res://scripts/world/world_fire.gd")
const VOXEL_MESH_BUILDER = preload("res://scripts/world/voxel_mesh_builder.gd")
const MAX_BURNING_CELLS: int = 64
const ASH_SCAN_LIMIT: int = 32
const COLLISION_DESTRUCTION_INTERVAL: float = 0.2
const COLLISION_DESTRUCTION_MAX_CELLS: int = 48
const COLLISION_DESTRUCTION_SCAN_LIMIT: int = 4096
const COLLISION_CONTACT_SAMPLE_LIMIT: int = 96
const COLLISION_DESTRUCTION_MIN_SPEED: float = 3.0
const SELF_FRACTURE_SPEED: float = 5.0
const SELF_FRACTURE_RADIUS_SCALE: float = 0.55
const CTM_ATLAS_GRID: int = 16
const FACE_NORMALS: Array[Vector3i] = [
	Vector3i(-1, 0, 0),
	Vector3i(1, 0, 0),
	Vector3i(0, -1, 0),
	Vector3i(0, 1, 0),
	Vector3i(0, 0, -1),
	Vector3i(0, 0, 1),
]
const NEIGHBOURS_6: Array[Vector3i] = [
	Vector3i(0, 1, 0),
	Vector3i(0, -1, 0),
	Vector3i(1, 0, 0),
	Vector3i(-1, 0, 0),
	Vector3i(0, 0, 1),
	Vector3i(0, 0, -1),
]
const SIDE_DIRS: Array[Vector3i] = [
	Vector3i(1, 0, 0),
	Vector3i(-1, 0, 0),
	Vector3i(0, 0, 1),
	Vector3i(0, 0, -1),
]

## Live body count. Agents use this to skip the sub-level obstacle ray entirely
## on maps that do not have any moving structures.
static var live_count: int = 0

## Unified section-based voxel store (shared with NavGridMap).
var store: VoxelSectionStore = VoxelSectionStore.new()
## Compatibility dictionary mirror: local cell -> {"item", "orientation", "color"}.
var cells: Dictionary = {}
var mesh_library: MeshLibrary = null
var block_size: Vector3 = Vector3.ONE
## Grid used only for the shared CTM material/base helpers.
var ctm_grid: NavGridMap = null
## World cell that maps to local (0, 0, 0). Only meaningful while the body is
## still at its spawn transform; edits and merging use local cells.
var origin_cell: Vector3i = Vector3i.ZERO
## Callable(grid.get_orientation_basis) so slabs/stairs keep their facing.
var orientation_provider: Callable = Callable()
var settled_for: float = 0.0
var last_edit_at: float = 0.0
## Set when cells are added/removed so the manager can split disconnected islands
## into separate rigid bodies without a periodic full scan.
var topology_dirty: bool = true
## Nav Bodifier state: frozen diagonal map piece plus the world nav markers it
## owns. Markers are invisible world cells; the body itself stays a diagonal
## static collider.
var nav_baked: bool = false
var nav_marker_cells: Array[Vector3i] = []

## Copied from the owning grid/PerformanceSettings on spawn/restore.
var stability_enabled: bool = false
var contact_damage_enabled: bool = false
var contact_damage_scale: float = 0.05
var contact_damage_min_speed: float = 1.5
var collision_destruction_enabled: bool = false
var collision_destruction_radius: float = 1.5
var fire_enabled: bool = true

var _destruction_accum: float = 0.0
## Highest speed seen since the last destruction step. Impact resolution can
## zero the current velocity before the step timer fires, so use the peak.
var _recent_speed_max: float = 0.0
## Manager callback: (removed_cells, removed_cell_data). Stability uses it to
## shed unsupported pieces as their own rigid sub-levels.
var shed_callback: Callable = Callable()
## True once the manager has run the settle-time ground check for this rest.
var stability_checked: bool = false

var _visual: MeshInstance3D = null
var _collision_shapes: Array[CollisionShape3D] = []
var _mesh: ArrayMesh = null

## Contact damage cadence and per-target cooldown.
var _contact_accum: float = 0.0
var _contact_last_msec: Dictionary = {}

## Shared fire controller (WorldFire bound to VoxelCellHost.new(self)), created lazily on ignition.
var _fire: WorldFire = null
## item id -> anchored; avoids re-parsing names during collision-destruction scans.
var _anchored_cache: Dictionary = {}
var _fire_damage_radius: float = 2.0
var _fire_damage_per_tick: float = 6.0


func configure(
	library: MeshLibrary,
	size: Vector3,
	origin: Vector3i,
	basis_provider: Callable
) -> void:
	mesh_library = library
	block_size = size
	origin_cell = origin
	orientation_provider = basis_provider
	collision_layer = SUBLEVEL_LAYER
	collision_mask = 1 | SUBLEVEL_LAYER
	continuous_cd = true
	contact_monitor = true
	max_contacts_reported = 8
	linear_damp = 0.05
	angular_damp = 0.1


func _enter_tree() -> void:
	live_count += 1
	add_to_group("sublevels")


func _exit_tree() -> void:
	live_count = maxi(0, live_count - 1)
	remove_from_group("sublevels")


func set_cells(data: Dictionary, apply_stability: bool = true) -> void:
	cells.clear()
	topology_dirty = true
	stability_checked = false

	for cell: Vector3i in data:
		var entry: Dictionary = data[cell]
		var item: int = int(entry.get("item", -1))
		if item < 0:
			continue
		cells[cell] = {
			"item": item,
			"orientation": int(entry.get("orientation", 0)),
			"color": int(entry.get("color", -1)),
		}

	ASH_SETTLER.settle_cells_columns(cells, mesh_library)
	store.from_cell_dict(cells)

	if stability_enabled and apply_stability:
		_apply_local_stability()

	if cells.is_empty():
		move_placeables_to(get_parent())
		queue_free()
		return

	_rebuild()


func get_store() -> VoxelSectionStore:
	return store


func cell_count() -> int:
	return store.cell_count()


## JSON-safe snapshot of the body, its VoxelSectionStore sections, and its motion state.
func _serialize_nav_marker_cells() -> Array:
	var rows: Array = []
	for cell: Vector3i in nav_marker_cells:
		rows.append([cell.x, cell.y, cell.z])
	return rows


func serialize_state() -> Dictionary:
	store.from_cell_dict(cells)
	var xform := global_transform
	return {
		"xform": [
			xform.basis.x.x, xform.basis.x.y, xform.basis.x.z,
			xform.basis.y.x, xform.basis.y.y, xform.basis.y.z,
			xform.basis.z.x, xform.basis.z.y, xform.basis.z.z,
			xform.origin.x, xform.origin.y, xform.origin.z,
		],
		"sections": store.serialize_store(),
		"linear_velocity": [
			linear_velocity.x, linear_velocity.y, linear_velocity.z
		],
		"angular_velocity": [
			angular_velocity.x, angular_velocity.y, angular_velocity.z
		],
		"gravity_scale": gravity_scale,
		"freeze": freeze,
		"lock_x": axis_lock_angular_x,
		"lock_y": axis_lock_angular_y,
		"lock_z": axis_lock_angular_z,
		"nav_baked": nav_baked,
		"nav_marker_cells": _serialize_nav_marker_cells(),
	}


## Restores a snapshot produced by `serialize_state()`. Supports both the new
## compressed `sections` format (VoxelSectionStore) and legacy `cells` rows.
func restore_state(state: Dictionary) -> bool:
	var xform_values: Variant = state.get("xform", [])
	if xform_values is Array and (xform_values as Array).size() == 12:
		var values: Array = xform_values
		global_transform = Transform3D(
			Vector3(
				float(values[0]), float(values[1]), float(values[2])
			),
			Vector3(
				float(values[3]), float(values[4]), float(values[5])
			),
			Vector3(
				float(values[6]), float(values[7]), float(values[8])
			),
			Vector3(
				float(values[9]), float(values[10]), float(values[11])
			)
		)

	var data: Dictionary = {}
	var raw_sections: Variant = state.get("sections", null)
	if raw_sections is Array and not (raw_sections as Array).is_empty():
		store.import_store(raw_sections as Array)
		data = store.to_cell_dict()
	else:
		var raw_cells: Variant = state.get("cells", [])
		if raw_cells is Array:
			for row_value: Variant in raw_cells:
				if not row_value is Array:
					continue
				var row: Array = row_value
				if row.size() < 5:
					continue
				var cell := Vector3i(
					int(row[0]), int(row[1]), int(row[2])
				)
				data[cell] = {
					"item": int(row[3]),
					"orientation": int(row[4]),
					"color": int(row[5]) if row.size() >= 6 else -1,
				}

	if data.is_empty():
		return false

	set_cells(data, false)

	nav_baked = bool(state.get("nav_baked", false))
	nav_marker_cells.clear()
	var marker_rows: Variant = state.get("nav_marker_cells", [])
	if marker_rows is Array:
		for row_value: Variant in marker_rows:
			if not row_value is Array:
				continue
			var row: Array = row_value
			if row.size() < 3:
				continue
			nav_marker_cells.append(
				Vector3i(int(row[0]), int(row[1]), int(row[2]))
			)

	var lv: Variant = state.get("linear_velocity", [])
	if lv is Array and (lv as Array).size() == 3:
		var values: Array = lv
		linear_velocity = Vector3(
			float(values[0]), float(values[1]), float(values[2])
		)

	var av: Variant = state.get("angular_velocity", [])
	if av is Array and (av as Array).size() == 3:
		var values: Array = av
		angular_velocity = Vector3(
			float(values[0]), float(values[1]), float(values[2])
		)

	gravity_scale = float(state.get("gravity_scale", 1.0))
	axis_lock_angular_x = bool(state.get("lock_x", false))
	axis_lock_angular_y = bool(state.get("lock_y", false))
	axis_lock_angular_z = bool(state.get("lock_z", false))
	freeze = bool(state.get("freeze", false))
	sleeping = false
	return true


## Moves every directly attached placeable to another node while preserving its
## world transform. Used before welding/docking/freeing a body so furniture
## follows the surviving body or stays in the world.
func move_placeables_to(target: Node) -> void:
	if target == null or not is_instance_valid(target):
		return

	for child in get_children():
		if not child is Node3D:
			continue
		if not child.is_in_group("placeables"):
			continue
		(child as Node3D).reparent(target, true)


func add_cell(
	cell: Vector3i,
	item: int,
	orientation: int = 0,
	color_index: int = -1
) -> bool:
	if store.has_cell(cell) or item < 0:
		return false

	store.set_cell(cell, item, orientation, color_index)
	cells[cell] = {
		"item": item,
		"orientation": orientation,
		"color": color_index,
	}
	topology_dirty = true
	last_edit_at = _now()

	if stability_enabled:
		_apply_local_stability()

	_rebuild()
	return true


func remove_cell(cell: Vector3i) -> bool:
	if not cells.erase(cell):
		return false
	store.remove_cell(cell)
	topology_dirty = true

	last_edit_at = _now()

	if cells.is_empty():
		move_placeables_to(get_parent())
		detach_ash()
		queue_free()
		return true

	if stability_enabled:
		_apply_local_stability()

	_rebuild()
	return true


func cell_center_local(cell: Vector3i) -> Vector3:
	return Vector3(cell) * block_size


func cell_center_world(cell: Vector3i) -> Vector3:
	return to_global(cell_center_local(cell))


func local_cell_at_world(world_position: Vector3) -> Vector3i:
	var local: Vector3 = to_local(world_position) / block_size
	return Vector3i(roundi(local.x), roundi(local.y), roundi(local.z))


## Nearest occupied cell to a world point. A ray that lands exactly on a cell
## boundary rounds to the empty neighbour, so click/ghost resolution uses this
## instead of trusting `local_cell_at_world()` alone.
func nearest_cell_to_world(world_position: Vector3) -> Vector3i:
	if cells.is_empty():
		return Vector3i(2147483647, 2147483647, 2147483647)

	var local: Vector3 = to_local(world_position) / block_size
	var rounded := Vector3i(
		roundi(local.x),
		roundi(local.y),
		roundi(local.z)
	)
	if cells.has(rounded):
		return rounded

	var best: Vector3i = cells.keys()[0]
	var best_distance: float = INF

	for cell: Vector3i in cells:
		var distance: float = (Vector3(cell) - local).length_squared()
		if distance < best_distance:
			best_distance = distance
			best = cell

	return best


## Duck-typed surface used by StructuralStability and VoxelCellHost, matching NavGridMap.
func get_block_item(cell: Vector3i) -> int:
	return store.get_cell_item(cell)


func get_block_orientation(cell: Vector3i) -> int:
	return store.get_cell_orientation(cell)


func get_block_color(cell: Vector3i) -> int:
	return store.get_cell_color(cell)


func has_block(cell: Vector3i) -> bool:
	return store.has_cell(cell)


func _physics_process(delta: float) -> void:
	if contact_damage_enabled:
		_update_contact_damage(delta)
	if collision_destruction_enabled:
		_update_collision_destruction(delta)


## Contact pairs are not reliable for every moving/compound body, so block
## damage is a motion-aware proximity carve. The impact point is derived from
## the world cells overlapping the body, then only cells inside a sphere around
## that point are removed. This leaves rounded craters instead of the old
## AABB-shaped holes, and high-speed impacts also fracture the moving body.
func _update_collision_destruction(delta: float) -> void:
	_recent_speed_max = maxf(_recent_speed_max, linear_velocity.length())
	_destruction_accum += delta
	if _destruction_accum < COLLISION_DESTRUCTION_INTERVAL:
		return

	var speed := _recent_speed_max
	_recent_speed_max = 0.0
	_destruction_accum = 0.0
	if speed < COLLISION_DESTRUCTION_MIN_SPEED:
		return

	var my_aabb := world_aabb().grow(0.2)
	var radius := collision_destruction_radius * clampf(
		0.85 + speed / 40.0,
		0.85,
		1.4
	)
	var contact: Variant = _world_contact_point(my_aabb)

	if contact != null:
		_carve_world_at(contact, radius)
		if speed >= SELF_FRACTURE_SPEED:
			_fracture_self_near(contact, radius * SELF_FRACTURE_RADIUS_SCALE)

	for node in get_tree().get_nodes_in_group("sublevels"):
		if node == self or not node is SubLevel or not is_instance_valid(node):
			continue
		var other := node as SubLevel
		var other_aabb := other.world_aabb()
		if not my_aabb.intersects(other_aabb):
			continue
		var point := my_aabb.intersection(other_aabb).get_center()
		other.carve_at_world(point, radius)
		if speed >= SELF_FRACTURE_SPEED:
			_fracture_self_near(point, radius * SELF_FRACTURE_RADIUS_SCALE)


## Carve the moving body at its cell nearest the impact. Using the nearest cell
## (rather than the world contact point) guarantees the fracture reaches the
## body even when the contact is half a block below/outside it.
func _fracture_self_near(world_point: Vector3, radius: float) -> void:
	if cells.size() <= 1:
		return
	var cell := nearest_cell_to_world(world_point)
	if not cells.has(cell):
		return
	carve_at_world(cell_center_world(cell), radius)


## Centroid of the world blocks overlapping the body. Used as the impact point
## for a spherical crater; returns null when no world block is overlapped.
func _world_contact_point(my_aabb: AABB) -> Variant:
	var tree := get_tree()
	if tree == null:
		return null
	var grid := tree.get_first_node_in_group("grid_map") as NavGridMap
	if grid == null or grid.mesh_library == null:
		return null

	var minimum: Vector3i = grid.world_to_cell(my_aabb.position) - Vector3i.ONE
	var maximum: Vector3i = grid.world_to_cell(my_aabb.end) + Vector3i.ONE
	var step: Vector3 = grid.cell_size
	var sum := Vector3.ZERO
	var count := 0
	var scanned := 0

	for x in range(minimum.x, maximum.x + 1):
		if scanned > COLLISION_DESTRUCTION_SCAN_LIMIT:
			break
		for y in range(minimum.y, maximum.y + 1):
			if scanned > COLLISION_DESTRUCTION_SCAN_LIMIT:
				break
			for z in range(minimum.z, maximum.z + 1):
				scanned += 1
				if scanned > COLLISION_DESTRUCTION_SCAN_LIMIT:
					break
				var cell := Vector3i(x, y, z)
				var item: int = grid.get_block_item(cell)
				if item < 0:
					continue
				var center: Vector3 = grid.to_global(grid.map_to_local(cell))
				var box := AABB(center - step * 0.5, step)
				if not box.intersects(my_aabb):
					continue
				sum += center
				count += 1
				if count >= COLLISION_CONTACT_SAMPLE_LIMIT:
					break
			if count >= COLLISION_CONTACT_SAMPLE_LIMIT:
				break
		if count >= COLLISION_CONTACT_SAMPLE_LIMIT:
			break

	if count == 0:
		return null
	return sum / float(count)


## Runs the normal structural-support rules on the body's local grid. Only
## cells that actually rest on the world or on another body are used as
## foundation anchors; the rest of the body must reach them through the normal
## material span. A body that is entirely airborne therefore has no anchored
## base and its unsupported cells are shed.
func _apply_local_stability() -> Array[Vector3i]:
	if not stability_enabled or cells.is_empty():
		return []

	var anchors := _ground_anchor_cells()
	if anchors.is_empty() and not is_inside_tree():
		# Called before the body reaches the tree (tests/tools): keep the old
		# lowest-layer fallback because no world raycast can run yet.
		var min_y: int = 2147483647
		for cell: Vector3i in cells:
			min_y = mini(min_y, cell.y)
		for cell: Vector3i in cells:
			if cell.y == min_y:
				anchors.append(cell)

	var solver = STRUCTURAL_STABILITY.new(self)
	var keys: Array[Vector3i] = []
	keys.assign(cells.keys())
	var field: Dictionary = solver.field_for_cells(keys, anchors)
	var removed: Array[Vector3i] = []

	for cell: Vector3i in keys:
		if int(field.get(cell, -1)) <= 0:
			removed.append(cell)

	if removed.is_empty():
		return removed

	var removed_data: Dictionary = {}
	for cell: Vector3i in removed:
		removed_data[cell] = (cells[cell] as Dictionary).duplicate()

	for cell: Vector3i in removed:
		cells.erase(cell)
		store.remove_cell(cell)
		erase_burning_cell(cell)
	topology_dirty = true

	if shed_callback.is_valid():
		shed_callback.call(removed, removed_data)
	else:
		_remove_placeables_at(removed)

	return removed


## True foundation anchors: the lowest cell of each local column that has a
## downward ray hit on the world (layer 1) or another sub-level (layer 16)
## within a small gap. This anchors only the cells actually touching a surface.
func _ground_anchor_cells() -> Array[Vector3i]:
	var anchors: Array[Vector3i] = []
	if not is_inside_tree():
		return anchors

	var lowest: Dictionary = {}
	for cell: Vector3i in cells:
		var column := Vector2i(cell.x, cell.z)
		var existing: Variant = lowest.get(column, null)
		if existing == null:
			lowest[column] = cell
			continue
		var existing_cell: Vector3i = existing
		if cell.y < existing_cell.y:
			lowest[column] = cell

	if lowest.is_empty():
		return anchors

	var space := get_world_3d().direct_space_state
	if space == null:
		return anchors

	var query := PhysicsRayQueryParameters3D.new()
	query.collision_mask = 1 | SUBLEVEL_LAYER
	query.collide_with_areas = false
	query.exclude = [get_rid()]

	var half_height := block_size.y * 0.5
	for column_value: Variant in lowest:
		var cell: Vector3i = lowest[column_value]
		var bottom := to_global(
			cell_center_local(cell) - Vector3.UP * half_height
		)
		# Start just inside our own block (self is excluded) and look through
		# the bottom face into the surface below.
		query.from = bottom + Vector3.UP * 0.1
		query.to = bottom - Vector3.UP * (half_height * 0.7 + 0.3)
		if space.intersect_ray(query).is_empty():
			continue
		anchors.append(cell)

	return anchors


## Public entry point used when the stability rule is switched on for bodies
## that already exist.
func apply_stability_now() -> Array[Vector3i]:
	var removed := _apply_local_stability()
	if not removed.is_empty():
		if cells.is_empty():
			move_placeables_to(get_parent())
			queue_free()
			return removed
		_rebuild()
		if _fire != null and is_instance_valid(_fire):
			_fire.refresh_visual()
	return removed


func _remove_placeables_at(removed_cells: Array[Vector3i]) -> void:
	if removed_cells.is_empty():
		return

	var wanted: Dictionary = {}
	for cell: Vector3i in removed_cells:
		wanted[cell] = true

	for child in get_children():
		if not child is Node3D or not child.is_in_group("placeables"):
			continue
		var cell := local_cell_at_world((child as Node3D).global_position)
		if wanted.has(cell):
			child.queue_free()


# --- Contact damage --------------------------------------------------------

## Moving bodies damage nearby agents/player. Kinematic agents do not generate
## engine contacts with the sub-level layer, so this intentionally uses a short
## proximity sweep; it is off by default.
func _update_contact_damage(delta: float) -> void:
	_contact_accum += delta
	if _contact_accum < 0.2:
		return

	_contact_accum = 0.0
	var speed: float = (
		linear_velocity.length()
		+ angular_velocity.length() * block_size.length() * 0.5
	)
	if speed < contact_damage_min_speed:
		return

	var bounds: AABB = world_aabb().grow(0.8)
	var damage: float = clampf(
		(speed - contact_damage_min_speed)
		* maxf(mass, 1.0)
		* contact_damage_scale,
		0.0,
		200.0
	)
	if damage <= 0.0:
		return

	var now := Time.get_ticks_msec()
	_damage_group("npc", bounds, damage, now)
	_damage_group("Player", bounds, damage, now)


func _damage_group(
	group_name: String,
	bounds: AABB,
	damage: float,
	now: int
) -> void:
	for node in get_tree().get_nodes_in_group(group_name):
		if not node is Node3D:
			continue
		if not bounds.has_point((node as Node3D).global_position + Vector3.UP * 0.5):
			continue
		var id := node.get_instance_id()
		if now - int(_contact_last_msec.get(id, -100000)) < 500:
			continue
		_contact_last_msec[id] = now
		_damage_node(node as Node, damage)


func _damage_node(node: Node, damage: float) -> void:
	var current := node
	while current != null:
		if current.has_method("take_damage"):
			current.call("take_damage", damage)
			return
		var health := current.get_node_or_null("HealthComponent")
		if health != null and health.has_method("take_damage"):
			health.call("take_damage", damage)
			return
		current = current.get_parent()


# --- Collision destruction -------------------------------------------------

func _carve_world_at(world_position: Vector3, radius: float) -> int:
	var tree := get_tree()
	if tree == null:
		return 0
	var grid := tree.get_first_node_in_group("grid_map") as NavGridMap
	if grid == null or grid.mesh_library == null:
		return 0

	var center: Vector3i = grid.world_to_cell(world_position)
	var step := maxf(
		minf(grid.cell_size.x, minf(grid.cell_size.y, grid.cell_size.z)),
		0.01
	)
	var reach := mini(int(ceil(radius / step)), 6)
	var grid_cells: Array[Vector3i] = []

	for x in range(-reach, reach + 1):
		for y in range(-reach, reach + 1):
			for z in range(-reach, reach + 1):
				var cell := center + Vector3i(x, y, z)
				var item: int = grid.get_block_item(cell)
				if item < 0:
					continue
				var item_name := String(grid.mesh_library.get_item_name(item))
				var anchored: bool
				if _anchored_cache.has(item):
					anchored = bool(_anchored_cache[item])
				else:
					anchored = BLOCK_MATERIALS.is_anchored(item_name)
					_anchored_cache[item] = anchored
				if anchored:
					continue
				if (
					grid.to_global(grid.map_to_local(cell))
					.distance_to(world_position) > radius
				):
					continue
				grid_cells.append(cell)
				if grid_cells.size() >= COLLISION_DESTRUCTION_MAX_CELLS:
					break
			if grid_cells.size() >= COLLISION_DESTRUCTION_MAX_CELLS:
				break
		if grid_cells.size() >= COLLISION_DESTRUCTION_MAX_CELLS:
			break

	if grid_cells.is_empty():
		return 0
	return grid.remove_blocks(grid_cells)


## Carve a crater out of this body's local cells. Public for collision
## destruction and tests.
func carve_at_world(world_position: Vector3, radius: float) -> int:
	if cells.is_empty():
		return 0

	var center := local_cell_at_world(world_position)
	var step := maxf(
		minf(block_size.x, minf(block_size.y, block_size.z)),
		0.01
	)
	var reach := mini(int(ceil(radius / step)), 6)
	var removed: Array[Vector3i] = []

	for x in range(-reach, reach + 1):
		for y in range(-reach, reach + 1):
			for z in range(-reach, reach + 1):
				var cell := center + Vector3i(x, y, z)
				if not cells.has(cell):
					continue
				if cell_center_world(cell).distance_to(world_position) > radius:
					continue
				removed.append(cell)
				if removed.size() >= COLLISION_DESTRUCTION_MAX_CELLS:
					break
			if removed.size() >= COLLISION_DESTRUCTION_MAX_CELLS:
				break
		if removed.size() >= COLLISION_DESTRUCTION_MAX_CELLS:
			break

	if removed.is_empty():
		return 0

	_remove_placeables_at(removed)
	for cell: Vector3i in removed:
		cells.erase(cell)
		store.remove_cell(cell)
		erase_burning_cell(cell)
	topology_dirty = true

	if cells.is_empty():
		move_placeables_to(get_parent())
		detach_ash()
		queue_free()
		return removed.size()

	if stability_enabled:
		_apply_local_stability()

	_rebuild()
	if _fire != null:
		_fire.refresh_visual()
	return removed.size()


# --- Fire ------------------------------------------------------------------

func _ensure_fire_controller() -> WorldFire:
	if _fire != null and is_instance_valid(_fire):
		return _fire
	_fire = WORLD_FIRE.new()
	_fire.name = "SubLevelFireController"
	_fire.setup_host(
		VoxelCellHost.new(self),
		self,
		MAX_BURNING_CELLS,
		_fire_damage_per_tick,
		Callable(self, "_consume_cells")
	)
	_fire.damage_radius = _fire_damage_radius
	add_child(_fire)
	return _fire


func ignite_at_world(world_position: Vector3) -> bool:
	if not fire_enabled:
		return false
	return _ensure_fire_controller().ignite_at_world(world_position)


func ignite_at_hit(world_position: Vector3, normal: Vector3) -> bool:
	if not fire_enabled:
		return false
	return _ensure_fire_controller().ignite_at_hit(world_position, normal)


func ignite_cell(cell: Vector3i) -> bool:
	if not fire_enabled or not has_block(cell):
		return false
	return _ensure_fire_controller().ignite_cell(cell)


func extinguish_all() -> void:
	if _fire != null and is_instance_valid(_fire):
		_fire.extinguish_all()


func erase_burning_cell(cell: Vector3i) -> void:
	if _fire != null and is_instance_valid(_fire):
		_fire.erase_burning_cell(cell)


func extinguish_at_world(world_position: Vector3, radius: float) -> int:
	if _fire == null or not is_instance_valid(_fire):
		return 0
	return _fire.extinguish_at_world(world_position, radius)


func is_burning() -> bool:
	return _fire != null and is_instance_valid(_fire) and _fire.is_burning()


func has_burning_cells() -> bool:
	return is_burning()


func get_fire_controller() -> WorldFire:
	return _fire


func get_fire_damage_radius() -> float:
	return _fire_damage_radius


func get_burning_world_positions() -> Array[Vector3]:
	if _fire == null or not is_instance_valid(_fire):
		return []
	return _fire.get_burning_world_positions()


## Sustained cells are consumed and become ash panels at the bottom of their
## local column. Surface fires on concrete/stone never reach here.
func _consume_cells(removed: Array[Vector3i]) -> void:
	if removed.is_empty():
		return

	_remove_placeables_at(removed)
	for cell: Vector3i in removed:
		cells.erase(cell)
		store.remove_cell(cell)
	topology_dirty = true

	_place_ash_panels(removed)
	store.from_cell_dict(cells)

	if cells.is_empty():
		move_placeables_to(get_parent())
		detach_ash()
		queue_free()
		return

	if stability_enabled:
		_apply_local_stability()

	if cells.is_empty():
		move_placeables_to(get_parent())
		detach_ash()
		queue_free()
		return

	_rebuild()
	if _fire != null and is_instance_valid(_fire):
		_fire.refresh_visual()


func _place_ash_panels(removed: Array[Vector3i]) -> void:
	var ash_item := _fire._ash_panel_item() if _fire != null else -1
	if ash_item < 0:
		return

	var min_y: int = 2147483647
	for cell: Vector3i in cells:
		min_y = mini(min_y, cell.y)
	for cell: Vector3i in removed:
		min_y = mini(min_y, cell.y)
	if min_y == 2147483647:
		return

	var landing: Dictionary = {}
	for cell: Vector3i in removed:
		var probe := cell
		for _index in ASH_SCAN_LIMIT:
			var below := probe + Vector3i.DOWN
			if cells.has(below):
				if not cells.has(probe):
					landing[probe] = true
				break
			if probe.y <= min_y:
				if not cells.has(probe):
					landing[probe] = true
				break
			probe = below

	var columns: Dictionary = {}
	for key: Variant in landing:
		var ash_cell: Vector3i = key
		cells[ash_cell] = {"item": ash_item, "orientation": 0}
		var column := Vector2i(ash_cell.x, ash_cell.z)
		if columns.has(column):
			var existing: Vector3i = columns[column]
			if ash_cell.y < existing.y:
				columns[column] = ash_cell
		else:
			columns[column] = ash_cell

	for key: Variant in columns:
		var bottom: Vector3i = columns[key]
		ASH_SETTLER.compact_cells_column(cells, mesh_library, bottom)


func detach_ash() -> void:
	pass


func world_aabb() -> AABB:
	if cells.is_empty():
		return AABB(global_position, Vector3.ZERO)

	var minimum := Vector3.INF
	var maximum := -Vector3.INF

	for cell: Vector3i in cells:
		var point: Vector3 = cell_center_world(cell)
		minimum = minimum.min(point)
		maximum = maximum.max(point)

	return AABB(minimum, maximum - minimum).grow(block_size.length())


func is_settled() -> bool:
	return (
		linear_velocity.length_squared() < 0.02
		and angular_velocity.length_squared() < 0.04
	)


## Basis columns must line up with the world axes. Moving/rotated sub-levels
## stay physical but cannot be grid-merged until they settle axis-aligned.
func is_axis_aligned(tolerance: float = 0.01) -> bool:
	var world_basis := global_transform.basis

	for axis: Vector3 in [world_basis.x, world_basis.y, world_basis.z]:
		var largest: float = maxf(
			absf(axis.x),
			maxf(absf(axis.y), absf(axis.z))
		)
		if largest < 1.0 - tolerance:
			return false

	return true


## True when every addition is reachable from this body's existing cells by a
## six-neighbour walk through host cells and additions. Host bodies are kept
## connected, so this rejects a merge that would create a disconnected body.
func _additions_connect_to_host(additions: Dictionary) -> bool:
	var keys: Array = additions.keys()
	var start: Vector3i = keys[0]
	var visited: Dictionary = {start: true}
	var stack: Array[Vector3i] = [start]
	var visited_additions: int = 1
	var touches_host: bool = false
	var offsets: Array[Vector3i] = [
		Vector3i.RIGHT,
		Vector3i.LEFT,
		Vector3i.UP,
		Vector3i.DOWN,
		Vector3i.FORWARD,
		Vector3i.BACK,
	]

	while not stack.is_empty():
		var cell: Vector3i = stack.pop_back()

		for offset: Vector3i in offsets:
			var neighbor: Vector3i = cell + offset

			if visited.has(neighbor):
				continue
			if not cells.has(neighbor) and not additions.has(neighbor):
				continue

			visited[neighbor] = true
			stack.append(neighbor)

			if cells.has(neighbor):
				touches_host = true
			elif additions.has(neighbor):
				visited_additions += 1

	return touches_host and visited_additions >= keys.size()


## Welds `other` into this body. Returns the number of cells added; 0 when the
## two grids are not aligned closely enough to merge safely.
func merge_guest(other: SubLevel) -> int:
	if other == null or not is_instance_valid(other):
		return 0
	if not is_axis_aligned() or not other.is_axis_aligned():
		return 0

	var additions: Dictionary = {}

	for cell: Vector3i in other.cells:
		var world: Vector3 = other.cell_center_world(cell)
		var local: Vector3 = to_local(world) / block_size
		var snapped_local := Vector3(
			roundf(local.x),
			roundf(local.y),
			roundf(local.z)
		)

		if (local - snapped_local).length() > 0.25:
			# The grids do not line up; merging would shift blocks.
			return 0

		var host_cell := Vector3i(snapped_local)
		if cells.has(host_cell):
			continue

		var entry: Dictionary = other.cells[cell]
		additions[host_cell] = entry.duplicate()

	if additions.is_empty():
		return 0

	# Welding is a cell merge, not just a physics touch. Two bodies whose AABBs
	# overlap but whose cells are not face-connected must stay separate; merging
	# them would recreate a disconnected body that the manager immediately has
	# to split again (a weld/split loop).
	if not _additions_connect_to_host(additions):
		return 0

	for cell: Vector3i in additions:
		cells[cell] = additions[cell]
	topology_dirty = true

	# Furniture on the welded body follows the host instead of being freed with
	# the guest.
	other.move_placeables_to(self)

	if stability_enabled:
		_apply_local_stability()

	last_edit_at = _now()
	_rebuild()
	return additions.size()


## World cells this sub-level would occupy when docked, or {} when it is not
## axis-aligned / not close enough to the grid / would overlap existing blocks.
## Builds the invisible nav-marker placement for this body's walkable top cells.
## A full marker reports its nav point at the cell top; the slab marker reports
## the cell centre. The closer one approximates the diagonal surface.
func nav_bake_placement(grid: NavGridMap) -> Dictionary:
	var result: Dictionary = {}
	if grid == null or not is_instance_valid(grid) or cells.is_empty():
		return result

	var full_item: int = grid.nav_marker_item(false)
	var low_item: int = grid.nav_marker_item(true)
	if full_item < 0 and low_item < 0:
		return result

	var cell_size: Vector3 = grid.cell_size
	var half_y: float = block_size.y * 0.5
	var low_offset: float = 0.0 if grid.cell_center_y else cell_size.y * 0.5
	var full_offset: float = cell_size.y * 0.5

	for cell: Vector3i in cells:
		if cells.has(cell + Vector3i.UP):
			continue
		var top_world: Vector3 = to_global(
			cell_center_local(cell) + Vector3.UP * half_y
		)
		# A full-block top can sit exactly on the cell boundary. Step just inside
		# the solid cell so the marker belongs to the floor, not the air above it.
		var target: Vector3i = grid.world_to_cell(
			top_world - Vector3.UP * (cell_size.y * 0.01)
		)
		if target.y < grid.min_block_y or target.y > grid.max_block_y:
			continue
		if grid.has_block(target) and not grid.is_nav_marker_cell(target):
			continue

		var center: Vector3 = grid.to_global(grid.map_to_local(target))
		var full_y: float = center.y + full_offset
		var low_y: float = center.y + low_offset
		var full_delta: float = absf(full_y - top_world.y)
		var low_delta: float = absf(low_y - top_world.y)
		var use_low: bool = low_item >= 0 and low_delta < full_delta
		var item: int = low_item if use_low else full_item
		if item < 0:
			item = full_item
		var delta: float = low_delta if use_low else full_delta

		if result.has(target):
			var existing: Dictionary = result[target]
			if float(existing.get("delta", INF)) <= delta:
				continue
		result[target] = {
			"item": item,
			"orientation": 0,
			"delta": delta,
		}
	return result


## Best-effort conversion of every local cell to a world grid cell at the
## body's current transform. Unlike `dock_cells`, this does not require the body
## to be axis-aligned or settled: it snaps each cell centre to the nearest world
## cell, skips occupied cells, and remaps directional orientations to the
## nearest world orientation. Used by the Static Bodifier.
func world_cell_placement(grid: NavGridMap) -> Dictionary:
	var result: Dictionary = {}
	if grid == null or not is_instance_valid(grid) or cells.is_empty():
		return result

	var body_basis := global_transform.basis
	var rotated := not body_basis.is_equal_approx(Basis.IDENTITY)
	var min_y: int = grid.min_block_y
	var max_y: int = grid.max_block_y

	for cell: Vector3i in cells:
		var world := cell_center_world(cell)
		var target: Vector3i = grid.world_to_cell(world)
		if target.y < min_y or target.y > max_y:
			continue
		if grid.has_block(target) or result.has(target):
			continue

		var entry: Dictionary = cells[cell]
		var item: int = int(entry.get("item", -1))
		if item < 0:
			continue

		var orientation: int = int(entry.get("orientation", 0))
		if rotated and orientation != 0:
			orientation = _nearest_world_orientation(
				grid,
				orientation,
				body_basis
			)
		result[target] = {
			"item": item,
			"orientation": orientation,
			"color": int(entry.get("color", -1)),
		}

	return result


func _nearest_world_orientation(
	grid: NavGridMap,
	orientation: int,
	body_basis: Basis
) -> int:
	var local_basis: Basis
	if orientation_provider.is_valid():
		var value: Variant = orientation_provider.call(orientation)
		if value is Basis:
			local_basis = value
		else:
			return 0
	else:
		local_basis = grid.get_orientation_basis(orientation)

	var world_basis := (body_basis * local_basis).orthonormalized()
	var best := 0
	var best_score := -INF
	for index in 24:
		var candidate: Basis = grid.get_orientation_basis(index)
		var score := (
			candidate.x.dot(world_basis.x)
			+ candidate.y.dot(world_basis.y)
			+ candidate.z.dot(world_basis.z)
		)
		if score > best_score:
			best_score = score
			best = index
	return best


func dock_cells(grid: NavGridMap) -> Dictionary:
	if grid == null or cells.is_empty() or not is_axis_aligned():
		return {}

	var result: Dictionary = {}
	var tolerance: float = block_size.length() * 0.2

	for cell: Vector3i in cells:
		var world: Vector3 = cell_center_world(cell)
		var target: Vector3i = grid.world_to_cell(world)
		var center: Vector3 = grid.to_global(grid.map_to_local(target))

		if center.distance_to(world) > tolerance:
			return {}
		if grid.has_block(target) or result.has(target):
			return {}

		result[target] = (cells[cell] as Dictionary).duplicate()

	return result


func _now() -> float:
	return float(Time.get_ticks_msec()) / 1000.0


func _rebuild() -> void:
	store.from_cell_dict(cells)
	_clear_visuals()

	_mesh = _build_mesh()
	if _mesh == null:
		return

	_visual = MeshInstance3D.new()
	_visual.name = "SubLevelVisual"
	_visual.mesh = _mesh
	_visual.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	add_child(_visual)

	_build_collision(_mesh)

	mass = clampf(float(cells.size()) * 0.15, 1.0, 500.0)
	sleeping = false


func _clear_visuals() -> void:
	if is_instance_valid(_visual):
		_visual.free()
	_visual = null

	for shape: Variant in _collision_shapes:
		if is_instance_valid(shape):
			shape.free()
	_collision_shapes.clear()


func _basis_for(orientation: int) -> Basis:
	if orientation_provider.is_valid():
		var value: Variant = orientation_provider.call(orientation)
		if value is Basis:
			return value
	return Basis.IDENTITY


## Builds the moving body's visual mesh via the shared host-agnostic
## VoxelMeshBuilder operating directly on `store: VoxelSectionStore`.
func _build_mesh() -> ArrayMesh:
	return VOXEL_MESH_BUILDER.build_store_mesh(
		store,
		mesh_library,
		block_size,
		orientation_provider,
		ctm_grid
	)


## Greedy 3D box merge over the cells. This keeps a solid wall or floor at a
## handful of convex shapes instead of one per cell.
func _build_collision(mesh: ArrayMesh) -> void:
	var used: Dictionary = {}
	var boxes: Array[AABB] = []

	var sorted_cells: Array[Vector3i] = []
	sorted_cells.assign(cells.keys())
	sorted_cells.sort_custom(
		func(a: Vector3i, b: Vector3i) -> bool:
			if a.y != b.y:
				return a.y < b.y
			if a.z != b.z:
				return a.z < b.z
			return a.x < b.x
	)

	for cell: Vector3i in sorted_cells:
		if used.has(cell):
			continue

		var span_x: int = 0
		while (
			cells.has(cell + Vector3i(span_x + 1, 0, 0))
			and not used.has(cell + Vector3i(span_x + 1, 0, 0))
		):
			span_x += 1

		var span_z: int = 0
		while _slab_free(cell, span_x, 0, span_z + 1, used):
			span_z += 1

		var span_y: int = 0
		while _slab_free(cell, span_x, span_y + 1, span_z, used):
			span_y += 1

		for y in span_y + 1:
			for z in span_z + 1:
				for x in span_x + 1:
					used[cell + Vector3i(x, y, z)] = true

		boxes.append(AABB(
			cell_center_local(cell)
			+ Vector3(span_x, span_y, span_z) * 0.5 * block_size,
			Vector3(span_x + 1, span_y + 1, span_z + 1) * block_size
		))

		if boxes.size() > MAX_COLLISION_SHAPES:
			break

	if boxes.size() > MAX_COLLISION_SHAPES or boxes.is_empty():
		# Too fragmented for individual boxes; one convex hull still collides.
		var hull := mesh.create_convex_shape(true, false)
		if hull != null:
			var shape := CollisionShape3D.new()
			shape.shape = hull
			add_child(shape)
			_collision_shapes.append(shape)
		return

	for box: AABB in boxes:
		var box_shape := BoxShape3D.new()
		box_shape.size = box.size
		var shape := CollisionShape3D.new()
		shape.shape = box_shape
		shape.position = box.position
		# CollisionShape3D must be a direct child of the physics body.
		add_child(shape)
		_collision_shapes.append(shape)


func _slab_free(
	start: Vector3i,
	span_x: int,
	offset_y: int,
	offset_z: int,
	used: Dictionary
) -> bool:
	for z in offset_z + 1:
		for x in span_x + 1:
			var cell := start + Vector3i(x, offset_y, z)
			if not cells.has(cell) or used.has(cell):
				return false
	return true

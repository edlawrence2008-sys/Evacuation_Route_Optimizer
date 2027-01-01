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
## Above this dynamic shape budget, large SubLevels fall back to unified
## full-cell greedy merging so Jolt Physics isn't burdened by 60-128 dynamic
## BoxShape3Ds per RigidBody3D.
const MAX_PARTIAL_COLLISION_SHAPES: int = 32
const STRUCTURAL_STABILITY = preload("res://scripts/world/structural_stability.gd")
const BLOCK_MATERIALS = preload("res://scripts/block_materials.gd")
const COLOR_PALETTE = preload("res://scripts/color_palette_db.gd")
const ASH_SETTLER = preload("res://scripts/world/ash_settler.gd")
const WORLD_FIRE = preload("res://scripts/world/world_fire.gd")
const VOXEL_MESH_BUILDER = preload("res://scripts/world/voxel_mesh_builder.gd")
const VOXEL_LIGHT_ENGINE = preload("res://scripts/world/voxel_light_engine.gd")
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
static var _live_instances: Array[SubLevel] = []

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
## Set when a nav_baked body is edited so SubLevelManager refreshes its AStar3D
## sub-graph automatically after a short debounce.
var nav_dirty: bool = false
var nav_dirty_at: float = 0.0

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

## Per-section visual/mesh/collider maps keyed by Vector3i(cx, sy, cz).
var _section_visuals: Dictionary = {}
var _section_meshes: Dictionary = {}
var _section_colliders: Dictionary = {}
var _pending_sections: Array[Vector3i] = []
var _in_flight_section_jobs: Dictionary = {} # Vector3i -> {"task_id": int, "job": ChunkBuildJob}
var _pending_trimesh_sections: Array[Vector3i] = []
var _pending_dynamic_collision: bool = false
var _needs_amortized_lighting: bool = false
## Monotonic counter bumped whenever cells change; used by SubLevelManager to
## skip unchanged dynamic bodies during rubble nav syncing.
var cell_version: int = 0
var _using_section_chunking: bool = false
var _using_trimesh_collision: bool = false
var _visual_offset: Vector3 = Vector3.ZERO
var _last_rebuilt_sections_count: int = 0
## Local VoxelLightEngine for self-contained interior lighting + cached world sample.
var _local_light_engine: RefCounted = null
var _last_world_light_cell: Vector3i = Vector3i(2147483647, 2147483647, 2147483647)
var _world_light_vec: Vector4 = Vector4(0.0, 0.0, 0.0, 1.0)

## O(1) cached local & world AABB.
var _local_aabb: AABB = AABB()
var _local_aabb_valid: bool = false
var _cached_world_aabb: AABB = AABB()
var _cached_world_xform: Transform3D = Transform3D()
var _cached_world_aabb_valid: bool = false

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
	sync_physics_state()


## Synchronizes physics flags (CCD, contact monitoring, _physics_process) with
## frozen/rule state so permanent frozen buildings cost near-zero CPU/Jolt time.
func sync_physics_state() -> void:
	if freeze:
		continuous_cd = false
		contact_monitor = false
		max_contacts_reported = 0
		set_physics_process(false)
	else:
		continuous_cd = true
		contact_monitor = true
		max_contacts_reported = 8
		set_physics_process(contact_damage_enabled or collision_destruction_enabled)


## Switches a SubLevel between permanent static mode (exact per-section trimesh
## collision, zero dynamic physics cost) and dynamic RigidBody3D mode (greedy
## compound BoxShape3D collision).
func set_static_frozen(enabled: bool) -> void:
	freeze = enabled
	if enabled:
		linear_velocity = Vector3.ZERO
		angular_velocity = Vector3.ZERO
	else:
		sleeping = false
	sync_physics_state()
	if not cells.is_empty() and _using_trimesh_collision != enabled:
		_rebuild_collision_only()


func has_pending_section_builds() -> bool:
	return (
		_needs_amortized_lighting
		or not _pending_sections.is_empty()
		or not _in_flight_section_jobs.is_empty()
		or not _pending_trimesh_sections.is_empty()
		or _pending_dynamic_collision
	)


static func any_aabb_contains_point(world_pos: Vector3, pad: float = 1.5) -> bool:
	if _live_instances.is_empty():
		return false
	for sub: SubLevel in _live_instances:
		if not is_instance_valid(sub) or sub.cells.is_empty():
			continue
		if sub.world_aabb().grow(pad).has_point(world_pos):
			return true
	return false


func _enter_tree() -> void:
	live_count += 1
	if not _live_instances.has(self):
		_live_instances.append(self)
	add_to_group("sublevels")
	sync_physics_state()


func _exit_tree() -> void:
	_cancel_in_flight_section_jobs()
	live_count = maxi(0, live_count - 1)
	_live_instances.erase(self)
	remove_from_group("sublevels")
	if nav_baked and ctm_grid != null and is_instance_valid(ctm_grid):
		if ctm_grid.has_method("unregister_sublevel_nav"):
			ctm_grid.call("unregister_sublevel_nav", self)


func set_cells(
	data: Dictionary,
	apply_stability: bool = true,
	defer_build: bool = false,
	store_already_synced: bool = false
) -> void:
	cells.clear()
	cell_version += 1
	topology_dirty = true
	stability_checked = false
	_invalidate_bounds()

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

	var ash_changed: bool = bool(ASH_SETTLER.settle_cells_columns(cells, mesh_library))
	if not store_already_synced or ash_changed:
		store.from_cell_dict(cells)

	if stability_enabled and apply_stability:
		_apply_local_stability()

	if cells.is_empty():
		move_placeables_to(get_parent())
		queue_free()
		return

	if nav_baked:
		nav_dirty = true
		nav_dirty_at = _now()

	if defer_build and _can_use_section_chunking():
		_queue_all_sections_for_amortized_build()
	else:
		_rebuild(false)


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
func restore_state(state: Dictionary, defer_build: bool = false) -> bool:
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
	var imported_from_store: bool = false
	var raw_sections: Variant = state.get("sections", null)
	if raw_sections is Array and not (raw_sections as Array).is_empty():
		store.import_store(raw_sections as Array)
		data = store.to_cell_dict()
		imported_from_store = true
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
	if nav_baked:
		set_meta("nav_baked", true)
	sync_physics_state()

	set_cells(data, false, defer_build, imported_from_store)

	if not freeze:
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
	_expand_local_aabb(cell)
	cell_version += 1
	topology_dirty = true
	last_edit_at = _now()
	if nav_baked:
		nav_dirty = true
		nav_dirty_at = last_edit_at

	if stability_enabled:
		var shed := _apply_local_stability()
		if not shed.is_empty():
			_invalidate_bounds()
			_rebuild(false)
			return true

	if _using_section_chunking and _can_use_section_chunking():
		_rebuild_dirty_sections(_dirty_sections_for_cell(cell))
	else:
		_rebuild(false)
	return true


func remove_cell(cell: Vector3i) -> bool:
	if not cells.erase(cell):
		return false
	store.remove_cell(cell)
	_invalidate_bounds()
	cell_version += 1
	topology_dirty = true

	last_edit_at = _now()
	if nav_baked:
		nav_dirty = true
		nav_dirty_at = last_edit_at

	if cells.is_empty():
		move_placeables_to(get_parent())
		detach_ash()
		queue_free()
		return true

	if stability_enabled:
		var shed := _apply_local_stability()
		if not shed.is_empty():
			_rebuild(false)
			return true

	if _using_section_chunking and _can_use_section_chunking():
		_rebuild_dirty_sections(_dirty_sections_for_cell(cell))
	else:
		_rebuild(false)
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

	# Boundary ray hits are almost always 1 cell away from an occupied cell.
	# Check the 26-neighbourhood in O(1) before falling back to a full scan.
	var best := Vector3i(2147483647, 2147483647, 2147483647)
	var best_distance: float = INF
	for dx in range(-1, 2):
		for dy in range(-1, 2):
			for dz in range(-1, 2):
				if dx == 0 and dy == 0 and dz == 0:
					continue
				var nb := Vector3i(rounded.x + dx, rounded.y + dy, rounded.z + dz)
				if not cells.has(nb):
					continue
				var d: float = (Vector3(nb) - local).length_squared()
				if d < best_distance:
					best_distance = d
					best = nb
	if best_distance < INF:
		return best

	best = cells.keys()[0]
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


func is_cbm_item(item: int) -> bool:
	return ctm_grid != null and is_instance_valid(ctm_grid) and ctm_grid.is_cbm_item(item)


func set_voxel_light_emitter(
	cell: Vector3i,
	level: int,
	color: Color = Color(1.0, 0.90, 0.72, 1.0)
) -> void:
	if _local_light_engine == null:
		return
	var dirty: Array[Vector2i] = _local_light_engine.call("set_emitter", cell, level, color)
	if not dirty.is_empty():
		_rebuild(false)


func remove_voxel_light_emitter(cell: Vector3i) -> void:
	if _local_light_engine == null:
		return
	var dirty: Array[Vector2i] = _local_light_engine.call("remove_emitter", cell)
	if not dirty.is_empty():
		_rebuild(false)


func _recompute_local_lighting() -> void:
	if (
		ctm_grid == null
		or not is_instance_valid(ctm_grid)
		or not ctm_grid.voxel_lighting_enabled
		or store.cell_count() == 0
	):
		_local_light_engine = null
		return
	if _local_light_engine == null:
		_local_light_engine = VOXEL_LIGHT_ENGINE.new(self)
	var mesher: ChunkMesher = ctm_grid.get_mesher()
	if mesher != null and _local_light_engine.has_method("set_opaque_cube_flags"):
		_local_light_engine.call("set_opaque_cube_flags", mesher._item_opaque_cube_flags)
	var chunk_bounds: Dictionary = {}
	for col: Vector2i in store.get_column_chunks():
		var sys: PackedInt32Array = store.get_column_section_ys(col)
		if sys.is_empty():
			continue
		var min_sy: int = sys[0]
		var max_sy: int = sys[0]
		for sy_i: int in sys:
			min_sy = mini(min_sy, sy_i)
			max_sy = maxi(max_sy, sy_i)
		chunk_bounds[col] = Vector2i(min_sy * 16, max_sy * 16 + 15)
	_local_light_engine.call("precompute_chunks", chunk_bounds)


func _apply_instance_vlight_to(mi: MeshInstance3D) -> void:
	if mi != null and is_instance_valid(mi):
		mi.set_instance_shader_parameter(&"u_instance_vlight", _world_light_vec)


func _apply_instance_vlight_all() -> void:
	if _visual != null:
		_apply_instance_vlight_to(_visual)
	for v: Variant in _section_visuals.values():
		if v is MeshInstance3D:
			_apply_instance_vlight_to(v as MeshInstance3D)


func _update_world_light_sample(force: bool = false) -> void:
	if (
		ctm_grid == null
		or not is_instance_valid(ctm_grid)
		or not ctm_grid.voxel_lighting_enabled
		or not is_inside_tree()
	):
		return
	var center_w: Vector3 = world_aabb().get_center()
	var wcell: Vector3i = ctm_grid.local_to_map(ctm_grid.to_local(center_w))
	if not force and wcell == _last_world_light_cell:
		return
	_last_world_light_cell = wcell
	var eng: RefCounted = ctm_grid.get_light_engine()
	if eng == null:
		return
	var rgba: Vector4i = eng.call("get_light_rgba", wcell)
	var next_vec := Vector4(
		float(rgba.x) / 15.0,
		float(rgba.y) / 15.0,
		float(rgba.z) / 15.0,
		float(rgba.w) / 15.0
	)
	if force or not next_vec.is_equal_approx(_world_light_vec):
		_world_light_vec = next_vec
		_apply_instance_vlight_all()


func _physics_process(delta: float) -> void:
	_update_world_light_sample()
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
	_invalidate_bounds()
	topology_dirty = true
	if nav_baked:
		nav_dirty = true
		nav_dirty_at = _now()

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
	_invalidate_bounds()
	topology_dirty = true
	if nav_baked:
		nav_dirty = true
		nav_dirty_at = _now()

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


func _invalidate_bounds() -> void:
	_local_aabb_valid = false
	_cached_world_aabb_valid = false


func _expand_local_aabb(cell: Vector3i) -> void:
	_cached_world_aabb_valid = false
	var pt: Vector3 = cell_center_local(cell)
	if not _local_aabb_valid:
		if cells.size() <= 1:
			_local_aabb = AABB(pt, Vector3.ZERO)
			_local_aabb_valid = true
		return
	var mn: Vector3 = _local_aabb.position.min(pt)
	var mx: Vector3 = _local_aabb.end.max(pt)
	_local_aabb = AABB(mn, mx - mn)


func _ensure_local_aabb() -> void:
	if _local_aabb_valid:
		return
	if cells.is_empty():
		_local_aabb = AABB()
		_local_aabb_valid = true
		return
	var mn := Vector3.INF
	var mx := -Vector3.INF
	for cell: Vector3i in cells:
		var pt: Vector3 = cell_center_local(cell)
		mn = mn.min(pt)
		mx = mx.max(pt)
	_local_aabb = AABB(mn, mx - mn)
	_local_aabb_valid = true


func world_aabb() -> AABB:
	if cells.is_empty():
		return AABB(global_position, Vector3.ZERO)

	_ensure_local_aabb()
	var xform: Transform3D = global_transform
	if _cached_world_aabb_valid and xform == _cached_world_xform:
		return _cached_world_aabb

	var p0: Vector3 = _local_aabb.position
	var p1: Vector3 = _local_aabb.end
	var minimum := Vector3.INF
	var maximum := -Vector3.INF
	for ix in 2:
		var cx: float = p0.x if ix == 0 else p1.x
		for iy in 2:
			var cy: float = p0.y if iy == 0 else p1.y
			for iz in 2:
				var cz: float = p0.z if iz == 0 else p1.z
				var world_pt: Vector3 = xform * Vector3(cx, cy, cz)
				minimum = minimum.min(world_pt)
				maximum = maximum.max(world_pt)

	var result := AABB(minimum, maximum - minimum).grow(block_size.length())
	_cached_world_xform = xform
	_cached_world_aabb = result
	_cached_world_aabb_valid = true
	return result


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
	_invalidate_bounds()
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


func _can_use_section_chunking() -> bool:
	return (
		ctm_grid != null
		and is_instance_valid(ctm_grid)
		and ctm_grid.get_mesher() != null
	)


func _section_key_for_cell(cell: Vector3i) -> Vector3i:
	var col: Vector2i = VoxelSectionStore.column_of(cell)
	return Vector3i(col.x, VoxelSectionStore.section_y(cell.y), col.y)


func _collect_store_sections() -> Array[Vector3i]:
	var keys: Array[Vector3i] = []
	for col: Vector2i in store.get_column_chunks():
		for sy: int in store.get_column_section_ys(col):
			keys.append(Vector3i(col.x, sy, col.y))
	return keys


func _dirty_sections_for_cell(cell: Vector3i) -> Array[Vector3i]:
	var base: Vector3i = _section_key_for_cell(cell)
	var dirty: Dictionary = {base: true}
	var lx: int = posmod(cell.x, 16)
	var ly: int = posmod(cell.y, 16)
	var lz: int = posmod(cell.z, 16)
	var dx_list: Array[int] = [0]
	var dy_list: Array[int] = [0]
	var dz_list: Array[int] = [0]
	if lx == 0:
		dx_list.append(-1)
	elif lx == 15:
		dx_list.append(1)
	if ly == 0:
		dy_list.append(-1)
	elif ly == 15:
		dy_list.append(1)
	if lz == 0:
		dz_list.append(-1)
	elif lz == 15:
		dz_list.append(1)
	for dx: int in dx_list:
		for dy: int in dy_list:
			for dz: int in dz_list:
				if dx == 0 and dy == 0 and dz == 0:
					continue
				var nk := Vector3i(base.x + dx, base.y + dy, base.z + dz)
				if _section_visuals.has(nk) or store.has_column(Vector2i(nk.x, nk.z)):
					dirty[nk] = true
	var out: Array[Vector3i] = []
	out.assign(dirty.keys())
	return out


func _section_visibility_range() -> float:
	if ctm_grid == null or not is_instance_valid(ctm_grid):
		return 0.0
	var mesher: ChunkMesher = ctm_grid.get_mesher()
	if mesher == null:
		return 0.0
	if "chunk_radius" in mesher:
		var cr: int = int(mesher.get("chunk_radius"))
		if cr > 0:
			return float(cr + 2) * 16.0 * maxf(block_size.x, block_size.z)
	return 0.0


func _queue_all_sections_for_amortized_build() -> void:
	_clear_visuals()
	_using_section_chunking = true
	_using_trimesh_collision = freeze
	_visual_offset = -block_size * 0.5
	_pending_sections = _collect_store_sections()
	_pending_trimesh_sections.clear()
	_pending_dynamic_collision = not freeze
	_needs_amortized_lighting = (
		ctm_grid != null
		and is_instance_valid(ctm_grid)
		and ctm_grid.voxel_lighting_enabled
		and store.cell_count() > 0
	)
	mass = clampf(float(cells.size()) * 0.15, 1.0, 500.0)
	if not freeze:
		sleeping = false


func _cancel_in_flight_section_jobs() -> void:
	if _in_flight_section_jobs.is_empty():
		return
	for sec_key: Variant in _in_flight_section_jobs.keys():
		var entry: Dictionary = _in_flight_section_jobs[sec_key]
		var task_id: int = int(entry.get("task_id", -1))
		if task_id >= 0:
			WorkerThreadPool.wait_for_task_completion(task_id)
	_in_flight_section_jobs.clear()


func _attach_section_visual(
	sec_key: Vector3i,
	sec_mesh: ArrayMesh,
	vis_range: float,
	defer_trimesh: bool = false
) -> void:
	if _section_visuals.has(sec_key):
		var old_vis: Variant = _section_visuals[sec_key]
		if is_instance_valid(old_vis):
			(old_vis as Node).free()
		_section_visuals.erase(sec_key)
	_section_meshes.erase(sec_key)
	if _section_colliders.has(sec_key):
		var old_col: Variant = _section_colliders[sec_key]
		if is_instance_valid(old_col):
			(old_col as Node).free()
		_section_colliders.erase(sec_key)

	if sec_mesh == null:
		return

	var mi := MeshInstance3D.new()
	mi.name = "SubLevelSec_%d_%d_%d" % [sec_key.x, sec_key.y, sec_key.z]
	mi.mesh = sec_mesh
	mi.position = _visual_offset
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	if vis_range > 0.0:
		mi.visibility_range_end = vis_range
	add_child(mi)
	_apply_instance_vlight_to(mi)
	_section_visuals[sec_key] = mi
	_section_meshes[sec_key] = sec_mesh

	if _using_trimesh_collision:
		if defer_trimesh:
			if not _pending_trimesh_sections.has(sec_key):
				_pending_trimesh_sections.append(sec_key)
		else:
			_build_section_trimesh_collider(sec_key, sec_mesh)


func _build_section_trimesh_collider(sec_key: Vector3i, sec_mesh: ArrayMesh) -> void:
	if sec_mesh == null:
		return
	if _section_colliders.has(sec_key):
		var old_col: Variant = _section_colliders[sec_key]
		if is_instance_valid(old_col):
			(old_col as Node).free()
		_section_colliders.erase(sec_key)
	var tri: ConcavePolygonShape3D = sec_mesh.create_trimesh_shape()
	if tri != null:
		var cs := CollisionShape3D.new()
		cs.name = "SubLevelCol_%d_%d_%d" % [sec_key.x, sec_key.y, sec_key.z]
		cs.shape = tri
		cs.position = _visual_offset
		add_child(cs)
		_section_colliders[sec_key] = cs


## Builds pending sections asynchronously on WorkerThreadPool and defers both
## trimesh and dynamic collision creation across frames within `budget_usec`.
## Returns true once all visual sections and colliders are complete.
func step_amortized_build(budget_usec: int = 4000, max_workers: int = 4) -> bool:
	if not has_pending_section_builds():
		return true
	if not _can_use_section_chunking():
		_cancel_in_flight_section_jobs()
		_pending_sections.clear()
		_pending_trimesh_sections.clear()
		_pending_dynamic_collision = false
		_needs_amortized_lighting = false
		_rebuild(false)
		return true

	var start: int = Time.get_ticks_usec()
	var mesher: ChunkMesher = ctm_grid.get_mesher()
	var use_ao: bool = ctm_grid.baked_ao_enabled
	var vis_range: float = _section_visibility_range()
	var did_work: bool = false

	# Step 0: Ensure local voxel lighting matches synchronous builds before meshing.
	if _needs_amortized_lighting:
		_needs_amortized_lighting = false
		_recompute_local_lighting()
		_update_world_light_sample(true)
		did_work = true
		if Time.get_ticks_usec() - start >= budget_usec:
			return false

	# Step 1: Drain completed worker jobs and commit ArrayMeshes (deferring trimesh).
	if not _in_flight_section_jobs.is_empty():
		var completed_keys: Array[Vector3i] = []
		for sec_key: Vector3i in _in_flight_section_jobs.keys():
			var entry: Dictionary = _in_flight_section_jobs[sec_key]
			var task_id: int = int(entry.get("task_id", -1))
			if task_id >= 0 and WorkerThreadPool.is_task_completed(task_id):
				completed_keys.append(sec_key)
		for sec_key: Vector3i in completed_keys:
			var entry: Dictionary = _in_flight_section_jobs[sec_key]
			var task_id: int = int(entry.get("task_id", -1))
			var job = entry.get("job")
			if task_id >= 0:
				WorkerThreadPool.wait_for_task_completion(task_id)
			_in_flight_section_jobs.erase(sec_key)
			var sec_mesh: ArrayMesh = mesher.commit_store_section_job(job, Vector3.ZERO)
			_attach_section_visual(sec_key, sec_mesh, vis_range, true)
			did_work = true
			if Time.get_ticks_usec() - start >= budget_usec:
				return false

	# Step 2: Prepare snapshots on main thread and dispatch to WorkerThreadPool.
	while (
		not _pending_sections.is_empty()
		and _in_flight_section_jobs.size() < maxi(1, max_workers)
	):
		if Time.get_ticks_usec() - start >= budget_usec:
			return false
		var sec_key: Vector3i = _pending_sections.pop_back()
		var job = mesher.prepare_store_section_job(
			store,
			sec_key,
			use_ao,
			_local_light_engine
		)
		if job == null:
			continue
		var task_id: int = WorkerThreadPool.add_task(
			ChunkMesher.execute_store_section_job.bind(job),
			false,
			"SubLevelSec_%d_%d_%d" % [sec_key.x, sec_key.y, sec_key.z]
		)
		_in_flight_section_jobs[sec_key] = {
			"task_id": task_id,
			"job": job,
		}
		did_work = true

	# Step 3: Drain deferred trimesh colliders for frozen SubLevels within budget.
	while not _pending_trimesh_sections.is_empty():
		if Time.get_ticks_usec() - start >= budget_usec:
			return false
		var sec_key: Vector3i = _pending_trimesh_sections.pop_back()
		var sec_mesh: ArrayMesh = _section_meshes.get(sec_key, null) as ArrayMesh
		if sec_mesh != null:
			_build_section_trimesh_collider(sec_key, sec_mesh)
			did_work = true

	# Step 4: Finalize primary visual ref and run dynamic collision on its own frame.
	if _pending_sections.is_empty() and _in_flight_section_jobs.is_empty() and _pending_trimesh_sections.is_empty():
		_sync_primary_visual_ref()
		if _pending_dynamic_collision:
			if did_work:
				return false
			_pending_dynamic_collision = false
			if not freeze:
				_build_dynamic_collision_all()
		return true

	return false


func _rebuild_section_node(
	sec_key: Vector3i,
	mesher: ChunkMesher,
	use_ao: bool,
	vis_range: float
) -> void:
	var sec_mesh: ArrayMesh = mesher.build_store_section_mesh(
		store,
		sec_key,
		Vector3.ZERO,
		use_ao,
		_local_light_engine
	)
	_attach_section_visual(sec_key, sec_mesh, vis_range, false)


func _sync_primary_visual_ref() -> void:
	_visual = null
	_mesh = null
	for k: Variant in _section_visuals:
		var v: Variant = _section_visuals[k]
		if is_instance_valid(v):
			_visual = v as MeshInstance3D
			_mesh = _section_meshes.get(k, null) as ArrayMesh
			break


func _rebuild_dirty_sections(dirty_keys: Array[Vector3i]) -> void:
	var mesher: ChunkMesher = ctm_grid.get_mesher()
	var use_ao: bool = ctm_grid.baked_ao_enabled
	var vis_range: float = _section_visibility_range()
	_using_trimesh_collision = freeze
	_last_rebuilt_sections_count = 0
	for sec_key: Vector3i in dirty_keys:
		_rebuild_section_node(sec_key, mesher, use_ao, vis_range)
		_last_rebuilt_sections_count += 1
	_sync_primary_visual_ref()
	if not _using_trimesh_collision:
		_clear_dynamic_collision_shapes()
		_build_dynamic_collision_all()
	mass = clampf(float(cells.size()) * 0.15, 1.0, 500.0)
	if not freeze:
		sleeping = false


func _rebuild_collision_only() -> void:
	_using_trimesh_collision = freeze
	_clear_dynamic_collision_shapes()
	_clear_section_colliders()

	if _using_trimesh_collision:
		if _using_section_chunking and not _section_meshes.is_empty():
			for sec_key: Variant in _section_meshes:
				var sec_mesh: ArrayMesh = _section_meshes[sec_key] as ArrayMesh
				if sec_mesh == null:
					continue
				var tri: ConcavePolygonShape3D = sec_mesh.create_trimesh_shape()
				if tri != null:
					var cs := CollisionShape3D.new()
					cs.shape = tri
					cs.position = _visual_offset
					add_child(cs)
					_section_colliders[sec_key] = cs
		elif _mesh != null:
			var tri: ConcavePolygonShape3D = _mesh.create_trimesh_shape()
			if tri != null:
				var cs := CollisionShape3D.new()
				cs.shape = tri
				cs.position = _visual_offset
				add_child(cs)
				_collision_shapes.append(cs)
	else:
		_build_dynamic_collision_all()


func _build_dynamic_collision_all() -> void:
	var fallback_mesh: ArrayMesh = _mesh
	if fallback_mesh == null and not _section_meshes.is_empty():
		for k: Variant in _section_meshes:
			fallback_mesh = _section_meshes[k] as ArrayMesh
			if fallback_mesh != null:
				break
	_build_collision(fallback_mesh, _visual_offset)


func _rebuild(sync_store: bool = true) -> void:
	if sync_store or store.cell_count() != cells.size():
		store.from_cell_dict(cells)
	_recompute_local_lighting()
	_clear_visuals()
	_pending_sections.clear()
	_pending_trimesh_sections.clear()
	_pending_dynamic_collision = false
	_needs_amortized_lighting = false
	_using_trimesh_collision = freeze

	if _can_use_section_chunking():
		_using_section_chunking = true
		_visual_offset = -block_size * 0.5
		var mesher: ChunkMesher = ctm_grid.get_mesher()
		var use_ao: bool = ctm_grid.baked_ao_enabled
		var vis_range: float = _section_visibility_range()
		var sections: Array[Vector3i] = _collect_store_sections()
		_last_rebuilt_sections_count = sections.size()
		for sec_key: Vector3i in sections:
			_rebuild_section_node(sec_key, mesher, use_ao, vis_range)
		_sync_primary_visual_ref()
		_update_world_light_sample(true)
		if not _using_trimesh_collision:
			_build_dynamic_collision_all()
		mass = clampf(float(cells.size()) * 0.15, 1.0, 500.0)
		if not freeze:
			sleeping = false
		return

	_using_section_chunking = false
	var visual_offset := Vector3.ZERO
	_mesh = _build_mesh()
	if _mesh == null:
		return
	if _mesh.has_meta(&"sublevel_visual_offset"):
		visual_offset = _mesh.get_meta(&"sublevel_visual_offset")
	_visual_offset = visual_offset

	_visual = MeshInstance3D.new()
	_visual.name = "SubLevelVisual"
	_visual.mesh = _mesh
	_visual.position = visual_offset
	_visual.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	add_child(_visual)
	_update_world_light_sample(true)
	_last_rebuilt_sections_count = 1

	if _using_trimesh_collision:
		var tri: ConcavePolygonShape3D = _mesh.create_trimesh_shape()
		if tri != null:
			var cs := CollisionShape3D.new()
			cs.shape = tri
			cs.position = visual_offset
			add_child(cs)
			_collision_shapes.append(cs)
	else:
		_build_collision(_mesh, visual_offset)

	mass = clampf(float(cells.size()) * 0.15, 1.0, 500.0)
	if not freeze:
		sleeping = false


func _clear_dynamic_collision_shapes() -> void:
	for shape: Variant in _collision_shapes:
		if is_instance_valid(shape):
			shape.free()
	_collision_shapes.clear()


func _clear_section_colliders() -> void:
	for k: Variant in _section_colliders:
		var col: Variant = _section_colliders[k]
		if is_instance_valid(col):
			(col as Node).free()
	_section_colliders.clear()


func _clear_visuals() -> void:
	_cancel_in_flight_section_jobs()
	_pending_trimesh_sections.clear()
	for k: Variant in _section_visuals:
		var vis: Variant = _section_visuals[k]
		if is_instance_valid(vis):
			(vis as Node).free()
	_section_visuals.clear()
	_section_meshes.clear()
	_clear_section_colliders()

	if is_instance_valid(_visual):
		_visual.free()
	_visual = null

	_clear_dynamic_collision_shapes()


func _basis_for(orientation: int) -> Basis:
	if orientation_provider.is_valid():
		var value: Variant = orientation_provider.call(orientation)
		if value is Basis:
			return value
	return Basis.IDENTITY


## Builds the moving body's visual mesh. Routes through ChunkMesher whenever the
## owning NavGridMap has an active mesher so UVs, colorbase tinting, CTM, CBM,
## overlays, AO, and Texture2DArray batching stay 100% identical to real chunks.
## Falls back to the standalone VoxelMeshBuilder when no ChunkMesher is present.
func _build_mesh() -> ArrayMesh:
	if ctm_grid != null and is_instance_valid(ctm_grid):
		var mesher: ChunkMesher = ctm_grid.get_mesher()
		if mesher != null:
			var use_ao: bool = ctm_grid.baked_ao_enabled and cells.size() <= 512
			var unified: ArrayMesh = mesher.build_store_mesh(
				store,
				Vector3.ZERO,
				use_ao,
				_local_light_engine
			)
			if unified != null:
				unified.set_meta(&"sublevel_visual_offset", -block_size * 0.5)
				return unified
	return VOXEL_MESH_BUILDER.build_store_mesh(
		store,
		mesh_library,
		block_size,
		orientation_provider,
		ctm_grid
	)


## Greedy 3D box merge over full-cube cells, plus accurate oriented AABB boxes
## for partial blocks (slabs, panels, overlays, stairs) so physics and aiming
## raycasts land on the actual visible surfaces. On large structures where
## per-partial-block splitting would exceed MAX_PARTIAL_COLLISION_SHAPES, falls
## back to a unified greedy pass so Jolt Physics keeps a low dynamic shape count.
func _build_collision(mesh: ArrayMesh, visual_offset: Vector3 = Vector3.ZERO) -> void:
	var mesher: ChunkMesher = (
		ctm_grid.get_mesher()
		if ctm_grid != null and is_instance_valid(ctm_grid)
		else null
	)
	var full_cells: Dictionary = {}
	## (item << 5 | orient) -> { "cells": Dictionary, "bounds": AABB }
	var partial_groups: Dictionary = {}
	var col_cache: Dictionary = {}

	for cell: Vector3i in cells:
		var entry: Dictionary = cells[cell]
		var item: int = int(entry.get("item", -1))
		var orient: int = int(entry.get("orientation", 0))
		var key: int = (item << 5) | (orient & 31)
		var col_info: Dictionary
		if col_cache.has(key):
			col_info = col_cache[key]
		else:
			if mesher != null:
				col_info = mesher.get_item_collision_aabb(item, orient)
			else:
				var is_f: bool = VOXEL_MESH_BUILDER.is_full_block_item(mesh_library, item)
				var b := AABB(-block_size * 0.5, block_size)
				if not is_f and mesh_library != null and item >= 0:
					var item_mesh: Mesh = mesh_library.get_item_mesh(item)
					if item_mesh != null:
						var raw_b: AABB = mesh_library.get_item_mesh_transform(item) * item_mesh.get_aabb()
						b = Transform3D(_basis_for(orient), Vector3.ZERO) * raw_b
				col_info = {"is_full_cube": is_f, "bounds": b}
			col_cache[key] = col_info

		if bool(col_info.get("is_full_cube", false)):
			full_cells[cell] = true
		else:
			if not partial_groups.has(key):
				var bounds: AABB = col_info.get("bounds", AABB(-block_size * 0.5, block_size))
				if bounds.size.length_squared() <= 0.0001:
					bounds = AABB(-block_size * 0.5, block_size)
				partial_groups[key] = {"cells": {}, "bounds": bounds}
			(partial_groups[key]["cells"] as Dictionary)[cell] = true

	var boxes: Array[AABB] = []
	var shape_limit: int = (
		MAX_PARTIAL_COLLISION_SHAPES
		if (cells.size() > 256 and not partial_groups.is_empty())
		else MAX_COLLISION_SHAPES
	)
	_greedy_merge_box_cells(full_cells, AABB(-block_size * 0.5, block_size), boxes, shape_limit)

	if boxes.size() <= shape_limit:
		for key_var: Variant in partial_groups:
			var pgroup: Dictionary = partial_groups[key_var]
			_greedy_merge_box_cells(
				pgroup["cells"] as Dictionary,
				pgroup["bounds"] as AABB,
				boxes,
				shape_limit
			)
			if boxes.size() > shape_limit:
				break

	# If partial-block fragmentation exceeded the dynamic budget on a large
	# SubLevel, retry with a unified greedy merge across all cells to keep
	# Jolt Physics shape counts low before ever falling back to a convex hull.
	if boxes.size() > shape_limit and shape_limit < MAX_COLLISION_SHAPES:
		boxes.clear()
		_greedy_merge_box_cells(cells, AABB(-block_size * 0.5, block_size), boxes, MAX_COLLISION_SHAPES)

	if boxes.size() > MAX_COLLISION_SHAPES or boxes.is_empty():
		# Too fragmented for individual boxes; build convex hull(s) per section
		# when chunked so multi-section dynamic bodies keep all sections solid.
		if _using_section_chunking and not _section_meshes.is_empty():
			for k: Variant in _section_meshes:
				var sm: ArrayMesh = _section_meshes[k] as ArrayMesh
				if sm == null:
					continue
				var shull := sm.create_convex_shape(true, false)
				if shull != null:
					var shape := CollisionShape3D.new()
					shape.shape = shull
					shape.position = visual_offset
					add_child(shape)
					_collision_shapes.append(shape)
		elif mesh != null:
			var hull := mesh.create_convex_shape(true, false)
			if hull != null:
				var shape := CollisionShape3D.new()
				shape.shape = hull
				shape.position = visual_offset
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


func _greedy_merge_box_cells(
	source_cells: Dictionary,
	cell_bounds: AABB,
	out_boxes: Array[AABB],
	max_shapes: int = MAX_COLLISION_SHAPES
) -> void:
	if source_cells.is_empty() or out_boxes.size() > max_shapes:
		return

	var used: Dictionary = {}
	var sorted_cells: Array[Vector3i] = []
	sorted_cells.assign(source_cells.keys())
	# Native C++ Vector3i sort (x, y, z) avoids O(N log N) GDScript lambdas.
	sorted_cells.sort()

	var full_x: bool = cell_bounds.size.x >= block_size.x - 0.02
	var full_y: bool = cell_bounds.size.y >= block_size.y - 0.02
	var full_z: bool = cell_bounds.size.z >= block_size.z - 0.02
	var base_center: Vector3 = cell_bounds.get_center()
	var base_size := Vector3(
		maxf(cell_bounds.size.x, 0.05),
		maxf(cell_bounds.size.y, 0.05),
		maxf(cell_bounds.size.z, 0.05)
	)

	for cell: Vector3i in sorted_cells:
		if used.has(cell):
			continue

		# Match native Vector3i sort order (x, y, z): expand Z, then Y, then X
		# so horizontal floors, vertical walls, and solid volumes collapse into
		# minimal boxes without O(N log N) GDScript sort lambdas.
		var span_z: int = 0
		if full_z:
			while (
				source_cells.has(cell + Vector3i(0, 0, span_z + 1))
				and not used.has(cell + Vector3i(0, 0, span_z + 1))
			):
				span_z += 1

		var span_y: int = 0
		if full_y:
			while _strip_z_free_in(source_cells, cell, 0, span_y + 1, span_z, used):
				span_y += 1

		var span_x: int = 0
		if full_x:
			while _slab_yz_free_in(source_cells, cell, span_x + 1, span_y, span_z, used):
				span_x += 1

		for x in span_x + 1:
			for y in span_y + 1:
				for z in span_z + 1:
					used[cell + Vector3i(x, y, z)] = true

		var box_pos: Vector3 = (
			cell_center_local(cell)
			+ base_center
			+ Vector3(span_x, span_y, span_z) * 0.5 * block_size
		)
		var box_size := Vector3(
			base_size.x + float(span_x) * block_size.x,
			base_size.y + float(span_y) * block_size.y,
			base_size.z + float(span_z) * block_size.z
		)
		out_boxes.append(AABB(box_pos, box_size))

		if out_boxes.size() > max_shapes:
			break


func _strip_z_free_in(
	source_cells: Dictionary,
	start: Vector3i,
	offset_x: int,
	offset_y: int,
	span_z: int,
	used: Dictionary
) -> bool:
	for z in span_z + 1:
		var cell := start + Vector3i(offset_x, offset_y, z)
		if not source_cells.has(cell) or used.has(cell):
			return false
	return true


func _slab_yz_free_in(
	source_cells: Dictionary,
	start: Vector3i,
	offset_x: int,
	span_y: int,
	span_z: int,
	used: Dictionary
) -> bool:
	for y in span_y + 1:
		for z in span_z + 1:
			var cell := start + Vector3i(offset_x, y, z)
			if not source_cells.has(cell) or used.has(cell):
				return false
	return true

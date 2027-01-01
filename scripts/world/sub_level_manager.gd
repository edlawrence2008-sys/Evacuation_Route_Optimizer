class_name SubLevelManager
extends Node

## Owns the moving sub-level bodies and decides when they connect:
##   - two settled, touching sub-levels weld into one body;
##   - when `auto_dock_sublevels` is on, a settled sub-level that is axis-aligned
##     and touching the world becomes normal world blocks again.
##
## Welding and docking are grid merges, so they need both grids to line up; a
## rotated body keeps colliding physically but is left alone until it settles.

const SUB_LEVEL = preload("res://scripts/world/sub_level.gd")

const CHECK_INTERVAL: float = 0.25
const WELD_SETTLE: float = 0.5
const DOCK_SETTLE: float = 1.5
## A newly spawned/loaded body gets one ground-backed stability check after it
## has been at rest this long.
const STABILITY_SETTLE: float = 0.6
const NAV_EDIT_DEBOUNCE: float = 0.15
const RESTORE_BUDGET_USEC: int = 4000
const RESTORE_BUDGET_USEC_THROTTLED: int = 1000

var grid: NavGridMap = null
var host: Node3D = null
var auto_dock: bool = false
var sublevels: Array = []

var _check_accum: float = 0.0
var _pending_state_restores: Array = [] # {"node": SubLevel, "state": Dictionary}
var _pending_nav_bakes: Array[SubLevel] = []
var _pending_nav_cache_dirty: bool = false
## Instance ID -> {"xform": Transform3D, "version": int, "cells": Array[Vector3i]}
var _rubble_sync_cache: Dictionary = {}


## Emitted after the Static Bodifier turns a sub-level into world cells.
signal staticified(cell_count: int)


func setup(grid_ref: NavGridMap, host_node: Node3D) -> void:
	grid = grid_ref
	host = host_node


func spawn(
	world_cells: Array,
	items: Dictionary,
	orientations: Dictionary,
	colors: Dictionary = {}
) -> SubLevel:
	if grid == null or host == null or world_cells.is_empty():
		return null

	var sum := Vector3i.ZERO
	for cell_value: Variant in world_cells:
		sum += Vector3i(cell_value)

	var count: int = world_cells.size()
	var origin := Vector3i(
		roundi(float(sum.x) / float(count)),
		roundi(float(sum.y) / float(count)),
		roundi(float(sum.z) / float(count))
	)

	var local_cells: Dictionary = {}
	for cell_value: Variant in world_cells:
		var cell := Vector3i(cell_value)
		var item: int = int(items.get(cell, -1))
		if item < 0:
			continue
		local_cells[cell - origin] = {
			"item": item,
			"orientation": int(orientations.get(cell, 0)),
			"color": int(colors.get(cell, -1)),
		}

	if local_cells.is_empty():
		return null

	var node := SUB_LEVEL.new()
	node.name = "SubLevel"
	node.configure(
		grid.mesh_library,
		grid.cell_size,
		origin,
		Callable(grid, "get_orientation_basis")
	)
	node.ctm_grid = grid
	_apply_grid_rules(node)
	node.shed_callback = Callable(
		self,
		"_shed_sublevel_cells"
	).bind(node)
	host.add_child(node)
	node.global_position = grid.to_global(grid.map_to_local(origin))
	node.set_cells(local_cells, false)
	sublevels.append(node)
	return node


func _apply_grid_rules(node: SubLevel) -> void:
	if grid == null or node == null:
		return
	if "sublevel_stability_enabled" in grid:
		node.stability_enabled = bool(grid.sublevel_stability_enabled)
	if "sublevel_contact_damage_enabled" in grid:
		node.contact_damage_enabled = bool(
			grid.sublevel_contact_damage_enabled
		)
	if "sublevel_contact_damage_scale" in grid:
		node.contact_damage_scale = float(
			grid.sublevel_contact_damage_scale
		)
	if "sublevel_collision_destruction_enabled" in grid:
		node.collision_destruction_enabled = bool(
			grid.sublevel_collision_destruction_enabled
		)
	if "sublevel_collision_destruction_radius" in grid:
		node.collision_destruction_radius = float(
			grid.sublevel_collision_destruction_radius
		)
	if "sublevel_fire_enabled" in grid:
		node.fire_enabled = bool(grid.sublevel_fire_enabled)
		if not node.fire_enabled and node.is_burning():
			node.extinguish_all()
	node.sync_physics_state()


## Pushes the current grid rules onto live bodies after a settings change.
func apply_grid_rules() -> void:
	_prune()
	for node: Variant in sublevels.duplicate():
		if not is_instance_valid(node):
			continue
		_apply_grid_rules(node)
		if node.stability_enabled:
			node.apply_stability_now()


## Snapshots every live body. The array order is stable within a save so
## attached placeables can refer back to their host by index.
func serialize_all() -> Array:
	_prune()
	var result: Array = []

	for node: Variant in sublevels:
		if is_instance_valid(node):
			result.append(node.serialize_state())

	return result


## Replaces the live bodies with a serialized array. Returns how many were
## restored; malformed entries are skipped. When `amortized` is true, section
## meshes and colliders are built incrementally across frames in `_process()`.
func restore_all(entries: Array, amortized: bool = false) -> int:
	clear_all()

	if grid == null or not is_instance_valid(grid) or host == null:
		return 0

	for value: Variant in entries:
		if not value is Dictionary:
			continue

		var state: Dictionary = value
		var node := SUB_LEVEL.new()
		node.name = "SubLevel"
		node.configure(
			grid.mesh_library,
			grid.cell_size,
			Vector3i.ZERO,
			Callable(grid, "get_orientation_basis")
		)
		node.ctm_grid = grid
		_apply_grid_rules(node)
		node.shed_callback = Callable(
			self,
			"_shed_sublevel_cells"
		).bind(node)
		host.add_child(node)

		if amortized:
			# Keep the node in `sublevels` immediately so SaveManager can reparent
			# placeables by index, while deferring store unpacking/set_cells across frames.
			sublevels.append(node)
			_pending_state_restores.append({"node": node, "state": state})
			continue

		if not node.restore_state(state, false):
			node.queue_free()
			continue

		_finalize_restored_nav(node, false)
		sublevels.append(node)

	return sublevels.size()


func _finalize_restored_nav(node: SubLevel, queue_register: bool) -> void:
	if node == null or not is_instance_valid(node) or not node.nav_baked:
		return
	if not node.nav_marker_cells.is_empty():
		var legacy_remove: Array[Vector3i] = []
		for cell: Vector3i in node.nav_marker_cells:
			if grid.is_nav_marker_cell(cell):
				legacy_remove.append(cell)
		if not legacy_remove.is_empty():
			grid.remove_blocks(legacy_remove)
		node.nav_marker_cells.clear()
	if queue_register:
		_pending_nav_bakes.append(node)
	else:
		grid.register_sublevel_nav(node)


## Stability shed: turn removed local cells into a new free rigid sub-level.
func _shed_sublevel_cells(
	_removed_cells: Array,
	removed_data: Dictionary,
	source: SubLevel
) -> void:
	if (
		grid == null
		or host == null
		or source == null
		or not is_instance_valid(source)
		or removed_data.is_empty()
	):
		return

	var node := SUB_LEVEL.new()
	node.name = "SubLevel"
	node.configure(
		grid.mesh_library,
		grid.cell_size,
		Vector3i.ZERO,
		Callable(grid, "get_orientation_basis")
	)
	node.ctm_grid = grid
	_apply_grid_rules(node)
	# Shed pieces are already the unstable fragment; let them exist as free
	# bodies instead of immediately shedding again.
	node.stability_enabled = false
	host.add_child(node)
	node.global_transform = source.global_transform
	node.set_cells(removed_data, false)
	node.linear_velocity = source.linear_velocity
	node.angular_velocity = source.angular_velocity
	node.sleeping = false

	# Move placeables on the removed cells with their fragment.
	for child in source.get_children():
		if not child is Node3D or not child.is_in_group("placeables"):
			continue
		var local := source.local_cell_at_world(
			(child as Node3D).global_position
		)
		if removed_data.has(local):
			(child as Node3D).reparent(node, true)

	sublevels.append(node)


func active_count() -> int:
	_prune()
	return sublevels.size()


func clear_all() -> void:
	for node: Variant in sublevels:
		if is_instance_valid(node):
			node.queue_free()
	sublevels.clear()
	_pending_state_restores.clear()
	_pending_nav_bakes.clear()
	_pending_nav_cache_dirty = false
	_rubble_sync_cache.clear()
	if grid != null and is_instance_valid(grid) and grid.has_method("clear_rubble_blocked_cells"):
		grid.clear_rubble_blocked_cells()


func _process(delta: float) -> void:
	if grid == null or not is_instance_valid(grid):
		return

	var mesher_busy: bool = false
	if grid.has_method("get_mesher"):
		var mesher = grid.get_mesher()
		if mesher != null and mesher.has_method("is_initial_load_busy"):
			mesher_busy = bool(mesher.is_initial_load_busy())

	# Drain deferred restore_state() calls within the shared frame budget first.
	var frame_budget: int = RESTORE_BUDGET_USEC_THROTTLED if mesher_busy else RESTORE_BUDGET_USEC
	var build_start: int = Time.get_ticks_usec()
	while not _pending_state_restores.is_empty():
		var item: Dictionary = _pending_state_restores.pop_front()
		var rnode: SubLevel = item["node"] as SubLevel
		var rstate: Dictionary = item["state"] as Dictionary
		if rnode != null and is_instance_valid(rnode):
			if not rnode.restore_state(rstate, true):
				sublevels.erase(rnode)
				rnode.queue_free()
			else:
				_finalize_restored_nav(rnode, true)
		if Time.get_ticks_usec() - build_start >= frame_budget:
			return

	# Drain amortized section builds within the remaining per-frame budget.
	for node: Variant in sublevels:
		if not is_instance_valid(node):
			continue
		var sl := node as SubLevel
		if sl != null and sl.has_pending_section_builds():
			var rem: int = frame_budget - (Time.get_ticks_usec() - build_start)
			if rem <= 0:
				break
			sl.step_amortized_build(rem)

	# Drain queued nav_baked registrations one per frame after initial chunks settle,
	# batching flow-field cache invalidation until the queue empties.
	if not mesher_busy and not _pending_nav_bakes.is_empty():
		while not _pending_nav_bakes.is_empty():
			var nav_node: SubLevel = _pending_nav_bakes.pop_front()
			if nav_node != null and is_instance_valid(nav_node) and nav_node.nav_baked:
				grid.register_sublevel_nav(nav_node, false)
				_pending_nav_cache_dirty = true
				break
	if _pending_nav_cache_dirty and _pending_nav_bakes.is_empty() and _pending_state_restores.is_empty():
		_pending_nav_cache_dirty = false
		if grid.has_method("clear_flow_caches"):
			grid.clear_flow_caches()

	_check_accum += delta
	if _check_accum < CHECK_INTERVAL:
		return

	var step: float = _check_accum
	_check_accum = 0.0

	if "auto_dock_sublevels" in grid:
		auto_dock = bool(grid.auto_dock_sublevels)

	_prune()

	var now_sec: float = float(Time.get_ticks_msec()) / 1000.0
	for node: Variant in sublevels.duplicate():
		if not is_instance_valid(node):
			continue
		var sl := node as SubLevel
		if sl.nav_baked and sl.nav_dirty and (now_sec - sl.nav_dirty_at >= NAV_EDIT_DEBOUNCE):
			sl.nav_dirty = false
			grid.register_sublevel_nav(sl)
		if sl.topology_dirty and not sl.nav_baked and not sl.freeze:
			sl.topology_dirty = false
			split_disconnected(sl)

	for node: Variant in sublevels.duplicate():
		if not is_instance_valid(node):
			continue
		var sl := node as SubLevel
		if sl.freeze or sl.nav_baked:
			continue
		if sl.is_settled():
			sl.settled_for += step
			if (
				sl.stability_enabled
				and not sl.stability_checked
				and sl.settled_for >= STABILITY_SETTLE
			):
				sl.stability_checked = true
				sl.apply_stability_now()
		else:
			sl.settled_for = 0.0
			sl.stability_checked = false

	_sync_rubble_nav_blocks()

	# One connection decision per tick keeps the loop simple and spread out.
	if _weld_one():
		return

	if auto_dock:
		_dock_one()


## Stamps settled non-nav_baked SubLevel cell footprints onto NavGridMap so
## collapsed walls/floors genuinely block corridors even before docking.
## Skips SubLevels whose transform and cell version have not changed.
func _sync_rubble_nav_blocks() -> void:
	if grid == null or not is_instance_valid(grid) or not grid.has_method("set_rubble_blocked_cells"):
		return
	var active_ids: Dictionary = {}
	var any_dirty: bool = false
	for node: Variant in sublevels:
		if not is_instance_valid(node):
			continue
		var sl := node as SubLevel
		if sl == null or sl.freeze or sl.nav_baked or sl.cells.is_empty():
			continue
		if not sl.is_settled():
			continue
		var id: int = sl.get_instance_id()
		active_ids[id] = true
		var xform: Transform3D = sl.global_transform
		var ver: int = sl.cell_version
		if _rubble_sync_cache.has(id):
			var prev: Dictionary = _rubble_sync_cache[id]
			if prev["version"] == ver and (prev["xform"] as Transform3D).is_equal_approx(xform):
				continue
		var projected: Array[Vector3i] = []
		for local_key: Variant in sl.cells.keys():
			if not (local_key is Vector3i):
				continue
			var world_pos: Vector3 = sl.cell_center_world(local_key as Vector3i)
			var nav_cell := grid.resolve_nav_cell(world_pos)
			if nav_cell != grid.NO_CELL:
				projected.append(nav_cell)
			else:
				var raw_cell := grid.world_to_cell(world_pos)
				projected.append(raw_cell)
				projected.append(raw_cell - Vector3i.UP)
		_rubble_sync_cache[id] = {
			"xform": xform,
			"version": ver,
			"cells": projected,
		}
		any_dirty = true

	for cached_id: Variant in _rubble_sync_cache.keys():
		if not active_ids.has(cached_id):
			_rubble_sync_cache.erase(cached_id)
			any_dirty = true

	if not any_dirty:
		return

	var blocked: Dictionary = {}
	for entry_var: Variant in _rubble_sync_cache.values():
		var entry: Dictionary = entry_var
		for c: Vector3i in entry["cells"]:
			blocked[c] = true
	grid.set_rubble_blocked_cells(blocked)


func _prune() -> void:
	for index in range(sublevels.size() - 1, -1, -1):
		var node: Variant = sublevels[index]
		if not is_instance_valid(node) or node.cells.is_empty():
			sublevels.remove_at(index)


func _weld_one() -> bool:
	var eligible: Array[SubLevel] = []
	for node: Variant in sublevels:
		if not is_instance_valid(node):
			continue
		var sl := node as SubLevel
		if sl.freeze or sl.nav_baked or sl.settled_for < WELD_SETTLE:
			continue
		eligible.append(sl)

	if eligible.size() < 2:
		return false

	for index in eligible.size():
		var first: SubLevel = eligible[index]
		for other_index in range(index + 1, eligible.size()):
			var second: SubLevel = eligible[other_index]
			if not first.world_aabb().intersects(second.world_aabb()):
				continue

			var host_body: SubLevel = first
			var guest: SubLevel = second
			if second.cells.size() > first.cells.size():
				host_body = second
				guest = first

			var added: int = host_body.merge_guest(guest)
			if added <= 0:
				continue

			sublevels.erase(guest)
			guest.detach_ash()
			guest.queue_free()
			return true

	return false


func _dock_one() -> bool:
	for node: Variant in sublevels.duplicate():
		if (
			not is_instance_valid(node)
			or node.freeze
			or node.nav_baked
			or node.settled_for < DOCK_SETTLE
		):
			continue
		if dock_now(node):
			return true
	return false


## Docks one sub-level immediately. Public for tests and, later, a console
## command. Returns false when the grid does not line up or the cells would
## overlap the world.
func dock_now(node: SubLevel) -> bool:
	if node == null or not is_instance_valid(node) or grid == null:
		return false

	var placement: Dictionary = node.dock_cells(grid)
	if placement.is_empty():
		return false
	if not _touches_world(placement):
		return false

	var groups: Dictionary = {}

	for target: Vector3i in placement:
		var entry: Dictionary = placement[target]
		var item: int = int(entry.get("item", -1))
		var orientation: int = int(entry.get("orientation", 0))
		var color_index: int = int(entry.get("color", -1))
		var key := "%d:%d:%d" % [item, orientation, color_index]
		if not groups.has(key):
			groups[key] = {
				"item": item,
				"orientation": orientation,
				"color": color_index,
				"cells": [],
			}
		groups[key]["cells"].append(target)

	for key: Variant in groups:
		var entry: Dictionary = groups[key]
		var cells: Array[Vector3i] = []
		cells.assign(entry["cells"])
		grid.place_blocks(
			cells,
			int(entry["item"]),
			int(entry["orientation"]),
			int(entry.get("color", -1))
		)

	# Docking turns the body into world cells; furniture stays where it was
	# instead of being freed with the body.
	var scene_root := get_tree().current_scene if is_inside_tree() else null
	node.move_placeables_to(scene_root if scene_root != null else host)
	node.detach_ash()

	sublevels.erase(node)
	node.queue_free()
	return true


## Static Bodifier: convert a moving body into normal world blocks at its
## current transform. The placed cells enter the chunk/nav/route/save systems,
## so agents and the optimizer treat the result as map geometry.
func staticify(node: SubLevel) -> int:
	if grid == null or not is_instance_valid(grid):
		return 0
	if node == null or not is_instance_valid(node) or node.cells.is_empty():
		return 0

	unbake_nav(node)

	var placement: Dictionary = node.world_cell_placement(grid)
	if placement.is_empty():
		return 0

	var groups: Dictionary = {}
	for target_value: Variant in placement:
		var target: Vector3i = target_value
		var entry: Dictionary = placement[target]
		var item: int = int(entry.get("item", -1))
		if item < 0:
			continue
		var orientation: int = int(entry.get("orientation", 0))
		var color_index: int = int(entry.get("color", -1))
		var key := "%d:%d:%d" % [item, orientation, color_index]
		if not groups.has(key):
			groups[key] = {
				"item": item,
				"orientation": orientation,
				"color": color_index,
				"cells": [],
			}
		groups[key]["cells"].append(target)

	var placed := 0
	for key: Variant in groups:
		var group: Dictionary = groups[key]
		var cells: Array[Vector3i] = []
		cells.assign(group["cells"])
		placed += grid.place_blocks(
			cells,
			int(group["item"]),
			int(group["orientation"]),
			int(group.get("color", -1))
		)

	if placed == 0:
		return 0

	var scene_root := get_tree().current_scene if is_inside_tree() else null
	node.move_placeables_to(scene_root if scene_root != null else host)
	node.detach_ash()
	sublevels.erase(node)
	node.queue_free()
	staticified.emit(placed)
	return placed


## Dupe gun: create a new editable sub-level with the same cells and attached
## placeables, translated by `world_offset`. The copy starts at rest.
func duplicate_sublevel(node: SubLevel, world_offset: Vector3) -> SubLevel:
	if node == null or not is_instance_valid(node):
		return null
	return duplicate_snapshot(
		node,
		node.cells,
		Transform3D(
			node.global_transform.basis,
			node.global_transform.origin + world_offset
		)
	)


## Dupe gun: create a copy from a saved cell snapshot at an exact world
## transform. Placeables attached to `node` are copied so props come along.
## The copy starts at rest.
func duplicate_snapshot(
	node: SubLevel,
	cells: Dictionary,
	world_transform: Transform3D
) -> SubLevel:
	if grid == null or host == null:
		return null
	if node == null or not is_instance_valid(node) or cells.is_empty():
		return null

	var copy := SUB_LEVEL.new()
	copy.name = "SubLevel"
	copy.configure(
		grid.mesh_library,
		grid.cell_size,
		node.origin_cell,
		Callable(grid, "get_orientation_basis")
	)
	copy.ctm_grid = grid
	_apply_grid_rules(copy)
	copy.shed_callback = Callable(
		self,
		"_shed_sublevel_cells"
	).bind(copy)
	host.add_child(copy)
	copy.global_transform = world_transform
	copy.gravity_scale = node.gravity_scale if node.freeze else 1.0
	copy.freeze = node.freeze
	copy.sync_physics_state()
	copy.set_cells(cells.duplicate(true), false)
	copy.linear_velocity = Vector3.ZERO
	copy.angular_velocity = Vector3.ZERO
	if not copy.freeze:
		copy.sleeping = false

	for child in node.get_children():
		if not child is Node3D or not child.is_in_group("placeables"):
			continue
		var child_copy := child.duplicate()
		if child_copy is Node3D:
			copy.add_child(child_copy)
			(child_copy as Node3D).transform = (child as Node3D).transform

	sublevels.append(copy)
	return copy


## Nav Bodifier: freeze the body in place as a static trimesh diagonal building
## and register its walkable local cells directly into `NavGridMap.astar` with
## automatic portal edges and wall occlusion. Edits auto-refresh navigation
## without needing to unbake first.
func bake_nav(node: SubLevel) -> int:
	if grid == null or not is_instance_valid(grid):
		return 0
	if node == null or not is_instance_valid(node) or node.cells.is_empty():
		return 0

	unbake_nav(node)
	node.set_static_frozen(true)
	node.gravity_scale = 0.0
	var placed: int = grid.register_sublevel_nav(node)
	if placed <= 0:
		node.set_static_frozen(false)
		node.gravity_scale = 1.0
		return 0

	node.nav_marker_cells.clear()
	node.nav_baked = true
	node.nav_dirty = false
	node.set_meta("nav_baked", true)
	return placed


func unbake_nav(node: SubLevel) -> int:
	if node == null or not is_instance_valid(node) or grid == null:
		return 0
	var removed: int = grid.unregister_sublevel_nav(node)
	# Also clean up any legacy NavMarker world cells from older saves.
	if not node.nav_marker_cells.is_empty():
		var remove: Array[Vector3i] = []
		for cell: Vector3i in node.nav_marker_cells:
			if grid.is_nav_marker_cell(cell):
				remove.append(cell)
		if not remove.is_empty():
			removed += grid.remove_blocks(remove)
	node.nav_marker_cells.clear()
	node.nav_baked = false
	node.nav_dirty = false
	if node.has_meta("nav_baked"):
		node.remove_meta("nav_baked")
	if node.freeze:
		node.set_static_frozen(false)
	node.gravity_scale = 1.0
	return removed


## Splits a body into separate rigid bodies for every disconnected cell island.
## Called from the manager when an edit/carve/fire marks topology dirty.
func split_disconnected(node: SubLevel) -> int:
	if grid == null or host == null:
		return 0
	if node == null or not is_instance_valid(node) or node.nav_baked:
		return 0
	if node.cells.size() < 2:
		return 0

	var seen: Dictionary = {}
	var components: Array = []
	for cell_value: Variant in node.cells.keys():
		var start: Vector3i = cell_value
		if seen.has(start):
			continue
		var component: Array[Vector3i] = []
		var stack: Array[Vector3i] = [start]
		seen[start] = true
		while not stack.is_empty():
			var cell: Vector3i = stack.pop_back()
			component.append(cell)
			for offset: Vector3i in [
				Vector3i(1, 0, 0),
				Vector3i(-1, 0, 0),
				Vector3i(0, 1, 0),
				Vector3i(0, -1, 0),
				Vector3i(0, 0, 1),
				Vector3i(0, 0, -1),
			]:
				var neighbour: Vector3i = cell + offset
				if not node.cells.has(neighbour) or seen.has(neighbour):
					continue
				seen[neighbour] = true
				stack.append(neighbour)
		components.append(component)

	if components.size() <= 1:
		return 0

	components.sort_custom(
		func(a: Array, b: Array) -> bool:
			return a.size() > b.size()
	)

	var created := 0
	for index in range(1, components.size()):
		var component: Array = components[index]
		var data: Dictionary = {}
		for cell_value: Variant in component:
			var cell: Vector3i = cell_value
			data[cell] = (node.cells[cell] as Dictionary).duplicate()

		for cell_value: Variant in component:
			var cell: Vector3i = cell_value
			node.cells.erase(cell)
			node.erase_burning_cell(cell)

		var child := SUB_LEVEL.new()
		child.name = "SubLevel"
		child.configure(
			grid.mesh_library,
			grid.cell_size,
			node.origin_cell,
			Callable(grid, "get_orientation_basis")
		)
		child.ctm_grid = grid
		_apply_grid_rules(child)
		child.shed_callback = Callable(
			self,
			"_shed_sublevel_cells"
		).bind(child)
		host.add_child(child)
		child.global_transform = node.global_transform
		child.set_cells(data, false)
		child.linear_velocity = node.linear_velocity
		child.angular_velocity = node.angular_velocity
		child.freeze = node.freeze
		child.gravity_scale = node.gravity_scale
		child.settled_for = 0.0
		child.topology_dirty = false

		for placeable in node.get_children():
			if not placeable is Node3D or not placeable.is_in_group("placeables"):
				continue
			var local := node.local_cell_at_world(
				(placeable as Node3D).global_position
			)
			if data.has(local):
				(placeable as Node3D).reparent(child, true)

		sublevels.append(child)
		created += 1

	node.topology_dirty = false
	node.stability_checked = false
	node.call("_rebuild")
	return created


func _touches_world(placement: Dictionary) -> bool:
	for cell: Vector3i in placement:
		for offset: Vector3i in [
			Vector3i(1, 0, 0),
			Vector3i(-1, 0, 0),
			Vector3i(0, 1, 0),
			Vector3i(0, -1, 0),
			Vector3i(0, 0, 1),
			Vector3i(0, 0, -1),
		]:
			if grid.has_block(cell + offset) and not placement.has(cell + offset):
				return true
	return false

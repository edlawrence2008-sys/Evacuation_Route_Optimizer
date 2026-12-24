extends SceneTree

## Performance & functional verification harness for permanent diagonal SubLevel
## buildings:
## 1. O(1) world_aabb() and VoxelCellHost.is_world_point_in_sublevel() scaling
##    across 6 diagonal multi-section buildings (~20,000+ cells).
## 2. Static frozen trimesh collision (ConcavePolygonShape3D), zero dynamic
##    physics overhead (CCD/contact_monitor/physics_process off), and exact
##    walkable interior doorways (raycast passes through doorway, hits wall).
## 3. 16x16x16 section-chunked meshing with seamless cross-section face culling
##    and fast 1-section incremental edits.
## 4. Native local-space AStar3D diagonal navigation: world -> diagonal doorway
##    -> building interior -> exit doorway, world-node wall occlusion, flow-field
##    / cost-field traversal, and live edit auto-refresh without unbaking.
## 5. Amortized save/load round-trip.

const SUB_LEVEL = preload("res://scripts/world/sub_level.gd")

var _checks: int = 0
var _failures: int = 0


func _initialize() -> void:
	call_deferred("_run")


func _expect(label: String, condition: bool, detail: String = "") -> void:
	_checks += 1
	if condition:
		return
	_failures += 1
	if detail.is_empty():
		print("FAIL: %s" % label)
	else:
		print("FAIL: %s (%s)" % [label, detail])


func _find_solid_item(lib: MeshLibrary) -> int:
	for name: String in ["Auto_concrete_flat_gray", "Auto_floortile_offwhite_checkered"]:
		var id: int = lib.find_item_by_name(name)
		if id >= 0:
			return id
	for id: int in lib.get_item_list():
		var lower := String(lib.get_item_name(id)).to_lower()
		if not ("slab" in lower or "stair" in lower or "panel" in lower or "overlay" in lower or "navmarker" in lower or "water" in lower):
			return id
	return 0


## Builds a hollow multi-section building (width x height x depth) with a solid
## floor at y=0, walls at perimeter y=1..height-1, and two 2-wide x 3-tall
## doorways on opposite walls (-X and +X).
func _make_building_cells(width: int, height: int, depth: int, item: int) -> Dictionary:
	var data: Dictionary = {}
	var entry := {"item": item, "orientation": 0, "color": -1}
	var door_z0: int = depth / 2 - 1
	var door_z1: int = depth / 2
	for x in width:
		for z in depth:
			data[Vector3i(x, 0, z)] = entry.duplicate()
	for y in range(1, height):
		for x in width:
			for z in depth:
				var on_x: bool = (x == 0 or x == width - 1)
				var on_z: bool = (z == 0 or z == depth - 1)
				if not on_x and not on_z:
					continue
				if on_x and y <= 3 and (z == door_z0 or z == door_z1):
					continue
				data[Vector3i(x, y, z)] = entry.duplicate()
	return data


func _run() -> void:
	var world_root := Node3D.new()
	root.add_child(world_root)
	var grid_scene := load("res://scenes/grid_map.tscn") as PackedScene
	var grid := grid_scene.instantiate() as NavGridMap
	grid.sync_settings_on_ready = false
	world_root.add_child(grid)
	await process_frame
	await process_frame

	var lib: MeshLibrary = grid.mesh_library
	var item_id: int = _find_solid_item(lib)
	var manager: SubLevelManager = grid.get_sublevel_manager()
	_expect("grid has mesher and manager", grid.get_mesher() != null and manager != null)

	# Build a flat world ground plane (0..30, y=0, 0..30) for diagonal nav tests.
	var ground_cells: Array[Vector3i] = []
	for gx in range(-2, 26):
		for gz in range(-2, 26):
			ground_cells.append(Vector3i(gx, 0, gz))
	grid.place_blocks(ground_cells, item_id, 0)

	# ------------------------------------------------------------------
	# 1. Spawn 6 diagonal multi-section buildings (20x8x20 each -> 4 sections
	#    each, ~950+ cells per building; plus one large 34x10x34 building).
	# ------------------------------------------------------------------
	var buildings: Array[SubLevel] = []
	var total_cells: int = 0
	var b_data_large: Dictionary = _make_building_cells(34, 10, 34, item_id)
	var b_data_med: Dictionary = _make_building_cells(20, 8, 20, item_id)

	var angles_deg: Array[float] = [30.0, 45.0, 60.0, 15.0, 75.0, 40.0]
	for i in 6:
		var sl := SUB_LEVEL.new()
		sl.name = "DiagBuilding_%d" % i
		sl.configure(lib, grid.cell_size, Vector3i.ZERO, Callable(grid, "get_orientation_basis"))
		sl.ctm_grid = grid
		world_root.add_child(sl)
		sl.global_transform = Transform3D(
			Basis(Vector3.UP, deg_to_rad(angles_deg[i])),
			Vector3(60.0 + float(i) * 45.0, 1.0, 60.0)
		)
		sl.freeze = true
		sl.sync_physics_state()
		sl.set_cells((b_data_large if i == 0 else b_data_med).duplicate(true), false)
		manager.sublevels.append(sl)
		buildings.append(sl)
		total_cells += sl.cells.size()

	_expect("spawned 6 diagonal buildings", buildings.size() == 6 and total_cells > 5000, "cells=%d" % total_cells)

	var big: SubLevel = buildings[0]
	_expect("large 34x10x34 building uses multiple 16x16x16 sections", big._section_visuals.size() >= 4, "sections=%d" % big._section_visuals.size())
	_expect("frozen building disables CCD", not big.continuous_cd)
	_expect("frozen building disables contact_monitor", not big.contact_monitor)
	_expect("frozen building disables _physics_process", not big.is_physics_processing())

	var has_trimesh: bool = false
	for col_var: Variant in big._section_colliders.values():
		var cs := col_var as CollisionShape3D
		if cs != null and cs.shape is ConcavePolygonShape3D:
			has_trimesh = true
			break
	_expect("frozen building uses per-section ConcavePolygonShape3D trimesh", has_trimesh)

	# ------------------------------------------------------------------
	# 2. Benchmark O(1) world_aabb() and is_world_point_in_sublevel()
	# ------------------------------------------------------------------
	var t0: int = Time.get_ticks_usec()
	for _i in 10000:
		var _bb: AABB = big.world_aabb()
	var aabb_ms: float = float(Time.get_ticks_usec() - t0) / 1000.0
	_expect("10,000 world_aabb() calls < 25 ms", aabb_ms < 25.0, "took=%.2fms" % aabb_ms)

	var t1: int = Time.get_ticks_usec()
	for _i in 5000:
		var _hit: bool = VoxelCellHost.is_world_point_in_sublevel(self, Vector3(-500.0, 5.0, -500.0))
	var pt_ms: float = float(Time.get_ticks_usec() - t1) / 1000.0
	_expect("5,000 is_world_point_in_sublevel() calls < 40 ms", pt_ms < 40.0, "took=%.2fms" % pt_ms)

	# ------------------------------------------------------------------
	# 3. Physics raycast through interior doorway vs solid wall (trimesh accuracy)
	# ------------------------------------------------------------------
	await physics_frame
	await physics_frame
	var space := big.get_world_3d().direct_space_state
	var door_z: float = float(34 / 2)
	var ray_from: Vector3 = big.to_global(Vector3(-2.0, 2.0, door_z))
	var ray_to: Vector3 = big.to_global(Vector3(4.0, 2.0, door_z))
	var q_door := PhysicsRayQueryParameters3D.create(ray_from, ray_to)
	q_door.collision_mask = SubLevel.SUBLEVEL_LAYER
	var hit_door := space.intersect_ray(q_door)
	_expect("trimesh doorway raycast passes cleanly inside building (no convex hull seal)", hit_door.is_empty(), str(hit_door))

	var wall_from: Vector3 = big.to_global(Vector3(-2.0, 2.0, 2.0))
	var wall_to: Vector3 = big.to_global(Vector3(4.0, 2.0, 2.0))
	var q_wall := PhysicsRayQueryParameters3D.create(wall_from, wall_to)
	q_wall.collision_mask = SubLevel.SUBLEVEL_LAYER
	var hit_wall := space.intersect_ray(q_wall)
	_expect("trimesh solid wall raycast hits wall accurately", not hit_wall.is_empty())

	# ------------------------------------------------------------------
	# 4. Incremental 1-section edit benchmark
	# ------------------------------------------------------------------
	var edit_cell := Vector3i(5, 1, 5) # interior of section (0, 0, 0), not on a border
	var te0: int = Time.get_ticks_usec()
	var added_ok: bool = big.add_cell(edit_cell, item_id, 0, -1)
	var edit_ms: float = float(Time.get_ticks_usec() - te0) / 1000.0
	_expect("incremental add_cell succeeded", added_ok)
	_expect("incremental add_cell rebuilt only 1 section", big._last_rebuilt_sections_count == 1, "rebuilt=%d" % big._last_rebuilt_sections_count)
	_expect("incremental add_cell < 30 ms", edit_ms < 30.0, "took=%.2fms" % edit_ms)
	big.remove_cell(edit_cell)

	# ------------------------------------------------------------------
	# 5. Seamless cross-section face culling (cells at x=15 and x=16)
	# ------------------------------------------------------------------
	var seam_sl := SUB_LEVEL.new()
	seam_sl.configure(lib, grid.cell_size, Vector3i.ZERO, Callable(grid, "get_orientation_basis"))
	seam_sl.ctm_grid = grid
	world_root.add_child(seam_sl)
	seam_sl.set_cells({
		Vector3i(15, 0, 0): {"item": item_id, "orientation": 0, "color": -1},
		Vector3i(16, 0, 0): {"item": item_id, "orientation": 0, "color": -1},
	}, false)
	var total_tris: int = 0
	for sm_var: Variant in seam_sl._section_meshes.values():
		var sm := sm_var as ArrayMesh
		if sm != null:
			for s in sm.get_surface_count():
				var arrs := sm.surface_get_arrays(s)
				var idxs: PackedInt32Array = arrs[Mesh.ARRAY_INDEX]
				total_tris += idxs.size() / 3
	# 2 adjacent cubes share 1 hidden face -> 10 visible faces -> 20 triangles (not 24).
	_expect("cross-section boundary culls shared face (20 tris, not 24)", total_tris == 20, "tris=%d" % total_tris)
	seam_sl.queue_free()

	# ------------------------------------------------------------------
	# 6. Native local-space AStar3D diagonal navigation + live edit sync
	# ------------------------------------------------------------------
	var nav_b := SUB_LEVEL.new()
	nav_b.name = "DiagNavHouse"
	nav_b.configure(lib, grid.cell_size, Vector3i.ZERO, Callable(grid, "get_orientation_basis"))
	nav_b.ctm_grid = grid
	world_root.add_child(nav_b)
	var house_data: Dictionary = _make_building_cells(8, 4, 8, item_id)
	nav_b.global_transform = Transform3D(
		Basis(Vector3.UP, deg_to_rad(35.0)),
		Vector3(10.0, 0.5, 10.0)
	)
	nav_b.set_cells(house_data, false)
	manager.sublevels.append(nav_b)

	var reg_count: int = manager.bake_nav(nav_b)
	_expect("diagonal house registered native AStar3D points", reg_count > 0, "pts=%d" % reg_count)
	_expect("diagonal house wrote zero NavMarker world cells", nav_b.nav_marker_cells.is_empty())

	var inside_world: Vector3 = nav_b.to_global(nav_b.cell_center_local(Vector3i(4, 0, 4)) + Vector3(0.0, 0.5, 0.0))
	var outside_world: Vector3 = grid.to_global(grid.map_to_local(Vector3i(1, 0, 1)) + Vector3(0.0, 0.5, 0.0))
	var path: PackedVector3Array = grid.request_path_immediate(outside_world, inside_world)
	_expect("AStar3D finds path from world terrain into diagonal building interior", path.size() >= 3, "len=%d" % path.size())

	var cost_field: Dictionary = grid.build_cost_field_to(outside_world)
	var inside_cell: Vector3i = grid.resolve_nav_cell(inside_world)
	_expect("cost field reaches inside diagonal building via portal edges", cost_field.has(inside_cell), "cell=%s" % str(inside_cell))

	# Live edit while nav_baked: seal both doorways with blocks -> marks nav_dirty
	# and after refresh blocks the path from outside into the diagonal interior.
	var dz0: int = 8 / 2 - 1
	var dz1: int = 8 / 2
	for door_x: int in [0, 7]:
		for door_z_cell: int in [dz0, dz1]:
			nav_b.add_cell(Vector3i(door_x, 1, door_z_cell), item_id, 0, -1)
	_expect("editing nav_baked building marks nav_dirty", nav_b.nav_dirty)
	grid.register_sublevel_nav(nav_b)
	var sealed_path: PackedVector3Array = grid.request_path_immediate(outside_world, inside_world)
	_expect("sealing doorways on live nav_baked building blocks path into interior", sealed_path.is_empty(), "len=%d" % sealed_path.size())

	# ------------------------------------------------------------------
	# 7. Amortized save/load round-trip
	# ------------------------------------------------------------------
	var snap: Array = manager.serialize_all()
	var restored_n: int = manager.restore_all(snap, true)
	_expect("amortized restore_all restored all buildings", restored_n == snap.size(), "n=%d/%d" % [restored_n, snap.size()])
	var safety: int = 0
	while safety < 500:
		var any_pending: bool = false
		for n_var: Variant in manager.sublevels:
			var sl := n_var as SubLevel
			if sl != null and sl.has_pending_section_builds():
				any_pending = true
				sl.step_amortized_build(4000)
		if not any_pending:
			break
		safety += 1
	_expect("amortized section builds drained cleanly", safety < 500, "steps=%d" % safety)

	manager.clear_all()
	world_root.queue_free()

	print("perf: world_aabb_10k=%.2fms point_check_5k=%.2fms single_edit=%.2fms" % [aabb_ms, pt_ms, edit_ms])
	print("checks=%d failures=%d" % [_checks, _failures])
	if _failures == 0:
		print("=== PASS ===")
	quit(1 if _failures > 0 else 0)

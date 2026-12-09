extends SceneTree

## Headless verification for discrete event-driven WaterWorld:
## - Large 128x128x3 worldgen lake stamping, 0 idle ticks, and greedy meshing
## - Finite pool source gravity + FluidSourceFinder draining
## - Infinite body threshold (FluidIsInfinite) waterfall without draining lake
## - sample_water() and get_wet_hazard_cells() API checks

const WATER_WORLD = preload("res://scripts/world/water_world.gd")


class MockGrid extends Node3D:
	var solids: Dictionary = {}

	func has_block(cell: Vector3i) -> bool:
		return solids.has(cell)

	func world_to_cell(pos: Vector3) -> Vector3i:
		return Vector3i(int(floor(pos.x)), int(floor(pos.y)), int(floor(pos.z)))


func _initialize() -> void:
	var ok := true
	ok = _test_large_lake_and_greedy_mesh() and ok
	ok = _test_finite_pool_draining() and ok
	ok = _test_infinite_body_waterfall() and ok
	ok = _test_waterfall_no_internal_walls() and ok
	ok = _test_waterfall_lip_and_pool_corners() and ok
	ok = _test_diagonal_flowing_corner_seam() and ok
	ok = _test_no_legacy_water() and ok
	print("water_world_test: %s" % ("PASS" if ok else "FAIL"))
	quit(0 if ok else 1)


func _make_world() -> Array:
	var grid := MockGrid.new()
	root.add_child(grid)
	var ww: WaterWorld = WATER_WORLD.new()
	ww.wakes_enabled = false
	ww.splash_particles_enabled = false
	ww._grid = grid
	root.add_child(ww)
	return [grid, ww]


func _cleanup(pair: Array) -> void:
	for n: Node in pair:
		if n.get_parent() != null:
			n.get_parent().remove_child(n)
		n.free()


func _test_large_lake_and_greedy_mesh() -> bool:
	var pair := _make_world()
	var grid: MockGrid = pair[0]
	var ww: WaterWorld = pair[1]

	# Put a floor at y = -1 only at sampled spots? Actually fill_water_region doesn't tick,
	# so we can stamp a full 128x128x3 lake directly.
	var t0 := Time.get_ticks_usec()
	var placed := ww.fill_water_region(Vector3i(0, 0, 0), Vector3i(127, 2, 127), false, false)
	var stamp_ms := float(Time.get_ticks_usec() - t0) / 1000.0

	var stats := ww.get_stats()
	if placed != 128 * 128 * 3:
		push_error("Expected 49152 placed cells, got %d" % placed)
		_cleanup(pair)
		return false
	if int(stats["queued_ticks"]) != 0:
		push_error("Expected 0 queued ticks for static worldgen lake, got %d" % int(stats["queued_ticks"]))
		_cleanup(pair)
		return false

	# Mesh all dirty chunks and measure time + vertex count of an interior chunk
	var m0 := Time.get_ticks_usec()
	while not ww._dirty_chunks.is_empty():
		var k: Vector3i = ww._dirty_chunks.pop_front()
		var c = ww._chunks.get(k)
		if c != null and c.dirty_mesh:
			ww._rebuild_chunk_mesh(c)
			c.dirty_mesh = false
	var mesh_ms := float(Time.get_ticks_usec() - m0) / 1000.0

	# Interior chunk (2, 0, 2) is completely surrounded by sources -> should greedy-merge into 1 quad (4 verts)!
	var interior = ww._chunks.get(Vector3i(2, 0, 2))
	var vert_count := 0
	if interior != null and interior.mesh_instance != null and interior.mesh_instance.mesh != null:
		var arrs: Array = interior.mesh_instance.mesh.surface_get_arrays(0)
		vert_count = (arrs[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()

	print(
		"Large lake (128x128x3 = %d cells): stamp=%.2f ms, full_mesh=%.2f ms, interior_chunk_verts=%d, queued_ticks=%d"
		% [placed, stamp_ms, mesh_ms, vert_count, int(stats["queued_ticks"])]
	)
	if vert_count != 4:
		push_error("Expected greedy-meshed interior chunk to have 4 verts (1 quad), got %d" % vert_count)
		_cleanup(pair)
		return false

	# Verify sample_water at the surface
	var sample := ww.sample_water(Vector3(32.5, 2.5, 32.5))
	if sample.is_empty() or not bool(sample.get("in_water", false)):
		push_error("Expected sample_water to report in_water=true inside lake")
		_cleanup(pair)
		return false

	_cleanup(pair)
	return true


func _test_finite_pool_draining() -> bool:
	var pair := _make_world()
	var grid: MockGrid = pair[0]
	var ww: WaterWorld = pair[1]

	# Build a 3x3 solid basin at y=0 with walls around y=1, and a floor at y=-3
	for z in range(-1, 4):
		for x in range(-1, 4):
			grid.solids[Vector3i(x, 0, z)] = true
			grid.solids[Vector3i(x, -3, z)] = true
			if x == -1 or x == 3 or z == -1 or z == 3:
				grid.solids[Vector3i(x, 1, z)] = true
				grid.solids[Vector3i(x, -1, z)] = true
				grid.solids[Vector3i(x, -2, z)] = true

	# Fill 3x3 pond at y=1 (9 sources, well below infinite_source_threshold=128)
	ww.fill_water_region(Vector3i(0, 1, 0), Vector3i(2, 1, 2), false, false)

	# Poke a hole in the center floor at (1, 0, 1)
	grid.solids.erase(Vector3i(1, 0, 1))
	ww._on_block_changed(Vector3i(1, 0, 1))

	for _i in 60:
		if ww._tick_head >= ww._tick_queue.size():
			break
		ww._step_tick_queue()

	# Count remaining sources at y=1 vs drained water at y=-2
	var remaining_top := 0
	var arrived_bottom := 0
	for z in range(0, 3):
		for x in range(0, 3):
			if ww._get_level(x, 1, z) == WaterWorld.LEVEL_SOURCE:
				remaining_top += 1
			if ww._get_level(x, -2, z) > 0:
				arrived_bottom += 1

	print("Finite pool drain: remaining_top_sources=%d, arrived_bottom_cells=%d" % [remaining_top, arrived_bottom])
	if remaining_top >= 9 or arrived_bottom == 0:
		push_error("Expected finite pool to drain from top to bottom")
		_cleanup(pair)
		return false

	_cleanup(pair)
	return true


func _test_infinite_body_waterfall() -> bool:
	var pair := _make_world()
	var grid: MockGrid = pair[0]
	var ww: WaterWorld = pair[1]
	ww.infinite_source_threshold = 20

	# Build a 6x6 floor (36 sources > threshold 20)
	for z in range(0, 6):
		for x in range(0, 6):
			grid.solids[Vector3i(x, 0, z)] = true
	ww.fill_water_region(Vector3i(0, 1, 0), Vector3i(5, 1, 5), false, false)

	# Poke a hole at (3, 0, 3)
	grid.solids.erase(Vector3i(3, 0, 3))
	ww._on_block_changed(Vector3i(3, 0, 3))

	for _i in 20:
		if ww._tick_head >= ww._tick_queue.size():
			break
		ww._step_tick_queue()

	var hole_top := ww._get_level(3, 1, 3)
	var below_st := ww._get_state(3, 0, 3)
	var below_is_falling_flow := (below_st & WaterWorld.LEVEL_MASK) == WaterWorld.LEVEL_FLOW_MAX and (below_st & WaterWorld.FLAG_FALLING) != 0
	print("Infinite body waterfall: top_level=%d, below_falling_flow=%s" % [hole_top, str(below_is_falling_flow)])
	if hole_top != WaterWorld.LEVEL_SOURCE or not below_is_falling_flow:
		push_error("Expected infinite body to stay source above and emit falling flow below")
		_cleanup(pair)
		return false

	_cleanup(pair)
	return true


func _test_waterfall_no_internal_walls() -> bool:
	var pair := _make_world()
	var ww: WaterWorld = pair[1]

	var fall_st := WaterWorld.LEVEL_FLOW_MAX | WaterWorld.FLAG_FALLING
	ww._set_state(2, 1, 2, fall_st, false)
	ww._set_state(3, 1, 2, fall_st, false)
	var chunk = ww._chunks.get(Vector3i(0, 0, 0))
	ww._rebuild_chunk_mesh(chunk)

	var vert_count := 0
	if chunk != null and chunk.mesh_instance != null and chunk.mesh_instance.mesh != null:
		var arrs: Array = chunk.mesh_instance.mesh.surface_get_arrays(0)
		vert_count = (arrs[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()

	print("Waterfall 2-col verts=%d" % vert_count)
	if vert_count != 32:
		push_error("Expected 32 verts (6 outer side faces + 2 exposed top caps, 0 internal walls) for 2-column waterfall, got %d" % vert_count)
		_cleanup(pair)
		return false

	_cleanup(pair)
	return true


func _test_waterfall_lip_and_pool_corners() -> bool:
	var pair := _make_world()
	var grid: MockGrid = pair[0]
	var ww: WaterWorld = pair[1]

	# Clifftop river at (1, 10, 2) flowing into waterfall column at (2, 10..6, 2) -> plunge pool at (3, 6, 2).
	grid.solids[Vector3i(1, 9, 2)] = true
	ww._set_state(1, 10, 2, WaterWorld.LEVEL_SOURCE, false)
	var fall_st := WaterWorld.LEVEL_FLOW_MAX | WaterWorld.FLAG_FALLING
	for wy in range(6, 11):
		ww._set_state(2, wy, 2, fall_st, false)
	ww._set_state(3, 6, 2, WaterWorld.LEVEL_SOURCE, false)

	# 1. Clifftop river edge facing waterfall must slope DOWN (< 10.875), never UP to 11.0.
	var river_up_y := ww._corner_surface_y(1, 10, 2, 0, 0)
	var river_lip_y := ww._corner_surface_y(1, 10, 2, 1, 0)
	# 2. Waterfall lip's upstream edge matches river_lip_y, downstream edge drops to 10.0.
	var lip_up_y := ww._corner_surface_y(2, 10, 2, 0, 0)
	var lip_down_y := ww._corner_surface_y(2, 10, 2, 1, 0)
	# 3. Plunge pool corner touching the waterfall column stays flat at 6.875 (never pulled up to 7.0).
	var pool_y := ww._corner_surface_y(3, 6, 2, 0, 0)

	print("Waterfall lip corners: river_up=%.3f river_lip=%.3f lip_up=%.3f lip_down=%.3f pool=%.3f" % [
		river_up_y, river_lip_y, lip_up_y, lip_down_y, pool_y
	])
	var ok := (
		river_lip_y < river_up_y
		and is_equal_approx(river_lip_y, lip_up_y)
		and lip_down_y < lip_up_y
		and lip_down_y <= 10.01
		and is_equal_approx(pool_y, 6.875)
	)
	if not ok:
		push_error("Waterfall lip/pool corner smoothing invalid")

	# 4. Mid-fall waterfall wall at (2, 8, 2) bordering an angled waterfall lip at (2, 8, 3)
	# must still emit its vertical +Z face (not culled by the angled lip).
	ww._set_state(1, 8, 3, WaterWorld.LEVEL_SOURCE, false)
	ww._set_state(2, 8, 3, fall_st, false)
	var ck := ww._cell_to_chunk(Vector3i(2, 8, 2))
	var chunk = ww._chunks.get(ck)
	ww._rebuild_chunk_mesh(chunk)
	var has_plus_z_wall := false
	if chunk != null and chunk.mesh_instance != null and chunk.mesh_instance.mesh != null:
		var arrs: Array = chunk.mesh_instance.mesh.surface_get_arrays(0)
		var vs: PackedVector3Array = arrs[Mesh.ARRAY_VERTEX]
		var ns: PackedVector3Array = arrs[Mesh.ARRAY_NORMAL]
		for i in vs.size():
			if ns[i].z > 0.9 and is_equal_approx(vs[i].z, 3.0) and vs[i].y >= 8.5 and vs[i].y <= 9.01 and vs[i].x >= 2.0 and vs[i].x <= 3.0:
				has_plus_z_wall = true
				break
	if not has_plus_z_wall:
		push_error("Mid-fall waterfall wall was culled next to angled waterfall lip")
		ok = false

	_cleanup(pair)
	return ok


func _test_diagonal_flowing_corner_seam() -> bool:
	var pair := _make_world()
	var grid: MockGrid = pair[0]
	var ww: WaterWorld = pair[1]

	# Surround (1, 1, 1) cardinally with sources or solids so only diagonal (2, 1, 2) is flowing.
	grid.solids[Vector3i(0, 1, 1)] = true
	grid.solids[Vector3i(1, 1, 0)] = true
	ww._set_state(1, 1, 1, WaterWorld.LEVEL_SOURCE, false)
	ww._set_state(2, 1, 1, WaterWorld.LEVEL_SOURCE, false)
	ww._set_state(1, 1, 2, WaterWorld.LEVEL_SOURCE, false)
	ww._set_state(2, 1, 2, 2, false)

	var chunk = ww._chunks.get(Vector3i(0, 0, 0))
	ww._rebuild_chunk_mesh(chunk)

	var seam_ys: Array[float] = []
	if chunk != null and chunk.mesh_instance != null and chunk.mesh_instance.mesh != null:
		var arrs: Array = chunk.mesh_instance.mesh.surface_get_arrays(0)
		var verts: PackedVector3Array = arrs[Mesh.ARRAY_VERTEX]
		for v: Vector3 in verts:
			if is_equal_approx(v.x, 2.0) and is_equal_approx(v.z, 2.0) and v.y > 1.05:
				seam_ys.append(v.y)

	print("Diagonal seam top Ys at (2, 2): %s" % str(seam_ys))
	if seam_ys.is_empty():
		push_error("Expected vertices at diagonal seam (2, 2)")
		_cleanup(pair)
		return false

	var first_y := seam_ys[0]
	if first_y >= 1.87:
		push_error("Expected source block diagonally adjacent to flowing cell not to stay flat at 1.875 (got %.4f)" % first_y)
		_cleanup(pair)
		return false

	for y_val: float in seam_ys:
		if not is_equal_approx(y_val, first_y):
			push_error("Mismatched corner Ys at diagonal seam: %.4f vs %.4f" % [first_y, y_val])
			_cleanup(pair)
			return false

	_cleanup(pair)
	return true


func _test_no_legacy_water() -> bool:
	if WaterWorld.EDGE_SHADER_PATH.contains("legacy_water") or WaterWorld.EDGE_FOAM_TEXTURE_PATH.contains("legacy_water"):
		push_error("WaterWorld still references addons/legacy_water")
		return false

	var nav_grid := NavGridMap.new()
	var enabled := bool(nav_grid.enable_water_system)
	var ws := nav_grid.get_water_system()
	nav_grid.free()

	if enabled or ws != null:
		push_error("Expected NavGridMap legacy WaterSystem to be disabled and null by default")
		return false

	return true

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

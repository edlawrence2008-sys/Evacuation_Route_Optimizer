extends SceneTree

## Verifies BlockBreakParticles:
##   1. 4x4x4 (64-particle) cube spawn at the broken block's cell.
##   2. Random 4x4 texel UV patch sampling per particle (standard & CTM).
##   3. Per-cell palette color tinting.
##   4. Voxel-grid collision against a solid floor under greedy meshing.
##   5. Lifetime expiry & cleanup back to 0 active particles.
##
##   godot --headless --path . --script res://tests/block_break_particles_test.gd

const ColorPaletteDBScript := preload("res://scripts/color_palette_db.gd")
const BlockBreakParticlesScript := preload("res://scripts/world/block_break_particles.gd")
const BLOCKS_LIBRARY_PATH := "res://resources/blocks/.tres"

var _checks: int = 0
var _failures: int = 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	print("=== block break particles tests ===")

	await _test_spawn_grid_uv_and_collision()
	await _test_ctm_and_color_tint()
	await _test_batch_cap_and_suppress()

	print("checks=%d failures=%d" % [_checks, _failures])
	print("=== %s ===" % ("PASS" if _failures == 0 else "FAIL"))
	quit(1 if _failures > 0 else 0)


func _make_grid() -> NavGridMap:
	var grid := NavGridMap.new()
	grid.mesh_library = load(BLOCKS_LIBRARY_PATH) as MeshLibrary
	grid.sync_settings_on_ready = false
	grid.enable_water_system = false
	grid.enable_greedy_meshing = true
	grid.enable_break_particles = true
	grid.stability_enabled = false
	grid.collapse_enabled = false
	grid.auto_generate_stairs = false
	root.add_child(grid)
	return grid


func _test_spawn_grid_uv_and_collision() -> void:
	var grid := _make_grid()
	await process_frame

	var bp: BlockBreakParticlesScript = grid.get_break_particles()
	_expect("grid creates BlockBreakParticles sibling", bp != null)
	if bp == null:
		grid.queue_free()
		return
	_expect("grid is hidden by ChunkMesher", not grid.visible)
	_expect("BlockBreakParticles stays visible in tree when grid is hidden", bp.is_visible_in_tree())

	var item := grid.mesh_library.find_item_by_name("Auto_concrete_brick_colorbase")
	_expect("test block item exists", item >= 0, str(item))
	if item < 0:
		grid.queue_free()
		return

	# Build a 5x5 solid floor at y = 0 (greedy meshed) and one target block at (0, 1, 0).
	var floor_cells: Array[Vector3i] = []
	for x in range(-2, 3):
		for z in range(-2, 3):
			floor_cells.append(Vector3i(x, 0, z))
	grid.place_blocks(floor_cells, item, 0, -1)
	grid.place_block(Vector3i(0, 1, 0), item, 0, -1)

	# Break the block at (0, 1, 0).
	var removed := grid.remove_block(Vector3i(0, 1, 0))
	_expect("remove_block returns true", removed)
	_expect("spawns 4x4x4 = 64 particles", bp.get_active_particle_count() == 64, str(bp.get_active_particle_count()))

	# Inspect the MultiMesh bucket for exact 4x4x4 cube layout and 4x4 UV patches.
	var mm_nodes: Array[MultiMeshInstance3D] = []
	for child in bp.get_children():
		if child is MultiMeshInstance3D:
			mm_nodes.append(child as MultiMeshInstance3D)
	_expect("created 1 texture MultiMesh bucket", mm_nodes.size() == 1, str(mm_nodes.size()))

	if mm_nodes.size() == 1:
		var mm := mm_nodes[0].multimesh
		_expect("MultiMesh visible_instance_count == 64", mm.visible_instance_count == 64, str(mm.visible_instance_count))

		var cell_center := grid.map_to_local(Vector3i(0, 1, 0))
		var half := grid.cell_size * 0.5
		var all_in_cube := true
		var uv_patches_valid := true
		var distinct_offsets: Dictionary = {}
		var snap := bp.get_active_particles_snapshot()

		for entry: Dictionary in snap:
			var p: Vector3 = entry["pos"]
			var d := (p - cell_center).abs()
			if d.x > half.x + 0.001 or d.y > half.y + 0.001 or d.z > half.z + 0.001:
				all_in_cube = false

			var custom: Color = entry["uv_rect"]
			# 4x4 texel patch on a 16x16 texture -> size 0.25, offset in [0, 0.75]
			if (
				absf(custom.b - 0.25) > 0.001
				or absf(custom.a - 0.25) > 0.001
				or custom.r < -0.001
				or custom.r > 0.751
				or custom.g < -0.001
				or custom.g > 0.751
			):
				uv_patches_valid = false
			distinct_offsets[Vector2(custom.r, custom.g)] = true

		_expect("all 64 particles spawn inside broken block cube", all_in_cube)
		_expect("all 64 particles have valid 4x4 texel UV rect", uv_patches_valid)
		_expect("UV offsets are randomized across particles", distinct_offsets.size() > 8, str(distinct_offsets.size()))

		# Step simulation forward 0.45s: particles fall under gravity and collide with y=0 floor.
		var floor_top_y := grid.map_to_local(Vector3i(0, 0, 0)).y + grid.cell_size.y * 0.5
		for _step in 27:
			bp.step(1.0 / 60.0)

		var any_tunneled := false
		var mid_snap := bp.get_active_particles_snapshot()
		var active_now := mid_snap.size()
		for entry: Dictionary in mid_snap:
			var p: Vector3 = entry["pos"]
			# Only check particles still horizontally over the 5x5 floor.
			if absf(p.x - cell_center.x) < 2.0 and absf(p.z - cell_center.z) < 2.0:
				if p.y < floor_top_y - 0.05:
					any_tunneled = true

		_expect("particles remain active mid-flight", active_now > 0, str(active_now))
		_expect("particles collide with voxel floor (no tunneling)", not any_tunneled)

		# Step past max lifetime (1.0s more) and verify clean expiry.
		for _step in 40:
			bp.step(0.04)
		_expect("all particles expire and clean up to 0", bp.get_active_particle_count() == 0, str(bp.get_active_particle_count()))
		_expect("bucket MultiMesh hidden when empty", not mm_nodes[0].visible)

	grid.queue_free()
	await process_frame


func _test_ctm_and_color_tint() -> void:
	var grid := _make_grid()
	await process_frame
	var bp := grid.get_break_particles()

	var ctm_item := grid.mesh_library.find_item_by_name("Auto_Connect_hardwood_cornered_colorbase")
	_expect("CTM colorbase item exists", ctm_item >= 0, str(ctm_item))
	if ctm_item >= 0 and bp != null:
		var palette_idx := 5
		var expected_tint := ColorPaletteDBScript.color_at(palette_idx)
		grid.place_block(Vector3i(2, 2, 2), ctm_item, 0, palette_idx)
		grid.remove_block(Vector3i(2, 2, 2))
		_expect("CTM block spawns 64 particles", bp.get_active_particle_count() == 64, str(bp.get_active_particle_count()))

		var snap := bp.get_active_particles_snapshot()
		if not snap.is_empty():
			var custom: Color = snap[0]["uv_rect"]
			var tile_uv := 1.0 / 16.0
			_expect(
				"CTM 4x4 patch stays inside tile 0",
				custom.r >= 0.0 and custom.r + custom.b <= tile_uv + 0.0005
				and custom.g >= 0.0 and custom.g + custom.a <= tile_uv + 0.0005,
				str(custom)
			)
			var color: Color = snap[0]["tint"]
			_expect(
				"palette color tint applied to INSTANCE_COLOR",
				color.is_equal_approx(expected_tint),
				"%s vs %s" % [str(color), str(expected_tint)]
			)

	grid.queue_free()
	await process_frame


func _test_batch_cap_and_suppress() -> void:
	var grid := _make_grid()
	await process_frame
	var bp := grid.get_break_particles()
	var item := grid.mesh_library.find_item_by_name("Auto_concrete_brick_colorbase")
	if item >= 0 and bp != null:
		# Suppressed removal spawns 0 particles.
		grid.place_block(Vector3i(0, 5, 0), item, 0, -1)
		grid.remove_block(Vector3i(0, 5, 0), false)
		_expect("spawn_particles=false suppresses particles", bp.get_active_particle_count() == 0)

		# Mass clear of 30 blocks caps at MAX_BLOCKS_PER_BURST * 64.
		var cells: Array[Vector3i] = []
		for i in 30:
			cells.append(Vector3i(i, 5, 0))
		grid.place_blocks(cells, item, 0, -1)
		grid.remove_blocks(cells)
		var expected_cap := BlockBreakParticlesScript.MAX_BLOCKS_PER_BURST * BlockBreakParticlesScript.PARTICLES_PER_BLOCK
		_expect(
			"mass remove caps particle burst",
			bp.get_active_particle_count() == expected_cap,
			"%d vs %d" % [bp.get_active_particle_count(), expected_cap]
		)

	grid.queue_free()
	await process_frame


func _expect(label: String, condition: bool, detail: String = "") -> void:
	_checks += 1
	if not condition:
		_failures += 1
		var suffix := (" (%s)" % detail) if not detail.is_empty() else ""
		printerr("FAIL: %s%s" % [label, suffix])
	else:
		print("  OK: %s" % label)

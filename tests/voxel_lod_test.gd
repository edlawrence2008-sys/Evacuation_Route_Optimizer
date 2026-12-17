extends SceneTree

## Tests Voxy-style 3D cubic voxel LOD super-chunks (LOD1 2x2x2 and LOD2 4x4x4):
##   1. 3D architecture preservation (overhangs and ceilings keep underside faces).
##   2. Super-chunk merging, single vertex-colored surface, and shadow flags.
##   3. Mixed-LOD boundary isolation and collision only on LOD0.
##   4. Clean opt-in /lod toggle cleanup without leaked nodes or jobs.
##
##   godot --headless --path . --script res://tests/voxel_lod_test.gd

const VoxelLodCacheScript := preload("res://scripts/world/VoxelLodCache.gd")
const ChunkStoreScript := preload("res://scripts/world/ChunkFileStore.gd")

const TEST_LOD_CACHE_DIR := "user://test_voxel_lod_cache"
const TEST_STREAMER_STORE_DIR := "user://test_voxel_lod_streamer"

var _checks: int = 0
var _failures: int = 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	print("=== voxel LOD tests ===")

	await _test_3d_architecture_preservation()
	await _test_super_chunk_merging_and_shadows()
	await _test_mixed_lod_and_toggle_cleanup()
	_test_disk_lod_cache_round_trip()
	await _test_decoupled_unloaded_chunk_rendering()
	await _test_additive_streamer_radius_and_backfill()
	await _test_atomic_coverage_handoff()

	print("checks=%d failures=%d" % [_checks, _failures])
	print("=== %s ===" % ("PASS" if _failures == 0 else "FAIL"))
	quit(1 if _failures > 0 else 0)


func _test_3d_architecture_preservation() -> void:
	var grid := _make_grid("VoxelLod3DGrid")
	var mesher := grid.get_mesher()
	if mesher == null:
		_expect("3d: mesher exists", false, "")
		await _free_grid(grid, null)
		return

	mesher.lod0_radius_chunks = 0
	mesher.lod1_radius_chunks = 4
	mesher.set_lod_enabled(true)

	# Build a 2-storey hollow structure with an elevated overhang at chunk (2, 0),
	# outside lod0_radius_chunks = 0 so it renders at LOD1 (2x2x2 coarse voxels).
	var cx: int = 2 * NavGridMap.CHUNK_SIZE
	for x in range(cx + 2, cx + 10):
		for z in range(2, 10):
			grid.place_block(Vector3i(x, 0, z), 0, 0)
			grid.place_block(Vector3i(x, 1, z), 0, 0)
	for x in range(cx + 2, cx + 10):
		for z in [2, 3, 8, 9]:
			for y in range(2, 6):
				grid.place_block(Vector3i(x, y, z), 1, 0)
	# Elevated roof extending out as an overhang into z = 10..13 (y = 6..7)
	for x in range(cx + 2, cx + 10):
		for z in range(2, 14):
			grid.place_block(Vector3i(x, 6, z), 2, 0)
			grid.place_block(Vector3i(x, 7, z), 2, 0)

	mesher.set_view_center(Vector2i.ZERO, 6)
	await _pump_frames(30)

	var root_node := mesher.get_chunk_root()
	var region_node := root_node.get_node_or_null("LodRegion_L1_1_0") as MeshInstance3D
	_expect("3d: LOD1 super-chunk node created", region_node != null, "")

	if region_node != null and region_node.mesh != null:
		var mesh := region_node.mesh as ArrayMesh
		_expect("3d: single surface vertex-colored mesh", mesh.get_surface_count() == 1, str(mesh.get_surface_count()))
		var arrays := mesh.surface_get_arrays(0)
		var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var colors: PackedColorArray = arrays[Mesh.ARRAY_COLOR]
		_expect("3d: mesh has vertex colors", colors.size() == verts.size() and verts.size() > 0, "")

		var has_underside := false
		var high_downward_faces := 0
		for i: int in normals.size():
			if normals[i].y < -0.5:
				has_underside = true
				if verts[i].y > 4.5:
					high_downward_faces += 1

		_expect("3d: overhang/ceiling emits underside -Y faces", has_underside, "")
		_expect("3d: elevated roof underside preserved at y>4.5", high_downward_faces >= 4, str(high_downward_faces))

	await _free_grid(grid, mesher)


func _test_super_chunk_merging_and_shadows() -> void:
	var grid := _make_grid("VoxelLodMergeGrid")
	var mesher := grid.get_mesher()
	if mesher == null:
		_expect("merge: mesher exists", false, "")
		await _free_grid(grid, null)
		return

	mesher.lod0_radius_chunks = 0
	mesher.lod1_radius_chunks = 2
	mesher.lod1_cast_shadows = true
	mesher.lod2_cast_shadows = false
	mesher.set_lod_enabled(true)

	# Populate a 4x4 chunk quadrant (cx 1..4, cz 1..4). Chunks closer than
	# distance 2 use LOD1 (2x2 super-chunks); outer chunks use LOD2 (4x4).
	for cx in range(1, 5):
		for cz in range(1, 5):
			var ox: int = cx * NavGridMap.CHUNK_SIZE
			var oz: int = cz * NavGridMap.CHUNK_SIZE
			for x in range(ox, ox + NavGridMap.CHUNK_SIZE):
				for z in range(oz, oz + NavGridMap.CHUNK_SIZE):
					grid.place_block(Vector3i(x, 0, z), 0, 0)
					grid.place_block(Vector3i(x, 1, z), 0, 0)
					grid.place_block(Vector3i(x, 2, z), 1, 0)
					grid.place_block(Vector3i(x, 3, z), 1, 0)

	mesher.set_view_center(Vector2i.ZERO, 8)
	await _pump_frames(40)

	var stats := grid.get_chunk_lod_stats()
	var populated := grid.get_populated_chunks().size()
	_expect("merge: all populated chunks accounted for", int(stats.get("meshed", 0)) == populated, str(stats))
	_expect("merge: LOD1 and LOD2 chunks both present", int(stats.get("lod1", 0)) > 0 and int(stats.get("lod2", 0)) > 0, str(stats))
	_expect(
		"merge: region nodes fewer than chunks",
		int(stats.get("lod_regions", 0)) > 0 and int(stats.get("lod_regions", 0)) < populated,
		str(stats)
	)
	_expect("merge: zero collision bodies outside LOD0", int(stats.get("collision", 0)) == 0, str(stats))

	var root_node := mesher.get_chunk_root()
	var checked_lod1 := false
	var checked_lod2 := false
	for child in root_node.get_children():
		if not (child is MeshInstance3D):
			continue
		var mi := child as MeshInstance3D
		if mi.name.begins_with("LodRegion_L1_"):
			checked_lod1 = true
			_expect("merge: LOD1 shadow casting matches setting", mi.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_ON, mi.name)
			_expect("merge: LOD1 has 1 surface", mi.mesh != null and mi.mesh.get_surface_count() == 1, mi.name)
		elif mi.name.begins_with("LodRegion_L2_"):
			checked_lod2 = true
			_expect("merge: LOD2 shadow casting disabled by default", mi.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF, mi.name)
			_expect("merge: LOD2 has 1 surface", mi.mesh != null and mi.mesh.get_surface_count() == 1, mi.name)

	_expect("merge: verified both L1 and L2 region nodes", checked_lod1 and checked_lod2, "")

	await _free_grid(grid, mesher)


func _test_mixed_lod_and_toggle_cleanup() -> void:
	var grid := _make_grid("VoxelLodToggleGrid")
	var mesher := grid.get_mesher()
	if mesher == null:
		_expect("toggle: mesher exists", false, "")
		await _free_grid(grid, null)
		return

	mesher.lod0_radius_chunks = 0
	mesher.lod1_radius_chunks = 3
	mesher.set_lod_enabled(true)

	# Region (1, 0, 0) owns chunks (0,0), (1,0), (0,1), (1,1).
	# With lod0_radius_chunks = 0 around (0,0), chunk (0,0) is LOD0 while
	# (1,0), (0,1), (1,1) are LOD1 in the SAME super-chunk region!
	for cx in range(0, 2):
		for cz in range(0, 2):
			var ox: int = cx * NavGridMap.CHUNK_SIZE
			var oz: int = cz * NavGridMap.CHUNK_SIZE
			for x in range(ox, ox + NavGridMap.CHUNK_SIZE):
				for z in range(oz, oz + NavGridMap.CHUNK_SIZE):
					grid.place_block(Vector3i(x, 0, z), 0, 0)
					grid.place_block(Vector3i(x, 1, z), 0, 0)

	mesher.set_view_center(Vector2i.ZERO, 4)
	await _pump_frames(40)

	var stats := grid.get_chunk_lod_stats()
	_expect("mixed: LOD0 chunk (0,0) has collision", mesher.has_chunk_collision(Vector2i(0, 0)), "")
	_expect("mixed: LOD1 chunk (1,0) has no collision", not mesher.has_chunk_collision(Vector2i(1, 0)), "")
	_expect("mixed: 1 LOD0 + 3 LOD1 meshed", int(stats.get("lod0", 0)) == 1 and int(stats.get("lod1", 0)) == 3, str(stats))

	var root_node := mesher.get_chunk_root()
	var lod1_region := root_node.get_node_or_null("LodRegion_L1_0_0") as MeshInstance3D
	_expect("mixed: shared region node exists", lod1_region != null, "")
	if lod1_region != null and lod1_region.mesh != null:
		var verts: PackedVector3Array = lod1_region.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
		var in_lod0_footprint := false
		for v: Vector3 in verts:
			if v.x < 15.99 and v.z < 15.99:
				in_lod0_footprint = true
				break
		_expect("mixed: LOD1 region excludes LOD0 (0,0) footprint", not in_lod0_footprint, "")

	# Disabling LOD should free all LodRegion_* nodes and rebuild all 4 as LOD0.
	mesher.set_lod_enabled(false)
	await _pump_frames(40)

	var post_stats := grid.get_chunk_lod_stats()
	var remaining_regions := 0
	for child in root_node.get_children():
		if child.name.begins_with("LodRegion_") and not child.is_queued_for_deletion():
			remaining_regions += 1

	_expect("toggle: no LodRegion nodes remain after /lod off", remaining_regions == 0, str(remaining_regions))
	_expect("toggle: all 4 chunks restored to LOD0", int(post_stats.get("lod0", 0)) == 4 and int(post_stats.get("lod_regions", 0)) == 0, str(post_stats))

	await _free_grid(grid, mesher)


func _test_disk_lod_cache_round_trip() -> void:
	_remove_dir(TEST_LOD_CACHE_DIR)
	var cache := VoxelLodCacheScript.new(TEST_LOD_CACHE_DIR)
	var chunk := Vector2i(-3, 4)
	var mip1: Dictionary = {
		Vector3i(-24, 0, 32): 0,
		Vector3i(-23, 2, 33): 2,
	}
	var mip2: Dictionary = {
		Vector3i(-12, 0, 16): 0,
		Vector3i(-12, 1, 16): 2,
	}

	_expect("cache: save returns true", cache.save_chunk_mips(chunk, mip1, mip2), "")
	_expect("cache: has_chunk true", cache.has_chunk(chunk), "")
	var listed: Dictionary = cache.list_chunks()
	_expect("cache: list_chunks finds (-3, 4)", listed.has(chunk), str(listed))

	var reloaded: Dictionary = cache.load_chunk_mips(chunk)
	_expect("cache: mip1 exact match", reloaded.get("mip1", {}) == mip1, str(reloaded.get("mip1", {})))
	_expect("cache: mip2 exact match", reloaded.get("mip2", {}) == mip2, str(reloaded.get("mip2", {})))

	cache.delete_chunk(chunk)
	_expect("cache: delete removes chunk", not cache.has_chunk(chunk), "")
	_remove_dir(TEST_LOD_CACHE_DIR)


func _test_decoupled_unloaded_chunk_rendering() -> void:
	_remove_dir(TEST_LOD_CACHE_DIR)
	var cache := VoxelLodCacheScript.new(TEST_LOD_CACHE_DIR)

	var grid := _make_grid("VoxelLodDecoupledGrid")
	var mesher := grid.get_mesher()
	if mesher == null:
		_expect("decoupled: mesher exists", false, "")
		await _free_grid(grid, null)
		_remove_dir(TEST_LOD_CACHE_DIR)
		return

	mesher.set_lod_cache(cache)

	# Populate 2 distant chunks: (2, 0) in LOD1 band and (5, 0) in LOD2 band.
	var test_chunks: Array[Vector2i] = [Vector2i(2, 0), Vector2i(5, 0)]
	for c: Vector2i in test_chunks:
		var ox: int = c.x * NavGridMap.CHUNK_SIZE
		var oz: int = c.y * NavGridMap.CHUNK_SIZE
		for x in range(ox, ox + 8):
			for z in range(oz, oz + 8):
				grid.place_block(Vector3i(x, 0, z), 0, 0)
				grid.place_block(Vector3i(x, 1, z), 1, 0)
		var saved_ok: bool = mesher.save_chunk_lod_to_cache(c)
		_expect("decoupled: cached chunk %s" % c, saved_ok, "")
		grid.mark_chunk_clean(c)
		grid.unload_chunk(c, false, false)

	_expect("decoupled: NavGridMap holds 0 loaded chunks", grid.get_populated_chunks().is_empty(), str(grid.get_populated_chunks()))

	mesher.lod0_radius_chunks = 1
	mesher.lod1_radius_chunks = 3
	mesher.set_lod_enabled(true)
	mesher.set_view_center(Vector2i.ZERO, 8)
	await _pump_frames(30)

	var stats := grid.get_chunk_lod_stats()
	_expect("decoupled: LOD1 and LOD2 render from disk without loaded chunks", int(stats.get("lod1", 0)) == 1 and int(stats.get("lod2", 0)) == 1, str(stats))
	_expect("decoupled: zero collision bodies on cached far chunks", int(stats.get("collision", 0)) == 0, str(stats))
	_expect("decoupled: cached chunk count reported", int(stats.get("lod_cached_chunks", 0)) == 2, str(stats))

	var root_node := mesher.get_chunk_root()
	_expect("decoupled: L1 region mesh built from disk", root_node.get_node_or_null("LodRegion_L1_1_0") != null, "")
	_expect("decoupled: L2 region mesh built from disk", root_node.get_node_or_null("LodRegion_L2_1_0") != null, "")

	await _free_grid(grid, mesher)
	_remove_dir(TEST_LOD_CACHE_DIR)


func _test_additive_streamer_radius_and_backfill() -> void:
	_remove_dir(TEST_STREAMER_STORE_DIR)

	# Pre-save a distant chunk (5, 0) to disk before ChunkStreamer starts so we
	# verify cold .chunk -> .lod backfill + rendering outside load_radius_chunks.
	var seed_grid := _make_grid("SeedGrid")
	var far_chunk := Vector2i(5, 0)
	var ox: int = far_chunk.x * NavGridMap.CHUNK_SIZE
	for x in range(ox, ox + 8):
		for z in range(0, 8):
			seed_grid.place_block(Vector3i(x, 0, z), 2, 0)
			seed_grid.place_block(Vector3i(x, 1, z), 2, 0)
	var raw_store := ChunkStoreScript.new(TEST_STREAMER_STORE_DIR)
	raw_store.save_chunk(far_chunk, seed_grid.serialize_chunk(far_chunk))
	await _free_grid(seed_grid, seed_grid.get_mesher())

	var container := Node3D.new()
	container.name = "AdditiveLodTestContainer"
	root.add_child(container)

	var player := Node3D.new()
	player.name = "Player"
	player.position = Vector3.ZERO
	container.add_child(player)

	var grid := NavGridMap.new()
	grid.sync_settings_on_ready = false
	grid.name = "GridMap"
	grid.mesh_library = _make_library()
	grid.cell_size = Vector3.ONE
	grid.enable_greedy_meshing = true
	grid.enable_flow_fields = false
	grid.auto_generate_stairs = false
	grid.wall_force_enabled = false
	container.add_child(grid)

	var streamer := ChunkStreamer.new()
	streamer.name = "ChunkStreamer"
	streamer.player_path = NodePath("../Player")
	streamer.grid_path = NodePath("../GridMap")
	streamer.chunk_store_dir = TEST_STREAMER_STORE_DIR
	streamer.mesh_radius_chunks = 2
	streamer.load_radius_chunks = 2
	streamer.unload_radius_chunks = 3
	streamer.nav_radius_chunks = 1
	streamer.lod1_extra_chunks = 2
	streamer.lod2_extra_chunks = 3
	streamer.lod_override = 1
	container.add_child(streamer)

	var mesher := grid.get_mesher()
	_expect("additive: lod_override=1 enables LOD", mesher != null and mesher.is_lod_enabled(), "")
	_expect("additive: lod0 keeps settings mesh_radius (2)", mesher != null and mesher.lod0_radius_chunks == 2, str(mesher.lod0_radius_chunks if mesher != null else -1))
	_expect("additive: lod1 = settings + lod1_extra (4)", mesher != null and mesher.lod1_radius_chunks == 4, str(mesher.lod1_radius_chunks if mesher != null else -1))
	_expect("additive: total mesh_radius = 2 + 2 + 3 (7)", mesher != null and mesher.mesh_radius_chunks == 7, str(mesher.mesh_radius_chunks if mesher != null else -1))

	await _pump_frames(25)

	var lod_cache := VoxelLodCacheScript.new(TEST_STREAMER_STORE_DIR + "/lod")
	_expect("backfill: far saved chunk (5,0) converted to .lod", lod_cache.has_chunk(far_chunk), "")
	_expect("backfill: far chunk stayed unloaded in NavGridMap", not streamer.is_chunk_loaded(far_chunk), "")
	var stats := grid.get_chunk_lod_stats()
	_expect("backfill: far chunk rendered as LOD2", int(stats.get("lod2", 0)) >= 1, str(stats))

	# Turning /lod off restores settings mesh_radius cleanly.
	streamer.lod_override = 0
	streamer.refresh_streaming()
	await _pump_frames(10)
	_expect("additive: /lod off disables LOD", mesher != null and not mesher.is_lod_enabled(), "")
	_expect("additive: /lod off restores mesh_radius (2)", mesher != null and mesher.mesh_radius_chunks == 2, str(mesher.mesh_radius_chunks if mesher != null else -1))

	var chunk_root: Node3D = mesher.get_chunk_root() if mesher != null else null
	container.free()
	if is_instance_valid(chunk_root):
		chunk_root.free()
	await process_frame
	_remove_dir(TEST_STREAMER_STORE_DIR)


func _remove_dir(path: String) -> void:
	var abs_path: String = ProjectSettings.globalize_path(path)
	if not DirAccess.dir_exists_absolute(abs_path):
		return
	var dir := DirAccess.open(abs_path)
	if dir == null:
		return
	dir.list_dir_begin()
	var entry: String = dir.get_next()
	while not entry.is_empty():
		if entry != "." and entry != "..":
			var sub: String = abs_path.path_join(entry)
			if dir.current_is_dir():
				_remove_dir(sub)
			else:
				DirAccess.remove_absolute(sub)
		entry = dir.get_next()
	dir.list_dir_end()
	DirAccess.remove_absolute(abs_path)


func _pump_frames(count: int) -> void:
	for _i in count:
		await process_frame
	await physics_frame


func _free_grid(grid: NavGridMap, mesher: ChunkMesher) -> void:
	var chunk_root: Node3D = mesher.get_chunk_root() if mesher != null else null
	if is_instance_valid(grid):
		grid.free()
	if is_instance_valid(chunk_root):
		chunk_root.free()
	await process_frame


func _make_grid(node_name: String) -> NavGridMap:
	var grid := NavGridMap.new()
	grid.sync_settings_on_ready = false
	grid.name = node_name
	grid.mesh_library = _make_library()
	grid.cell_size = Vector3.ONE
	grid.enable_greedy_meshing = true
	grid.enable_flow_fields = false
	grid.auto_generate_stairs = false
	grid.wall_force_enabled = false
	root.add_child(grid)
	return grid


func _make_library() -> MeshLibrary:
	var library := MeshLibrary.new()
	var colors: Array[Color] = [
		Color(0.35, 0.38, 0.42, 1.0),
		Color(0.75, 0.30, 0.25, 1.0),
		Color(0.25, 0.55, 0.30, 1.0),
	]
	var shape := BoxShape3D.new()
	shape.size = Vector3.ONE

	for item in colors.size():
		var mat := StandardMaterial3D.new()
		mat.albedo_color = colors[item]
		var box := BoxMesh.new()
		box.size = Vector3.ONE
		box.surface_set_material(0, mat)

		library.create_item(item)
		library.set_item_name(item, "LodCube%d" % item)
		library.set_item_mesh(item, box)
		library.set_item_shapes(item, [shape, Transform3D.IDENTITY])

	return library


func _test_atomic_coverage_handoff() -> void:
	var grid := _make_grid("VoxelLodHandoffGrid")
	var mesher := grid.get_mesher()
	if mesher == null:
		_expect("handoff: mesher exists", false, "")
		await _free_grid(grid, null)
		return

	# Disable threading so we can inspect the exact intermediate state between
	# set_view_center() and mesh commits deterministically.
	mesher.threaded_meshing = false
	mesher.max_builds_per_frame = 1
	mesher.lod0_radius_chunks = 1
	mesher.lod1_radius_chunks = 4
	mesher.set_lod_enabled(true)

	# Populate a single chunk at (2, 0) — initially at LOD1 (distance 2 > lod0_radius 1).
	var target_chunk := Vector2i(2, 0)
	var ox: int = target_chunk.x * NavGridMap.CHUNK_SIZE
	for x in range(ox, ox + NavGridMap.CHUNK_SIZE):
		for z in range(0, NavGridMap.CHUNK_SIZE):
			grid.place_block(Vector3i(x, 0, z), 0, 0)

	mesher.set_view_center(Vector2i.ZERO, 6)
	await _pump_frames(20)

	var root_node := mesher.get_chunk_root()
	var region_node := root_node.get_node_or_null("LodRegion_L1_1_0") as MeshInstance3D
	_expect("handoff: LOD1 region built before approach", region_node != null and region_node.visible, "")
	_expect("handoff: LOD0 chunk not built while at LOD1", not mesher.has_chunk_mesh(target_chunk), "")

	# Verify distance-discard dither is disabled and depth_bias is enabled on LOD1 material.
	if region_node != null and region_node.mesh != null:
		var smat := region_node.mesh.surface_get_material(0) as ShaderMaterial
		_expect(
			"handoff: LOD1 shader fade disabled and depth_bias > 0",
			smat != null
			and is_equal_approx(float(smat.get_shader_parameter("fade_start")), 0.0)
			and is_equal_approx(float(smat.get_shader_parameter("fade_end")), 0.0)
			and float(smat.get_shader_parameter("depth_bias")) > 0.0,
			""
		)

	# 1) APPROACH (1 -> 0): Move view center to (2, 0). Immediately after
	# set_view_center() (before any process frames build LOD0), the LOD1 region
	# MUST still exist so sky never shows through.
	mesher.set_view_center(target_chunk, 6)
	var still_present_before_lod0 := root_node.get_node_or_null("LodRegion_L1_1_0") as MeshInstance3D
	_expect(
		"handoff: LOD1 stays alive immediately after approach before LOD0 commits",
		still_present_before_lod0 != null and still_present_before_lod0.visible,
		""
	)

	# Pump frames so LOD0 commits and then LOD1 prunes cleanly.
	await _pump_frames(25)
	_expect("handoff: LOD0 chunk committed after approach", mesher.has_chunk_mesh(target_chunk), "")
	var pruned_after_lod0 := root_node.get_node_or_null("LodRegion_L1_1_0") as MeshInstance3D
	_expect(
		"handoff: LOD1 pruned cleanly after LOD0 committed",
		pruned_after_lod0 == null or not pruned_after_lod0.visible,
		""
	)

	# 2) RETREAT (0 -> 1): Move view center back to (0, 0). Immediately after
	# set_view_center(), LOD0 MUST still be present until LOD1 commits.
	mesher.set_view_center(Vector2i.ZERO, 6)
	_expect(
		"handoff: LOD0 stays alive immediately after retreat before LOD1 commits",
		mesher.has_chunk_mesh(target_chunk),
		""
	)

	await _pump_frames(25)
	var rebuilt_lod1 := root_node.get_node_or_null("LodRegion_L1_1_0") as MeshInstance3D
	_expect("handoff: LOD1 rebuilt after retreat", rebuilt_lod1 != null and rebuilt_lod1.visible, "")
	_expect(
		"handoff: LOD0 dropped cleanly after LOD1 committed",
		not mesher.has_chunk_mesh(target_chunk),
		""
	)

	await _free_grid(grid, mesher)


func _expect(label: String, condition: bool, detail: String = "") -> void:
	_checks += 1
	if condition:
		print("  PASS  " + label)
		return
	_failures += 1
	print("  FAIL  " + label + ("" if detail.is_empty() else "  [" + detail + "]"))

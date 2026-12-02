extends SceneTree

## Verification & benchmark suite for pure-GDScript large-world optimizations:
## 1. VoxelSectionStore fill_column_range / is_uniform_solid / border strips.
## 2. Zero-Dictionary generate_into_store vs generate_column bit-for-bit parity.
## 3. ChunkMesher enclosed-section skip + flat snap_opaque parity.
## 4. Multithreaded ChunkStreamer load & clean shutdown.
## 5. Direct-sampled LOD3 (8x) and LOD4 (16x) horizon rings with zero .lod disk bloat.

const VoxelStoreScript = preload("res://scripts/world/VoxelSectionStore.gd")
const HeightmapGenScript = preload("res://scripts/world/HeightmapTerrainGenerator.gd")
const FlatGenScript = preload("res://scripts/world/FlatGenerator.gd")
const PngGenScript = preload("res://scripts/world/PngMapGenerator.gd")
const RecipeScript = preload("res://scripts/world/WorldRecipe.gd")
const StreamerScript = preload("res://scripts/world/ChunkStreamer.gd")
const LodCacheScript = preload("res://scripts/world/VoxelLodCache.gd")
const BlockIdsScript = preload("res://scripts/world/block_ids.gd")

const TEST_DIR := "user://test_large_world_perf_store"
const TEST_PNG := "user://test_large_world_perf.png"

var _checks: int = 0
var _failures: int = 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	_test_section_store_batch_ops()
	_test_generator_store_parity()
	await _test_mesher_section_skip_and_opaque_culling()
	await _test_threaded_streamer_and_far_lods()

	print("checks=%d failures=%d" % [_checks, _failures])
	if _failures == 0:
		print("=== PASS ===")
	quit(1 if _failures > 0 else 0)


func _expect(label: String, condition: bool, detail: String = "") -> void:
	_checks += 1
	if condition:
		return
	_failures += 1
	if detail.is_empty():
		print("FAIL: %s" % label)
	else:
		print("FAIL: %s (%s)" % [label, detail])


func _make_library() -> MeshLibrary:
	var lib := MeshLibrary.new()
	var box := BoxMesh.new()
	box.size = Vector3.ONE
	var opaque_mat := StandardMaterial3D.new()
	opaque_mat.albedo_color = Color(0.45, 0.55, 0.4)
	box.material = opaque_mat

	for id: int in [1, 44, 45, 46]:
		lib.create_item(id)
		lib.set_item_mesh(id, box)
		lib.set_item_name(id, "block_%d" % id)
	return lib


func _test_section_store_batch_ops() -> void:
	var store_a = VoxelStoreScript.new()
	var store_b = VoxelStoreScript.new()
	var chunk := Vector2i(2, -1)
	var origin: Vector2i = chunk * VoxelStoreScript.SIZE

	for lx in VoxelStoreScript.SIZE:
		for lz in VoxelStoreScript.SIZE:
			store_a.fill_column_range(chunk, lx, lz, -32, -1, 44, 0)
			for y in range(-32, 0):
				store_b.set_cell(Vector3i(origin.x + lx, y, origin.y + lz), 44, 0)

	_expect("store: section -2 uniform solid", store_a.get_section_uniform_item(chunk, -2) == 44)
	_expect("store: section -1 uniform solid", store_a.get_section_uniform_item(chunk, -1) == 44)
	_expect("store: empty section returns -1", store_a.get_section_uniform_item(chunk, 3) == -1)

	var blob_a: PackedByteArray = store_a.serialize_column_compressed(chunk)
	var blob_b: PackedByteArray = store_b.serialize_column_compressed(chunk)
	_expect("store: fill_column_range compressed blob matches set_cell", blob_a == blob_b)

	var sy_list: PackedInt32Array = store_a.get_column_section_ys(chunk)
	_expect("store: get_column_section_ys count == 2", sy_list.size() == 2 and sy_list[0] == -2 and sy_list[1] == -1, str(sy_list))

	var strip_y: Array = []
	var strip_other: Array = []
	var strip_vals: Array = []
	store_a.get_column_border_strip(chunk, true, 15, strip_y, strip_other, strip_vals)
	_expect("store: border strip cell count == 512", strip_y.size() == 512, str(strip_y.size()))
	if not strip_vals.is_empty():
		_expect("store: border strip unpack item == 44", VoxelStoreScript.unpack_item(int(strip_vals[0])) == 44)

	var cells_a: Array = []
	var vals_a: Array = []
	store_a.get_column_cells_and_values(chunk, cells_a, vals_a)
	_expect("store: get_column_cells_and_values count == 8192", cells_a.size() == 8192 and vals_a.size() == 8192, str(cells_a.size()))


func _test_generator_store_parity() -> void:
	var ctx := {"chunk_size": 16, "min_y": -256, "max_y": 255}

	# 1. HeightmapTerrainGenerator (unbounded, elevation_materials, step slabs, depth)
	var hgen = HeightmapGenScript.new()
	hgen.noise_seed = 4242
	hgen.unbounded = true
	hgen.amplitude = 14.0
	hgen.scale = 48.0
	hgen.enforce_walkable_slope = false
	hgen.world_depth_enabled = true
	hgen.world_depth_y = -16
	hgen.elevation_materials = true
	hgen.step_slabs_enabled = true
	hgen.prepare_for_threads()

	for chunk: Vector2i in [Vector2i.ZERO, Vector2i(-2, 3)]:
		var expected_store = VoxelStoreScript.new()
		for entry: Dictionary in hgen.generate_column(chunk, ctx):
			expected_store.set_cell(
				entry["position"],
				int(entry["item"]),
				int(entry.get("orientation", 0))
			)
		var fast_store = VoxelStoreScript.new()
		hgen.generate_into_store(chunk, fast_store, ctx)
		_expect(
			"parity heightmap chunk %s blob matches" % [chunk],
			fast_store.serialize_column_compressed(chunk) == expected_store.serialize_column_compressed(chunk)
		)

	# 2. FlatGenerator (solid column)
	var fgen = FlatGenScript.new()
	fgen.infinite = true
	fgen.fill = FlatGenScript.Fill.SOLID_COLUMN
	fgen.column_depth = 5
	fgen.floor_y = 2
	fgen.prepare_for_threads()
	var f_expected = VoxelStoreScript.new()
	for entry: Dictionary in fgen.generate_column(Vector2i(1, -1), ctx):
		f_expected.set_cell(entry["position"], int(entry["item"]), int(entry.get("orientation", 0)))
	var f_fast = VoxelStoreScript.new()
	fgen.generate_into_store(Vector2i(1, -1), f_fast, ctx)
	_expect(
		"parity flat solid column blob matches",
		f_fast.serialize_column_compressed(Vector2i(1, -1)) == f_expected.serialize_column_compressed(Vector2i(1, -1))
	)

	# 3. PngMapGenerator
	var img := Image.create(4, 4, false, Image.FORMAT_RGBA8)
	img.fill(Color(0.5, 0.5, 0.5, 1.0))
	var save_err: int = img.save_png(TEST_PNG)
	_expect("png test fixture saved", save_err == OK, str(save_err))
	var pgen = PngGenScript.new()
	pgen.image_path = TEST_PNG
	pgen.mode = PngGenScript.Mode.HEIGHT
	pgen.blocks_per_pixel = 4
	pgen.world_depth_enabled = true
	pgen.world_depth_y = -16
	pgen.prepare_for_threads()
	var p_expected = VoxelStoreScript.new()
	for entry: Dictionary in pgen.generate_column(Vector2i.ZERO, ctx):
		p_expected.set_cell(entry["position"], int(entry["item"]), int(entry.get("orientation", 0)))
	var p_fast = VoxelStoreScript.new()
	pgen.generate_into_store(Vector2i.ZERO, p_fast, ctx)
	_expect(
		"parity png map chunk (0,0) blob matches",
		p_fast.serialize_column_compressed(Vector2i.ZERO) == p_expected.serialize_column_compressed(Vector2i.ZERO)
	)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_PNG))


func _test_mesher_section_skip_and_opaque_culling() -> void:
	var grid := NavGridMap.new()
	grid.sync_settings_on_ready = false
	grid.name = "TestGridSkip"
	grid.mesh_library = _make_library()
	grid.cell_size = Vector3.ONE
	grid.enable_greedy_meshing = true
	grid.enable_flow_fields = false
	grid.auto_generate_stairs = false
	grid.wall_force_enabled = false
	root.add_child(grid)
	await process_frame

	var mesher := grid.get_mesher()
	_expect("mesher skip: exists", mesher != null)
	if mesher == null:
		grid.free()
		return

	# Populate a 3x3 chunk block with 3 stacked uniform solid sections (sy=-3, -2, -1)
	# plus top surface cells at y=0..2 so sy=-2 is completely enclosed on all 6 sides.
	for cx in range(-1, 2):
		for cz in range(-1, 2):
			var c := Vector2i(cx, cz)
			var store = VoxelStoreScript.new()
			for lx in 16:
				for lz in 16:
					store.fill_column_range(c, lx, lz, -48, 0, 44, 0)
			grid.load_chunk({
				"version": NavGridMap.CHUNK_DATA_VERSION,
				"chunk_x": c.x,
				"chunk_z": c.y,
				"sections": store.serialize_column_compressed(c),
			}, false, false)

	_expect(
		"mesher skip: center sy=-2 detected as enclosed uniform opaque",
		mesher._is_section_enclosed_uniform_opaque(Vector2i.ZERO, -2)
	)
	_expect(
		"mesher skip: center sy=-3 bottom not enclosed",
		not mesher._is_section_enclosed_uniform_opaque(Vector2i.ZERO, -3)
	)

	var snap: ChunkMesher.ChunkSnapshot = mesher._create_chunk_snapshot(Vector2i.ZERO)
	_expect("mesher skip: skipped_sections recorded sy=-2", snap.skipped_sections.size() == 1 and snap.skipped_sections[0].x == -2, str(snap.skipped_sections))
	_expect("mesher skip: cells count skips 4096 enclosed cells", snap.cells.size() == (49 * 256 - 4096), str(snap.cells.size()))

	var job: ChunkMesher.ChunkBuildJob = mesher._prepare_chunk_job(Vector2i.ZERO, 1)
	ChunkMesher._execute_job(job)
	# All horizontal interior walls between y=-48..0 are culled across neighbors,
	# leaving ONLY top (y=0) and bottom (y=-48) faces -> exactly 2 greedy quads (12 indices -> 4 faces? 2 faces: +Y and -Y)!
	_expect("mesher skip: flat opaque culling leaves only top+bottom faces (debug_faces == 512)", job.debug_faces == 512, str(job.debug_faces))

	var chunk_root: Node3D = mesher.get_chunk_root()
	grid.free()
	if is_instance_valid(chunk_root):
		chunk_root.free()
	await process_frame


func _test_threaded_streamer_and_far_lods() -> void:
	_remove_dir(TEST_DIR)

	var container := Node3D.new()
	root.add_child(container)

	var player := Node3D.new()
	player.name = "Player"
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

	var gen = HeightmapGenScript.new()
	gen.noise_seed = 777
	gen.unbounded = true
	gen.amplitude = 10.0
	gen.scale = 64.0
	gen.surface_item = 44
	gen.subsurface_item = 44
	gen.world_depth_enabled = true
	gen.world_depth_y = -16

	var recipe = RecipeScript.new()
	recipe.generator = gen

	var streamer = StreamerScript.new()
	streamer.name = "ChunkStreamer"
	streamer.player_path = NodePath("../Player")
	streamer.grid_path = NodePath("../GridMap")
	streamer.chunk_store_dir = TEST_DIR
	streamer.generate_flat_floor = true
	streamer.world_recipe = recipe
	streamer.load_radius_chunks = 3
	streamer.unload_radius_chunks = 5
	streamer.mesh_radius_chunks = 2
	streamer.lod1_extra_chunks = 2
	streamer.lod2_extra_chunks = 2
	streamer.lod3_extra_chunks = 8
	streamer.lod4_extra_chunks = 16
	streamer.nav_radius_chunks = 1
	streamer.lod_override = 1
	streamer.scan_interval = 100.0
	streamer.max_stream_worker_jobs = 6
	streamer.max_backfill_worker_jobs = 4

	var t0: int = Time.get_ticks_usec()
	container.add_child(streamer)

	var mesher := grid.get_mesher()
	_expect("far lods: mesher lod2_radius_chunks == 6", mesher != null and mesher.lod2_radius_chunks == 6, str(mesher.lod2_radius_chunks if mesher != null else -1))
	_expect("far lods: mesher lod3_radius_chunks == 14", mesher != null and mesher.lod3_radius_chunks == 14, str(mesher.lod3_radius_chunks if mesher != null else -1))
	_expect("far lods: mesher total mesh_radius_chunks == 30", mesher != null and mesher.mesh_radius_chunks == 30, str(mesher.mesh_radius_chunks if mesher != null else -1))

	if mesher != null:
		mesher.max_lod_builds_per_frame = 16
		mesher.lod_build_budget_usec = 20000
		mesher.max_builds_per_frame = 8
		mesher.build_budget_usec = 20000

	for _i in 65:
		await process_frame
	await physics_frame

	var elapsed_ms: float = float(Time.get_ticks_usec() - t0) * 0.001
	var stats: Dictionary = grid.get_chunk_lod_stats()
	print("large_world_perf benchmark (r=30 / ~480m diameter, 65 frames): elapsed=%.1fms stats=%s" % [elapsed_ms, stats])

	_expect("threaded streamer: center chunk (0,0) loaded", streamer.is_chunk_loaded(Vector2i.ZERO))
	_expect("far lods: lod3 chunks > 0", int(stats.get("lod3", 0)) > 0, str(stats))
	_expect("far lods: lod4 chunks > 0", int(stats.get("lod4", 0)) > 0, str(stats))
	_expect("far lods: far LOD4 chunk (20,0) stays unloaded in NavGridMap", not streamer.is_chunk_loaded(Vector2i(20, 0)))

	var lod_cache := LodCacheScript.new(TEST_DIR + "/lod")
	_expect("far lods: zero .lod disk cache written for LOD4 chunk (20,0)", not lod_cache.has_chunk(Vector2i(20, 0)))
	_expect("far lods: zero .lod disk cache written for LOD3 chunk (10,0)", not lod_cache.has_chunk(Vector2i(10, 0)))

	var chunk_root: Node3D = mesher.get_chunk_root() if mesher != null else null
	container.free()
	if is_instance_valid(chunk_root):
		chunk_root.free()
	await process_frame
	_remove_dir(TEST_DIR)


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

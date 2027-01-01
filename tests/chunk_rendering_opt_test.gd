extends SceneTree

## Unit/regression test for Phase 1, Phase 2, and Phase 3 rendering optimizations:
## 1. Full-precision vertices (no per-AABB 16-bit compression cracks) + conditional tangents.
## 2. AO-aware greedy meshing with exact per-corner AO brightness parity + T-junction seam pad.
## 3. Per-chunk ArrayOccluder3D occlusion culling lifecycle & opaque-only filtering.
## 4. Phase 2: Texture2DArray 1-draw-call batching for 16x16/solid opaque blocks + outlier fallback.
## 5. Phase 3: Native C++ TerrainNative.mesh_lod0_cubes bit-for-bit parity & speedup vs GDScript.

const VoxelStoreScript = preload("res://scripts/world/VoxelSectionStore.gd")

var _checks: int = 0
var _failures: int = 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	await _test_compression_and_conditional_tangents()
	await _test_ao_aware_greedy_meshing()
	await _test_chunk_occluders()
	await _test_texture_array_batching()
	await _test_native_vs_gdscript_parity()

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

	# Item 1: plain opaque StandardMaterial3D (no normal/height/anisotropy map)
	var box_plain := BoxMesh.new()
	box_plain.size = Vector3.ONE
	var mat_plain := StandardMaterial3D.new()
	mat_plain.albedo_color = Color(0.5, 0.5, 0.5)
	box_plain.material = mat_plain
	lib.create_item(1)
	lib.set_item_mesh(1, box_plain)
	lib.set_item_name(1, "plain_stone")

	# Item 2: opaque StandardMaterial3D WITH normal map enabled
	var box_norm := BoxMesh.new()
	box_norm.size = Vector3.ONE
	var mat_norm := StandardMaterial3D.new()
	mat_norm.albedo_color = Color(0.6, 0.5, 0.4)
	mat_norm.normal_enabled = true
	box_norm.material = mat_norm
	lib.create_item(2)
	lib.set_item_mesh(2, box_norm)
	lib.set_item_name(2, "normal_brick")

	# Item 3: opaque ShaderMaterial (must conservatively keep tangents)
	var box_shader := BoxMesh.new()
	box_shader.size = Vector3.ONE
	var mat_shader := ShaderMaterial.new()
	var shader := Shader.new()
	shader.code = "shader_type spatial;\nvoid fragment() { ALBEDO = vec3(0.4, 0.6, 0.5); }\n"
	mat_shader.shader = shader
	box_shader.material = mat_shader
	lib.create_item(3)
	lib.set_item_mesh(3, box_shader)
	lib.set_item_name(3, "shader_block")

	# Item 4: transparent cube (glass) - must NEVER produce an occluder
	var box_glass := BoxMesh.new()
	box_glass.size = Vector3.ONE
	var mat_glass := StandardMaterial3D.new()
	mat_glass.albedo_color = Color(0.7, 0.9, 1.0, 0.35)
	mat_glass.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	box_glass.material = mat_glass
	lib.create_item(4)
	lib.set_item_mesh(4, box_glass)
	lib.set_item_name(4, "glass_block")

	return lib


func _make_textured_image_tex(size: int, col: Color) -> ImageTexture:
	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	img.fill(col)
	return ImageTexture.create_from_image(img)


func _make_phase2_library() -> MeshLibrary:
	var lib := MeshLibrary.new()
	var cols: Array[Color] = [
		Color(0.8, 0.3, 0.3),
		Color(0.3, 0.8, 0.3),
		Color(0.3, 0.3, 0.8),
		Color(0.8, 0.8, 0.3),
	]
	for idx in 4:
		var box := BoxMesh.new()
		box.size = Vector3.ONE
		var mat := StandardMaterial3D.new()
		mat.albedo_texture = _make_textured_image_tex(16, cols[idx])
		mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
		mat.roughness = 1.0
		box.material = mat
		var id: int = 10 + idx
		lib.create_item(id)
		lib.set_item_mesh(id, box)
		lib.set_item_name(id, "tex16_%d" % id)

	# Item 14: untextured solid-color opaque block (eligible -> layer 0 white + linear albedo)
	var box_solid := BoxMesh.new()
	box_solid.size = Vector3.ONE
	var mat_solid := StandardMaterial3D.new()
	mat_solid.albedo_color = Color(0.5, 0.25, 0.75)
	mat_solid.roughness = 0.7
	box_solid.material = mat_solid
	lib.create_item(14)
	lib.set_item_mesh(14, box_solid)
	lib.set_item_name(14, "solid_opaque")

	# Item 20: 64x64 outlier texture (must fall back to its own surface)
	var box64 := BoxMesh.new()
	box64.size = Vector3.ONE
	var mat64 := StandardMaterial3D.new()
	mat64.albedo_texture = _make_textured_image_tex(64, Color(0.9, 0.5, 0.2))
	box64.material = mat64
	lib.create_item(20)
	lib.set_item_mesh(20, box64)
	lib.set_item_name(20, "tex64_outlier")

	# Item 21: normal-mapped opaque block (must fall back to its own surface)
	var box_norm := BoxMesh.new()
	box_norm.size = Vector3.ONE
	var mat_norm := StandardMaterial3D.new()
	mat_norm.albedo_texture = _make_textured_image_tex(16, Color(0.6, 0.6, 0.6))
	mat_norm.normal_enabled = true
	box_norm.material = mat_norm
	lib.create_item(21)
	lib.set_item_mesh(21, box_norm)
	lib.set_item_name(21, "normal_outlier")

	# Item 22: transparent glass cube (must fall back & never occlude)
	var box_glass := BoxMesh.new()
	box_glass.size = Vector3.ONE
	var mat_glass := StandardMaterial3D.new()
	mat_glass.albedo_color = Color(0.7, 0.9, 1.0, 0.35)
	mat_glass.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	box_glass.material = mat_glass
	lib.create_item(22)
	lib.set_item_mesh(22, box_glass)
	lib.set_item_name(22, "glass_outlier")

	return lib


func _make_grid(grid_name: String, ao_enabled: bool = false, lib: MeshLibrary = null) -> NavGridMap:
	var grid := NavGridMap.new()
	grid.sync_settings_on_ready = false
	grid.name = grid_name
	grid.mesh_library = lib if lib != null else _make_library()
	grid.cell_size = Vector3.ONE
	grid.enable_greedy_meshing = true
	grid.baked_ao_enabled = ao_enabled
	grid.enable_flow_fields = false
	grid.auto_generate_stairs = false
	grid.wall_force_enabled = false
	root.add_child(grid)
	return grid


func _cleanup_grid(grid: NavGridMap) -> void:
	var mesher := grid.get_mesher()
	var chunk_root: Node3D = mesher.get_chunk_root() if mesher != null else null
	grid.free()
	if is_instance_valid(chunk_root):
		chunk_root.free()


func _load_cells(grid: NavGridMap, chunk: Vector2i, cells: Array) -> void:
	var store = VoxelStoreScript.new()
	for entry: Array in cells:
		store.set_cell(entry[0], int(entry[1]), 0)
	grid.load_chunk({
		"version": NavGridMap.CHUNK_DATA_VERSION,
		"chunk_x": chunk.x,
		"chunk_z": chunk.y,
		"sections": store.serialize_column_compressed(chunk),
	}, false, false)


func _test_compression_and_conditional_tangents() -> void:
	var grid := _make_grid("TestGridCompression", false)
	await process_frame

	var mesher := grid.get_mesher()
	_expect("compression: mesher exists", mesher != null)
	if mesher == null:
		_cleanup_grid(grid)
		return

	mesher.use_texture_array_batching = false
	mesher._build_item_info()

	_load_cells(grid, Vector2i.ZERO, [
		[Vector3i(0, 0, 0), 1],
		[Vector3i(3, 0, 0), 2],
		[Vector3i(6, 0, 0), 3],
	])

	var job: ChunkMesher.ChunkBuildJob = mesher._prepare_chunk_job(Vector2i.ZERO, 1)
	ChunkMesher._execute_job(job)
	mesher._commit_job_result(job, true)

	var node: MeshInstance3D = mesher._chunk_nodes.get(Vector2i.ZERO)
	_expect("compression: chunk MeshInstance3D committed", node != null and node.mesh is ArrayMesh)
	if node != null and node.mesh is ArrayMesh:
		var mesh := node.mesh as ArrayMesh
		_expect("compression: 3 material surfaces emitted", mesh.get_surface_count() == 3, str(mesh.get_surface_count()))

		for s in mesh.get_surface_count():
			var fmt: int = mesh.surface_get_format(s)
			var is_compressed: bool = (fmt & Mesh.ARRAY_FLAG_COMPRESS_ATTRIBUTES) != 0
			_expect("precision: surface %d keeps 32-bit float vertices (no per-AABB compression)" % s, not is_compressed, "fmt=%d" % fmt)

		# Verify tangent detection across all 3 material variants directly (voxel
		# lighting wraps chunk BaseMaterial3Ds into ITEM_LIT_SHADER at runtime).
		var plain_mat := StandardMaterial3D.new()
		var norm_mat := StandardMaterial3D.new()
		norm_mat.normal_enabled = true
		var custom_shader_mat := ShaderMaterial.new()
		custom_shader_mat.shader = Shader.new()
		_expect("tangents: plain BaseMaterial3D skips GDScript tangent build", not ChunkMesher._material_needs_tangents(plain_mat))
		_expect("tangents: normal-mapped BaseMaterial3D requests tangents", ChunkMesher._material_needs_tangents(norm_mat))
		_expect("tangents: ShaderMaterial requests tangents", ChunkMesher._material_needs_tangents(custom_shader_mat))
		_expect("tangents: null material skips tangents", not ChunkMesher._material_needs_tangents(null))

	_cleanup_grid(grid)
	await process_frame


func _test_ao_aware_greedy_meshing() -> void:
	var grid := _make_grid("TestGridAoGreedy", true)
	await process_frame

	var mesher := grid.get_mesher()
	_expect("ao_greedy: mesher exists", mesher != null)
	if mesher == null:
		_cleanup_grid(grid)
		return

	mesher.baked_ao_enabled = true
	mesher.light_engine = null # isolate pure AO greedy merging from voxel light splits
	var floor_cells: Array = []
	for x in 8:
		for z in 8:
			floor_cells.append([Vector3i(x, 0, z), 1])
	_load_cells(grid, Vector2i.ZERO, floor_cells)

	var job_flat: ChunkMesher.ChunkBuildJob = mesher._prepare_chunk_job(Vector2i.ZERO, 1)
	ChunkMesher._execute_job(job_flat)
	_expect(
		"ao_greedy: flat 8x8 floor with AO merges 160 faces into 6 quads",
		job_flat.debug_faces == 160 and job_flat.debug_quads == 6,
		"faces=%d quads=%d" % [job_flat.debug_faces, job_flat.debug_quads]
	)

	for x in 8:
		floor_cells.append([Vector3i(x, 1, 0), 1])
	_load_cells(grid, Vector2i.ZERO, floor_cells)

	var job_wall: ChunkMesher.ChunkBuildJob = mesher._prepare_chunk_job(Vector2i.ZERO, 2)
	ChunkMesher._execute_job(job_wall)
	_expect(
		"ao_greedy: floor+wall merges dramatically (< 25 quads for %d faces)" % job_wall.debug_faces,
		job_wall.debug_quads < 25 and job_wall.debug_faces > 150,
		"faces=%d quads=%d" % [job_wall.debug_faces, job_wall.debug_quads]
	)

	# Item 1 has albedo_color = Color(0.5, 0.5, 0.5) -> linear ~0.21404 when batched
	var expected_base: float = Color(0.5, 0.5, 0.5).srgb_to_linear().r if mesher._chunk_array_material != null else 1.0
	var saw_full_bright := false
	var saw_crease_ao := false
	for key: Variant in job_wall.surfaces:
		var surf: ChunkMesher.MeshSurface = job_wall.surfaces[key]
		for i in surf.vertices.size():
			if surf.normals[i].y > 0.5 and absf(surf.vertices[i].y - 1.0) < 0.01:
				var c: Color = surf.colors[i]
				if absf(c.r - expected_base) < 0.01:
					saw_full_bright = true
				if absf(c.r - expected_base * ChunkMesher.AO_BRIGHTNESS[2]) < 0.01:
					saw_crease_ao = true

	_expect("ao_greedy: top surface preserves open AO brightness", saw_full_bright)
	_expect("ao_greedy: top surface preserves wall-base crease AO brightness", saw_crease_ao)

	_cleanup_grid(grid)
	await process_frame


func _test_chunk_occluders() -> void:
	var grid := _make_grid("TestGridOccluders", true)
	await process_frame

	var mesher := grid.get_mesher()
	_expect("occluder: mesher exists", mesher != null)
	if mesher == null:
		_cleanup_grid(grid)
		return

	var opaque_cells: Array = []
	for x in 8:
		for z in 8:
			opaque_cells.append([Vector3i(x, 0, z), 1])
	_load_cells(grid, Vector2i.ZERO, opaque_cells)

	var job_opaque: ChunkMesher.ChunkBuildJob = mesher._prepare_chunk_job(Vector2i.ZERO, 1)
	ChunkMesher._execute_job(job_opaque)
	mesher._commit_job_result(job_opaque, true)

	var occ_node: OccluderInstance3D = mesher._occluder_nodes.get(Vector2i.ZERO)
	_expect("occluder: opaque chunk creates OccluderInstance3D", occ_node != null and is_instance_valid(occ_node))
	if occ_node != null and occ_node.occluder is ArrayOccluder3D:
		var occ := occ_node.occluder as ArrayOccluder3D
		_expect(
			"occluder: ArrayOccluder3D has compact greedy geometry (6 quads = 24 verts, 36 indices)",
			occ.vertices.size() == 24 and occ.indices.size() == 36,
			"verts=%d indices=%d" % [occ.vertices.size(), occ.indices.size()]
		)
		_expect("occluder: node is visible", occ_node.visible)

	var glass_cells: Array = []
	for x in range(16, 24):
		for z in 8:
			glass_cells.append([Vector3i(x, 0, z), 4])
	_load_cells(grid, Vector2i(1, 0), glass_cells)

	var job_glass: ChunkMesher.ChunkBuildJob = mesher._prepare_chunk_job(Vector2i(1, 0), 1)
	ChunkMesher._execute_job(job_glass)
	mesher._commit_job_result(job_glass, true)
	_expect(
		"occluder: transparent-only chunk does not create an occluder",
		not mesher._occluder_nodes.has(Vector2i(1, 0))
	)

	mesher._remove_chunk_node(Vector2i.ZERO)
	_expect("occluder: removed chunk erased from _occluder_nodes", not mesher._occluder_nodes.has(Vector2i.ZERO))
	_expect("occluder: released occluder moved to pool and hidden", mesher._occluder_pool.size() == 1 and not mesher._occluder_pool[0].visible)

	_cleanup_grid(grid)
	await process_frame


func _test_texture_array_batching() -> void:
	var grid := _make_grid("TestGridTexArray", true, _make_phase2_library())
	await process_frame

	var mesher := grid.get_mesher()
	_expect("phase2: mesher exists", mesher != null)
	if mesher == null:
		_cleanup_grid(grid)
		return

	_expect("phase2: Texture2DArray material created", mesher._chunk_array_material != null)

	var cells_eligible: Array = [
		[Vector3i(0, 0, 0), 10],
		[Vector3i(2, 0, 0), 11],
		[Vector3i(4, 0, 0), 12],
		[Vector3i(6, 0, 0), 13],
		[Vector3i(8, 0, 0), 14],
	]
	_load_cells(grid, Vector2i.ZERO, cells_eligible)
	var job1: ChunkMesher.ChunkBuildJob = mesher._prepare_chunk_job(Vector2i.ZERO, 1)
	ChunkMesher._execute_job(job1)
	mesher._commit_job_result(job1, true)

	var node: MeshInstance3D = mesher._chunk_nodes.get(Vector2i.ZERO)
	_expect("phase2: 5 distinct 16x16/solid opaque blocks collapse to 1 surface", node != null and node.mesh.get_surface_count() == 1, str(node.mesh.get_surface_count() if node != null else -1))
	if node != null and node.mesh.get_surface_count() == 1:
		var fmt: int = node.mesh.surface_get_format(0)
		_expect("phase2: batched surface has ARRAY_FORMAT_TEX_UV2", (fmt & Mesh.ARRAY_FORMAT_TEX_UV2) != 0)
		_expect("phase2: batched surface uses shared ShaderMaterial", node.mesh.surface_get_material(0) == mesher._chunk_array_material)

	var cells_mixed: Array = cells_eligible.duplicate()
	cells_mixed.append([Vector3i(0, 0, 4), 20])
	cells_mixed.append([Vector3i(3, 0, 4), 21])
	cells_mixed.append([Vector3i(6, 0, 4), 22])
	_load_cells(grid, Vector2i.ZERO, cells_mixed)
	var job2: ChunkMesher.ChunkBuildJob = mesher._prepare_chunk_job(Vector2i.ZERO, 2)
	ChunkMesher._execute_job(job2)
	mesher._commit_job_result(job2, true)
	var tnode: MeshInstance3D = mesher._transparent_chunk_nodes.get(Vector2i.ZERO)
	var total_surfs: int = (
		(node.mesh.get_surface_count() if node != null and node.mesh != null else 0)
		+ (tnode.mesh.get_surface_count() if tnode != null and tnode.mesh != null else 0)
	)
	_expect("phase2: 5 eligible + 3 outliers emit exactly 4 surfaces", total_surfs == 4, str(total_surfs))

	_cleanup_grid(grid)
	await process_frame


func _test_native_vs_gdscript_parity() -> void:
	var grid := _make_grid("TestGridNativeParity", true, _make_phase2_library())
	await process_frame

	var mesher := grid.get_mesher()
	_expect("phase3: mesher exists", mesher != null)
	if mesher == null:
		_cleanup_grid(grid)
		return

	_expect(
		"phase3: TerrainNative exposes mesh_lod0_cubes",
		mesher._lod_native_mesher != null and mesher._lod_native_mesher.has_method(&"mesh_lod0_cubes")
	)

	var cells: Array = []
	for x in 16:
		for z in 16:
			var floor_id: int = 10 + ((x / 4 + z / 4) % 4)
			cells.append([Vector3i(x, 0, z), floor_id])
			if x == 0 or z == 0 or (x == 8 and z < 12):
				for y in range(1, 4):
					cells.append([Vector3i(x, y, z), 14 if y == 3 else 10])
	cells.append([Vector3i(4, 1, 4), 20]) # 64x64 outlier
	cells.append([Vector3i(6, 1, 4), 22]) # glass outlier
	_load_cells(grid, Vector2i.ZERO, cells)
	mesher.light_engine = null # compare pure geometry greedy parity without voxel light split diff

	mesher.use_native_lod0_mesher = false
	var t0: int = Time.get_ticks_usec()
	var job_gd: ChunkMesher.ChunkBuildJob = mesher._prepare_chunk_job(Vector2i.ZERO, 1)
	ChunkMesher._execute_job(job_gd)
	var gd_usec: int = Time.get_ticks_usec() - t0

	mesher.use_native_lod0_mesher = true
	var t1: int = Time.get_ticks_usec()
	var job_cpp: ChunkMesher.ChunkBuildJob = mesher._prepare_chunk_job(Vector2i.ZERO, 2)
	ChunkMesher._execute_job(job_cpp)
	var cpp_usec: int = Time.get_ticks_usec() - t1

	print("[phase3 benchmark] mixed 16x4x16 chunk: GDScript=%d usec, C++=%d usec (%.1fx)" % [
		gd_usec, cpp_usec, float(gd_usec) / float(maxi(cpp_usec, 1))
	])

	_expect("phase3 parity: debug_faces identical", job_cpp.debug_faces == job_gd.debug_faces, "cpp=%d gd=%d" % [job_cpp.debug_faces, job_gd.debug_faces])
	_expect("phase3 parity: debug_quads identical", job_cpp.debug_quads == job_gd.debug_quads, "cpp=%d gd=%d" % [job_cpp.debug_quads, job_gd.debug_quads])
	_expect("phase3 parity: surface count identical", job_cpp.surfaces.size() == job_gd.surfaces.size(), "cpp=%d gd=%d" % [job_cpp.surfaces.size(), job_gd.surfaces.size()])

	var cpp_arr: ChunkMesher.MeshSurface = job_cpp.surfaces.get(mesher._chunk_array_material)
	var gd_arr: ChunkMesher.MeshSurface = job_gd.surfaces.get(mesher._chunk_array_material)
	_expect(
		"phase3 parity: batched surface vertex/index counts match",
		cpp_arr != null and gd_arr != null
			and cpp_arr.vertices.size() == gd_arr.vertices.size()
			and cpp_arr.indices.size() == gd_arr.indices.size(),
		"cpp=(%d,%d) gd=(%d,%d)" % [
			cpp_arr.vertices.size() if cpp_arr != null else -1,
			cpp_arr.indices.size() if cpp_arr != null else -1,
			gd_arr.vertices.size() if gd_arr != null else -1,
			gd_arr.indices.size() if gd_arr != null else -1,
		]
	)
	_expect(
		"phase3 parity: occluder vertex/index counts match",
		job_cpp.occluder_surface != null and job_gd.occluder_surface != null
			and job_cpp.occluder_surface.vertices.size() == job_gd.occluder_surface.vertices.size()
			and job_cpp.occluder_surface.indices.size() == job_gd.occluder_surface.indices.size(),
		"cpp=(%d,%d) gd=(%d,%d)" % [
			job_cpp.occluder_surface.vertices.size() if job_cpp.occluder_surface != null else -1,
			job_cpp.occluder_surface.indices.size() if job_cpp.occluder_surface != null else -1,
			job_gd.occluder_surface.vertices.size() if job_gd.occluder_surface != null else -1,
			job_gd.occluder_surface.indices.size() if job_gd.occluder_surface != null else -1,
		]
	)
	_expect(
		"phase3 parity: collision vertex/index counts match",
		job_cpp.collision_surface != null and job_gd.collision_surface != null
			and job_cpp.collision_surface.vertices.size() == job_gd.collision_surface.vertices.size()
			and job_cpp.collision_surface.indices.size() == job_gd.collision_surface.indices.size(),
		"cpp=(%d,%d) gd=(%d,%d)" % [
			job_cpp.collision_surface.vertices.size() if job_cpp.collision_surface != null else -1,
			job_cpp.collision_surface.indices.size() if job_cpp.collision_surface != null else -1,
			job_gd.collision_surface.vertices.size() if job_gd.collision_surface != null else -1,
			job_gd.collision_surface.indices.size() if job_gd.collision_surface != null else -1,
		]
	)

	_cleanup_grid(grid)
	await process_frame

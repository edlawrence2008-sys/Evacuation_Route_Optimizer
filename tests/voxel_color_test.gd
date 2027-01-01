extends SceneTree

## Tests the per-cell vertex-colored block pipeline:
##   1. VoxelSectionStore 32-bit cell bit-packing + SPARSE/DENSE + compression.
##   2. ChunkMesher single-material vertex-colored surfaces (cubes, slabs, CTM)
##      and greedy-split / CTM border isolation across different colors.
##   3. VoxelLodBuilder mip & region mesh color tint preservation.
##   4. SubLevel detach, mesh tinting, serialize/restore, and dock round-trip.
##   5. MeshLibrary asset de-bloating (zero legacy `_colorbase_cNN` items).
##
##   godot --headless --path . --script res://tests/voxel_color_test.gd

const SectionStoreScript := preload("res://scripts/world/VoxelSectionStore.gd")
const VoxelLodBuilderScript := preload("res://scripts/world/VoxelLodBuilder.gd")
const ColorPaletteDBScript := preload("res://scripts/color_palette_db.gd")

const BLOCKS_LIBRARY_PATH := "res://resources/blocks/.tres"

var _checks: int = 0
var _failures: int = 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	print("=== voxel color tests ===")

	_test_asset_debloat()
	_test_section_store_packing_and_compression()
	await _test_chunk_mesher_single_material_and_vertex_colors()
	_test_voxel_lod_color_preservation()
	await _test_sublevel_color_roundtrip()

	print("checks=%d failures=%d" % [_checks, _failures])
	print("=== %s ===" % ("PASS" if _failures == 0 else "FAIL"))
	quit(1 if _failures > 0 else 0)


func _test_asset_debloat() -> void:
	var library := load(BLOCKS_LIBRARY_PATH) as MeshLibrary
	_expect("assets: MeshLibrary loads", library != null)
	if library == null:
		return

	var c_variant_count := 0
	for id: int in library.get_item_list():
		var item_name := String(library.get_item_name(id))
		if ColorPaletteDBScript.color_index(item_name) >= 0:
			c_variant_count += 1

	_expect("assets: zero legacy _cNN items in MeshLibrary", c_variant_count == 0, str(c_variant_count))
	for expected_name in [
		"Auto_concrete_brick_colorbase",
		"Auto_Slab_Top_concrete_brick_colorbase",
		"Auto_concrete_flat_colorbase",
		"Auto_Connect_hardwood_cornered_colorbase",
		"Auto_Connect_sheetmetal_clean_colorbase",
	]:
		_expect(
			"assets: base item exists (%s)" % expected_name,
			library.find_item_by_name(expected_name) >= 0
		)


func _test_section_store_packing_and_compression() -> void:
	var legacy_val: int = (358 << 8) | 5
	_expect(
		"pack: uncolored matches legacy bit layout",
		SectionStoreScript.pack_cell(358, 5, -1) == legacy_val
	)

	var store := SectionStoreScript.new()
	var test_colors: Array[int] = [-1, 0, 15, 31, 126]
	for i in test_colors.size():
		var pos := Vector3i(i, 2, 1)
		store.set_cell(pos, 358, i % 4, test_colors[i])
		_expect("store sparse item (%d)" % i, store.get_cell_item(pos) == 358)
		_expect("store sparse orient (%d)" % i, store.get_cell_orientation(pos) == (i % 4))
		_expect("store sparse color (%d)" % i, store.get_cell_color(pos) == test_colors[i], str(store.get_cell_color(pos)))

	# Populate >= 100 cells in chunk (0, 0) to promote SPARSE -> DENSE mode.
	for x in 10:
		for z in 11:
			var c_idx: int = test_colors[(x + z) % test_colors.size()]
			store.set_cell(Vector3i(x, 0, z), 556, (x + z) % 3, c_idx)

	_expect("store dense sample color 0", store.get_cell_color(Vector3i(0, 0, 1)) == 0)
	_expect("store dense sample color 31", store.get_cell_color(Vector3i(1, 0, 2)) == 31)
	_expect("store dense sample uncolored", store.get_cell_color(Vector3i(0, 0, 0)) == -1)

	var blob: PackedByteArray = store.serialize_column_compressed(Vector2i(0, 0))
	_expect("store compressed blob non-empty", not blob.is_empty())

	var valid_items := PackedInt32Array([358, 556])
	var restored := SectionStoreScript.new()
	var ok: bool = restored.import_column_compressed(
		Vector2i(0, 0),
		blob,
		valid_items,
		-64,
		256
	)
	_expect("store compressed import ok", ok)
	_expect("store restored sparse color 126", restored.get_cell_color(Vector3i(4, 2, 1)) == 126)
	_expect("store restored dense color 15", restored.get_cell_color(Vector3i(1, 0, 1)) == 15)
	_expect("store restored dense uncolored", restored.get_cell_color(Vector3i(0, 0, 0)) == -1)

	var decoded: Array[Dictionary] = SectionStoreScript.decode_column_compressed(Vector2i(0, 0), blob)
	var found_31 := false
	for entry: Dictionary in decoded:
		if Vector3i(entry["position"]) == Vector3i(1, 0, 2):
			found_31 = int(entry.get("color", -99)) == 31
			break
	_expect("store decode_column preserves color", found_31)


func _test_chunk_mesher_single_material_and_vertex_colors() -> void:
	var library := load(BLOCKS_LIBRARY_PATH) as MeshLibrary
	if library == null:
		_expect("mesher: real library loaded", false)
		return

	var brick_id := library.find_item_by_name("Auto_concrete_brick_colorbase")
	var slab_id := library.find_item_by_name("Auto_Slab_Top_concrete_brick_colorbase")
	var ctm_id := library.find_item_by_name("Auto_Connect_hardwood_cornered_colorbase")
	if brick_id < 0 or slab_id < 0 or ctm_id < 0:
		_expect("mesher: required colorbase ids exist", false)
		return

	var container := Node3D.new()
	root.add_child(container)

	var grid := NavGridMap.new()
	grid.sync_settings_on_ready = false
	grid.baked_ao_enabled = false
	grid.mesh_library = library
	grid.cell_size = Vector3.ONE
	grid.enable_greedy_meshing = true
	grid.enable_flow_fields = false
	grid.auto_generate_stairs = false
	grid.wall_force_enabled = false
	container.add_child(grid)

	# Row of 4 full cubes: [color 0, color 0, color 5, uncolored]
	grid.place_block(Vector3i(1, 0, 1), brick_id, 0, 0)
	grid.place_block(Vector3i(2, 0, 1), brick_id, 0, 0)
	grid.place_block(Vector3i(3, 0, 1), brick_id, 0, 5)
	grid.place_block(Vector3i(4, 0, 1), brick_id, 0, -1)

	await _pump_frames(6)
	var mesher := grid.get_mesher()
	_expect("mesher: exists", mesher != null)
	if mesher != null:
		var chunk_node: MeshInstance3D = mesher.get_chunk_root().get_node_or_null("Chunk_0_0") as MeshInstance3D
		_expect("mesher: Chunk_0_0 created", chunk_node != null and chunk_node.mesh != null)
		if chunk_node != null and chunk_node.mesh != null:
			var mesh: ArrayMesh = chunk_node.mesh as ArrayMesh
			_expect("mesher: single shared surface for all colors of one base block", mesh.get_surface_count() == 1, str(mesh.get_surface_count()))
			var mat: Material = mesh.surface_get_material(0)
			var supports_vcol: bool = (
				(mat is BaseMaterial3D and (mat as BaseMaterial3D).vertex_color_use_as_albedo)
				or (mat is ShaderMaterial)
			)
			_expect("mesher: surface material applies vertex colors", supports_vcol)
			var arrays: Array = mesh.surface_get_arrays(0)
			var cols: PackedColorArray = arrays[Mesh.ARRAY_COLOR] if arrays[Mesh.ARRAY_COLOR] != null else PackedColorArray()
			_expect("mesher: ARRAY_COLOR populated", not cols.is_empty())
			var c0 := ColorPaletteDBScript.color_at(0)
			var c5 := ColorPaletteDBScript.color_at(5)
			_expect("mesher: vertex colors include palette 0", _has_color(cols, c0))
			_expect("mesher: vertex colors include palette 5", _has_color(cols, c5))
			_expect("mesher: vertex colors include uncolored WHITE", _has_color(cols, Color.WHITE))
			# Top faces on y=1 should NOT merge across (2,0,1)[c0] and (3,0,1)[c5],
			# while (1,0,1)[c0] and (2,0,1)[c0] merge into 1 quad: total 3 top quads -> 6 top tris.
			var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
			var norms: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
			var inds: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
			var top_tris := 0
			for t in range(0, inds.size(), 3):
				if norms[inds[t]].y > 0.9:
					top_tris += 1
			_expect("mesher: greedy merges same color and splits different colors (3 top quads = 6 tris)", top_tris == 6, str(top_tris))

		# Now add slabs & CTM blocks with different colors and verify single surface + border isolation.
		grid.place_block(Vector3i(1, 0, 5), slab_id, 0, 3)
		grid.place_block(Vector3i(1, 0, 8), ctm_id, 0, 0)
		grid.place_block(Vector3i(1, 0, 9), ctm_id, 0, 0)
		grid.place_block(Vector3i(2, 0, 8), ctm_id, 0, 5)
		await _pump_frames(6)

		var chunk_node2: MeshInstance3D = mesher.get_chunk_root().get_node_or_null("Chunk_0_0") as MeshInstance3D
		var mesh2: ArrayMesh = chunk_node2.mesh as ArrayMesh
		# Brick + Slab batch into 1 Texture2DArray surface + 1 CTM surface = 2 surfaces.
		_expect("mesher: batched opaque (brick+slab) + CTM = 2 surfaces", mesh2.get_surface_count() == 2, str(mesh2.get_surface_count()))

		var ctm_mat: Material = grid.get_ctm_material(ctm_id)
		var ctm_lit_mat: Material = mesher._item_lit_material(ctm_mat as BaseMaterial3D) if ctm_mat is BaseMaterial3D else ctm_mat
		var ctm_surface_idx := -1
		for s in mesh2.get_surface_count():
			var smat: Material = mesh2.surface_get_material(s)
			if smat == ctm_mat or smat == ctm_lit_mat:
				ctm_surface_idx = s
				break
		_expect("mesher CTM: surface uses shared CTM material", ctm_surface_idx >= 0)
		if ctm_surface_idx >= 0:
			var ctm_arrays: Array = mesh2.surface_get_arrays(ctm_surface_idx)
			var c_cols: PackedColorArray = ctm_arrays[Mesh.ARRAY_COLOR] if ctm_arrays[Mesh.ARRAY_COLOR] != null else PackedColorArray()
			var c_verts: PackedVector3Array = ctm_arrays[Mesh.ARRAY_VERTEX]
			var c_norms: PackedVector3Array = ctm_arrays[Mesh.ARRAY_NORMAL]
			var c_uvs: PackedVector2Array = ctm_arrays[Mesh.ARRAY_TEX_UV]
			_expect("mesher CTM: colors contain palette 0 and palette 5", _has_color(c_cols, ColorPaletteDBScript.color_at(0)) and _has_color(c_cols, ColorPaletteDBScript.color_at(5)))
			var isolated_tile := false
			for i in c_verts.size():
				if c_norms[i].y > 0.9 and c_verts[i].x >= 2.0:
					# Isolated cell (mask == 0) sits in atlas tile (0, 0): uv.x < 1/16, uv.y < 1/16.
					if c_uvs[i].x <= (1.0 / 16.0 + 0.001) and c_uvs[i].y <= (1.0 / 16.0 + 0.001):
						isolated_tile = true
						break
			_expect("mesher CTM: different color neighbor does not connect CTM border", isolated_tile)

	await _free_grid(grid, container)


func _test_voxel_lod_color_preservation() -> void:
	var cells: Array = [
		Vector3i(0, 0, 0),
		Vector3i(1, 0, 0),
		Vector3i(2, 0, 0),
		Vector3i(3, 0, 0),
	]
	var items: Array = [10, 10, 10, 10]
	# color_code: 0 = uncolored, 1 = palette[0], 6 = palette[5]
	var color_codes := PackedByteArray([1, 1, 6, 0])
	var opaque := {10: true}

	var mip1: Dictionary = VoxelLodBuilderScript.downsample_chunk_lod1(cells, items, opaque, color_codes)
	_expect("lod: mip1 has coarse cell (0,0,0)", mip1.has(Vector3i(0, 0, 0)))
	var packed0: int = int(mip1.get(Vector3i(0, 0, 0), -1))
	_expect("lod: coarse (0,0,0) keeps color_code 1", ((packed0 >> 16) & 0x7F) == 1, str(packed0))

	var job := VoxelLodBuilderScript.LodRegionJob.new()
	job.lod = 1
	job.step = 2
	job.span_chunks = 2
	job.cell_size = Vector3.ONE
	job.origin = Vector3i.ZERO
	job.dims = Vector3i(2, 1, 1)
	job.snap_origin = Vector3i(-1, -1, -1)
	job.snap_dims = Vector3i(4, 3, 3)
	job.snap_slice = 12
	job.snap_items.resize(4 * 3 * 3)
	job.snap_items.fill(-1)
	job.item_colors = {10: Color.WHITE}
	job.item_opaque = opaque
	job.palette_colors = PackedColorArray(ColorPaletteDBScript.colors())

	# Place packed color_code 1 at local (0,0,0) -> snap (1,1,1)
	job.snap_items[1 + 1 * 4 + 1 * 12] = (1 << 16) | 10
	# Place uncolored at local (1,0,0) -> snap (2,1,1)
	job.snap_items[2 + 1 * 4 + 1 * 12] = 10

	VoxelLodBuilderScript.execute_region_job(job)
	_expect("lod: mesh emitted", not job.out_vertices.is_empty())
	_expect("lod: colored LOD quad uses palette 0 tint", _has_color(job.out_colors, ColorPaletteDBScript.color_at(0)))
	_expect("lod: uncolored LOD quad uses WHITE", _has_color(job.out_colors, Color.WHITE))


func _test_sublevel_color_roundtrip() -> void:
	var library := load(BLOCKS_LIBRARY_PATH) as MeshLibrary
	if library == null:
		_expect("sublevel: real library loaded", false)
		return

	var brick_id := library.find_item_by_name("Auto_concrete_brick_colorbase")
	if brick_id < 0:
		_expect("sublevel: brick_id exists", false)
		return

	var container := Node3D.new()
	root.add_child(container)

	var grid := NavGridMap.new()
	grid.sync_settings_on_ready = false
	grid.mesh_library = library
	grid.cell_size = Vector3.ONE
	grid.enable_greedy_meshing = true
	grid.enable_flow_fields = false
	grid.auto_generate_stairs = false
	grid.wall_force_enabled = false
	container.add_child(grid)

	# World anchor block at (0,0,0) and colored blocks adjacent to it.
	grid.place_block(Vector3i(0, 0, 0), brick_id, 0, -1)
	var manager: Variant = grid.get_sublevel_manager()
	var sub: SubLevel = manager.spawn(
		[Vector3i(1, 0, 0)],
		{Vector3i(1, 0, 0): brick_id},
		{Vector3i(1, 0, 0): 0},
		{Vector3i(1, 0, 0): 3}
	)
	_expect("sublevel: spawned", sub != null)
	if sub != null:
		_expect("sublevel: stores cell color 3", sub.get_block_color(Vector3i.ZERO) == 3)
		var state := sub.serialize_state()
		var restored_ok := sub.restore_state(state)
		_expect("sublevel: restore_state ok", restored_ok)
		_expect("sublevel: restored cell color 3", sub.get_block_color(Vector3i.ZERO) == 3)

		var visual := sub.get_node_or_null("SubLevelVisual") as MeshInstance3D
		_expect("sublevel: visual mesh created", visual != null and visual.mesh != null)
		if visual != null and visual.mesh != null:
			var arr := (visual.mesh as ArrayMesh).surface_get_arrays(0)
			var cols: PackedColorArray = arr[Mesh.ARRAY_COLOR] if arr[Mesh.ARRAY_COLOR] != null else PackedColorArray()
			_expect("sublevel: visual vertex color matches palette 3", _has_color(cols, ColorPaletteDBScript.color_at(3)))

		# Align back at (1,0,0) and dock into world grid.
		sub.global_position = grid.to_global(grid.map_to_local(Vector3i(1, 0, 0)))
		var docked: bool = manager.dock_now(sub)
		_expect("sublevel: docked into grid", docked)
		_expect("sublevel: docked world cell keeps color 3", grid.get_block_color(Vector3i(1, 0, 0)) == 3)
		await _pump_frames(2)

	await _free_grid(grid, container)


func _has_color(list: PackedColorArray, target: Color) -> bool:
	for c: Color in list:
		if (
			absf(c.r - target.r) < 0.02
			and absf(c.g - target.g) < 0.02
			and absf(c.b - target.b) < 0.02
		):
			return true
	return false


func _pump_frames(count: int) -> void:
	for _i in count:
		await process_frame
	await physics_frame


func _free_grid(grid: NavGridMap, container: Node3D = null) -> void:
	var mesher := grid.get_mesher()
	var chunk_root: Node3D = mesher.get_chunk_root() if mesher != null else null
	if is_instance_valid(grid):
		grid.free()
	if is_instance_valid(chunk_root):
		chunk_root.free()
	if is_instance_valid(container):
		container.free()
	await process_frame


func _expect(label: String, condition: bool, detail: String = "") -> void:
	_checks += 1
	if condition:
		print("  PASS  " + label)
		return
	_failures += 1
	print("  FAIL  " + label + ("" if detail.is_empty() else "  [" + detail + "]"))

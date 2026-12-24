extends SceneTree

## Regression test for SubLevel <-> ChunkMesher parity and ghost/overlay alignment:
## 1. Floor tile / greedy cube UVs are integer-aligned (0..1, no 0.5 shift) while
##    vertices remain centered in [-0.5, +0.5] in both ChunkMesher.build_store_mesh
##    and VoxelMeshBuilder fallback.
## 2. Colorbase blocks preserve palette tint across greedy cubes, slabs, overlays,
##    CTM full/partial, and CBM bars/fences in both unified and fallback paths.
## 3. Overlays are not misclassified as full blocks.
## 4. SubLevel partial blocks (slabs/overlays) get partial BoxShape3D colliders.
## 5. SubLevelHighlighterComponent aligns cell overlays to cell_center_local (no +0.5 shift).

const SUB_LEVEL = preload("res://scripts/world/sub_level.gd")
const HIGHLIGHTER = preload("res://scripts/useables/sublevel_highlighter_component.gd")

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


func _find_item(lib: MeshLibrary, exact_name: String) -> int:
	for id: int in lib.get_item_list():
		if String(lib.get_item_name(id)) == exact_name:
			return id
	return -1


func _mesh_has_tint(mesh: ArrayMesh, expected: Color) -> bool:
	if mesh == null:
		return false
	for s in mesh.get_surface_count():
		var arrs := mesh.surface_get_arrays(s)
		var mat: Material = mesh.surface_get_material(s)
		# Check vertex color tinting (ChunkMesher AO/array/CTM/greedy)
		if arrs[Mesh.ARRAY_COLOR] != null:
			var cols: PackedColorArray = arrs[Mesh.ARRAY_COLOR]
			for c: Color in cols:
				if (
					absf(c.r - expected.r) < 0.08
					and absf(c.g - expected.g) < 0.08
					and absf(c.b - expected.b) < 0.08
				):
					return true
				# AO-darkened or linear-converted color still keeps channel ratios
				if expected.r > 0.4 and expected.g < 0.2 and c.r > c.g * 2.0:
					return true
		# Check material albedo_color tinting (VoxelMeshBuilder non-cube/CBM)
		if mat is BaseMaterial3D:
			var ac: Color = (mat as BaseMaterial3D).albedo_color
			if (
				absf(ac.r - expected.r) < 0.08
				and absf(ac.g - expected.g) < 0.08
				and absf(ac.b - expected.b) < 0.08
			):
				return true
	return false


func _run() -> void:
	var grid_scene := load("res://scenes/grid_map.tscn") as PackedScene
	var grid := grid_scene.instantiate() as NavGridMap
	grid.sync_settings_on_ready = false
	root.add_child(grid)
	await process_frame
	await process_frame

	var lib: MeshLibrary = grid.mesh_library
	var mesher: ChunkMesher = grid.get_mesher()
	_expect("grid has active ChunkMesher", mesher != null)

	var id_floortile := _find_item(lib, "Auto_floortile_offwhite_checkered")
	var id_cb_cube := _find_item(lib, "Auto_concrete_flat_colorbase")
	var id_cb_slab := _find_item(lib, "Auto_Slab_Bottom_concrete_flat_colorbase")
	var id_cb_overlay := _find_item(lib, "Auto_Overlay_Top_concrete_flat_colorbase")
	var id_cb_ctm := _find_item(lib, "Auto_Connect_hardwood_cornered_colorbase")
	var id_cb_ctm_slab := _find_item(lib, "Auto_Connect_Slab_Bottom_hardwood_cornered_colorbase")
	var id_cb_cbm := _find_item(lib, "Custom_Bar_Center_custom_block_1_colorbase")

	# Pick a saturated red/non-white palette color so tint is unmistakable.
	var test_color_idx: int = 0
	var test_color: Color = Color.WHITE
	var palette := ColorPaletteDB.colors()
	for idx in palette.size():
		var c: Color = palette[idx]
		if c.r > 0.65 and c.g < 0.25 and c.b < 0.25:
			test_color_idx = idx
			test_color = c
			break
	if test_color == Color.WHITE and not palette.is_empty():
		test_color_idx = 1
		test_color = palette[1]

	# 1. Floor tile UV alignment (both unified ChunkMesher and standalone VoxelMeshBuilder)
	if id_floortile >= 0:
		var st := VoxelSectionStore.new()
		st.set_cell(Vector3i.ZERO, id_floortile, 0, -1)

		var m_unified: ArrayMesh = mesher.build_store_mesh(st, -grid.cell_size * 0.5, false)
		_expect("unified floortile mesh built", m_unified != null and m_unified.get_surface_count() > 0)
		if m_unified != null and m_unified.get_surface_count() > 0:
			var arrs := m_unified.surface_get_arrays(0)
			var verts: PackedVector3Array = arrs[Mesh.ARRAY_VERTEX]
			var uvs: PackedVector2Array = arrs[Mesh.ARRAY_TEX_UV]
			var aabb := m_unified.get_aabb()
			_expect("unified floortile centered at (0,0,0)", aabb.get_center().length() < 0.01, str(aabb))
			var all_int_uv := true
			for uv: Vector2 in uvs:
				if absf(uv.x - roundf(uv.x)) > 0.01 or absf(uv.y - roundf(uv.y)) > 0.01:
					all_int_uv = false
					break
			_expect("unified floortile UVs are integer-aligned (no 0.5 shift)", all_int_uv, str(uvs.slice(0, 4)))

		var m_fallback: ArrayMesh = VoxelMeshBuilder.build_store_mesh(st, lib, grid.cell_size, Callable(grid, "get_orientation_basis"), grid)
		_expect("fallback floortile mesh built", m_fallback != null and m_fallback.get_surface_count() > 0)
		if m_fallback != null and m_fallback.get_surface_count() > 0:
			var arrs := m_fallback.surface_get_arrays(0)
			var uvs: PackedVector2Array = arrs[Mesh.ARRAY_TEX_UV]
			var all_int_uv := true
			for uv: Vector2 in uvs:
				if absf(uv.x - roundf(uv.x)) > 0.01 or absf(uv.y - roundf(uv.y)) > 0.01:
					all_int_uv = false
					break
			_expect("fallback floortile UVs are integer-aligned (no 0.5 shift)", all_int_uv, str(uvs.slice(0, 4)))

	# 2. Colorbase preservation across all categories
	var cb_cases: Array = [
		["colorbase greedy cube", id_cb_cube],
		["colorbase slab", id_cb_slab],
		["colorbase overlay", id_cb_overlay],
		["colorbase CTM full", id_cb_ctm],
		["colorbase CTM slab", id_cb_ctm_slab],
		["colorbase CBM bar", id_cb_cbm],
	]
	for entry: Array in cb_cases:
		var label: String = String(entry[0])
		var item_id: int = int(entry[1])
		if item_id < 0:
			continue
		var st := VoxelSectionStore.new()
		st.set_cell(Vector3i.ZERO, item_id, 0, test_color_idx)

		var m_u: ArrayMesh = mesher.build_store_mesh(st, -grid.cell_size * 0.5, false)
		_expect("unified " + label + " preserves tint", _mesh_has_tint(m_u, test_color))

		var m_f: ArrayMesh = VoxelMeshBuilder.build_store_mesh(st, lib, grid.cell_size, Callable(grid, "get_orientation_basis"), grid)
		_expect("fallback " + label + " preserves tint", _mesh_has_tint(m_f, test_color))

	# 3. Overlay classification
	if id_cb_overlay >= 0:
		_expect("overlay is not classified as full block", not VoxelMeshBuilder.is_full_block_item(lib, id_cb_overlay))

	# 4. SubLevel partial-block collision parity
	if id_cb_slab >= 0:
		var sl := SUB_LEVEL.new()
		sl.configure(lib, grid.cell_size, Vector3i.ZERO, Callable(grid, "get_orientation_basis"))
		sl.ctm_grid = grid
		root.add_child(sl)
		sl.set_cells({Vector3i.ZERO: {"item": id_cb_slab, "orientation": 0, "color": test_color_idx}}, false)
		var found_half_box := false
		for child in sl.get_children():
			if child is CollisionShape3D and (child as CollisionShape3D).shape is BoxShape3D:
				var bs := (child as CollisionShape3D).shape as BoxShape3D
				if bs.size.y < grid.cell_size.y * 0.75:
					found_half_box = true
		_expect("sublevel bottom slab gets partial-height BoxShape3D", found_half_box)
		sl.queue_free()

	# 5. SubLevelHighlighterComponent grid alignment (no +0.5 offset)
	if id_floortile >= 0:
		var sl2 := SUB_LEVEL.new()
		sl2.configure(lib, grid.cell_size, Vector3i.ZERO, Callable(grid, "get_orientation_basis"))
		sl2.ctm_grid = grid
		root.add_child(sl2)
		sl2.set_cells({Vector3i(2, 1, -3): {"item": id_floortile, "orientation": 0, "color": -1}}, false)
		var hl_host := HIGHLIGHTER._SubLevelHighlightHost.new()
		hl_host.held_active = true
		hl_host.mode = HIGHLIGHTER.HighlightMode.BOTH
		root.add_child(hl_host)
		hl_host._update_sublevel_entry(sl2, sl2.get_instance_id(), 1, 1)
		var rec: Dictionary = hl_host._entries.get(sl2.get_instance_id(), {})
		var cells_mm := rec.get("cells") as MultiMeshInstance3D
		_expect("highlighter created cell MultiMesh", cells_mm != null and cells_mm.multimesh != null and cells_mm.multimesh.instance_count == 1)
		var expected_pos: Vector3 = sl2.cell_center_local(Vector3i(2, 1, -3))
		var hl_center: Vector3 = rec.get("center", Vector3.INF)
		_expect("highlighter wireframe center aligns with cell_center_local", hl_center.distance_to(expected_pos) < 0.001, "got=%s exp=%s" % [hl_center, expected_pos])
		hl_host.queue_free()
		sl2.queue_free()

	print("checks=%d failures=%d" % [_checks, _failures])
	if _failures == 0:
		print("=== PASS ===")
	quit(1 if _failures > 0 else 0)

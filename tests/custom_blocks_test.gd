extends SceneTree

## Headless tests for CustomBlockDef, CustomBlockMeshBuilder, CustomBlockRegistry,
## transparent 1-texel Bars, CBM ChunkMesher pass, BuildController
## placement resolution, and BlockMaterials integration.

const DEF_SCRIPT := preload("res://scripts/custom_blocks/custom_block_def.gd")
const MESH_BUILDER := preload("res://scripts/custom_blocks/custom_block_mesh_builder.gd")
const BLOCK_MATERIALS := preload("res://scripts/block_materials.gd")
const BLOCKS_LIBRARY_PATH := "res://resources/blocks/.tres"

const TEST_STORAGE := "user://custom_blocks_test_tmp"

var _checks: int = 0
var _failures: int = 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	print("=== custom blocks tests ===")

	_test_def_and_registry()
	_test_mesh_builder_shapes_and_surfaces()
	await _test_chunk_mesher_and_cbm()
	_test_build_controller_placement()
	_test_block_materials_custom()
	await _test_menu_scenes_load()
	_cleanup_test_storage()

	print("checks=%d failures=%d" % [_checks, _failures])
	print("=== %s ===" % ("PASS" if _failures == 0 else "FAIL"))
	quit(1 if _failures > 0 else 0)


func _expect(label: String, condition: bool, detail: String = "") -> void:
	_checks += 1
	if not condition:
		_failures += 1
		var suffix := "" if detail.is_empty() else " (" + detail + ")"
		printerr("FAIL: %s%s" % [label, suffix])


func _cleanup_test_storage() -> void:
	if not DirAccess.dir_exists_absolute(TEST_STORAGE):
		return
	var dir := DirAccess.open(TEST_STORAGE)
	if dir != null:
		dir.list_dir_begin()
		var fname := dir.get_next()
		while not fname.is_empty():
			if not dir.current_is_dir():
				DirAccess.remove_absolute(TEST_STORAGE.path_join(fname))
			fname = dir.get_next()
		dir.list_dir_end()
	DirAccess.remove_absolute(TEST_STORAGE)


func _test_def_and_registry() -> void:
	_cleanup_test_storage()

	var def := DEF_SCRIPT.new()
	def.display_name = "Test Crate!!"
	def.slug = DEF_SCRIPT.sanitize_slug(def.display_name)
	_expect("slug sanitized", def.slug == "test_crate", def.slug)

	def.material_id = "wood"
	def.directional_kind = DEF_SCRIPT.DIR_CARDINAL
	def.variants = ["block", "bar"]
	def.cbm_kind = "fence"
	def.cbm_group = "wood_fence"
	def.cbm_post_spacing = 2
	def.cbm_post_on_above = true
	def.cbm_post_on_below = false
	def.cbm_post_on_neighbor = true
	def.set_face("+y", "res://textures/autoblocks/concrete_plain.png", 90)
	def.set_face("+z", "res://textures/autoblocks/concrete_brick_colorbase.png", 180)

	var roundtrip := DEF_SCRIPT.from_dict(def.to_dict())
	_expect("def roundtrip slug", roundtrip.slug == "test_crate")
	_expect("def roundtrip material", roundtrip.material_id == "wood")
	_expect("def roundtrip directional", roundtrip.directional_kind == DEF_SCRIPT.DIR_CARDINAL)
	_expect("def roundtrip +y rot", roundtrip.get_face_rot("+y") == 90)
	_expect("def roundtrip +z rot", roundtrip.get_face_rot("+z") == 180)
	_expect("def roundtrip cbm_post_spacing", roundtrip.cbm_post_spacing == 2)
	_expect("def roundtrip cbm_post_on_above", roundtrip.cbm_post_on_above == true)
	_expect("def roundtrip cbm_post_on_below", roundtrip.cbm_post_on_below == false)
	_expect("def roundtrip cbm_post_on_neighbor", roundtrip.cbm_post_on_neighbor == true)

	var reg := root.get_node_or_null("CustomBlockRegistry")
	_expect("autoload CustomBlockRegistry present", reg != null)
	if reg == null:
		return

	reg.call("set_storage_dir", TEST_STORAGE)
	var err := int(reg.call("save_definition", def))
	_expect("registry save OK", err == OK, str(err))

	var id_before := int(reg.call("get_variant_item_id", "test_crate", "block"))
	_expect("registry monotonic ID >= 10000", id_before >= 10000, str(id_before))

	reg.call("reload")
	var reloaded: RefCounted = reg.call("get_definition", "test_crate")
	_expect("registry reload found def", reloaded != null)
	if reloaded != null:
		_expect("reloaded ID preserved", int(reloaded.get("variant_ids").get("block", -1)) == id_before)

	# Delete and create a new block: ID must never be recycled.
	reg.call("delete_definition", "test_crate")
	var def2 := DEF_SCRIPT.new()
	def2.display_name = "Second Block"
	def2.slug = "second_block"
	reg.call("save_definition", def2)
	var id2 := int(reg.call("get_variant_item_id", "second_block", "block"))
	_expect("registry never recycles deleted IDs", id2 > id_before, "%d <= %d" % [id2, id_before])


func _test_mesh_builder_shapes_and_surfaces() -> void:
	# 1. Surface grouping: 3 unique textures -> 3 surfaces.
	var def := DEF_SCRIPT.new()
	def.slug = "tri_tex"
	def.set_all_faces("res://textures/autoblocks/concrete_plain.png", 0)
	def.set_face("+y", "res://textures/autoblocks/concrete_brick_colorbase.png", 90)
	def.set_face("+z", "res://textures/autoblocks/concrete_flat_colorbase.png", 180)

	var block_mesh := MESH_BUILDER.build_variant_mesh(def, "block", "default")
	_expect("multi-face surface grouping (3 textures -> 3 surfaces)", block_mesh.get_surface_count() == 3, str(block_mesh.get_surface_count()))

	# 2. Transparent 1-texel Bar.
	var bar_def := DEF_SCRIPT.new()
	bar_def.slug = "iron_bars"
	bar_def.transparent = true
	var bar_center := MESH_BUILDER.build_variant_mesh(bar_def, "bar", "center")
	_expect("bar_center thickness == 1/16", is_equal_approx(bar_center.get_aabb().size.z, 1.0 / 16.0))
	var bar_mat := bar_center.surface_get_material(0) as StandardMaterial3D
	_expect("transparent bar uses ALPHA_SCISSOR", bar_mat != null and bar_mat.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR)

	var bar_side := MESH_BUILDER.build_variant_mesh(bar_def, "bar", "side")
	_expect("bar_side thickness == 1/16", is_equal_approx(bar_side.get_aabb().size.x, 1.0 / 16.0))


func _test_chunk_mesher_and_cbm() -> void:
	var reg := root.get_node_or_null("CustomBlockRegistry")
	if reg == null:
		return
	reg.call("set_storage_dir", TEST_STORAGE)

	# Create directional block, transparent bar, fence CBM, wall CBM, bar_connect CBM, stairs_connect CBM.
	var dir_def := DEF_SCRIPT.new()
	dir_def.display_name = "Dir Crate"
	dir_def.slug = "dir_crate"
	dir_def.directional_kind = DEF_SCRIPT.DIR_CARDINAL
	dir_def.variants = ["block", "bar"]
	dir_def.transparent = true
	reg.call("save_definition", dir_def)

	var fence_def := DEF_SCRIPT.new()
	fence_def.display_name = "Test Fence"
	fence_def.slug = "test_fence"
	fence_def.variants = ["block"]
	fence_def.cbm_kind = "fence"
	fence_def.cbm_group = "test_fence_grp"
	reg.call("save_definition", fence_def)

	var fence_sp_def := DEF_SCRIPT.new()
	fence_sp_def.display_name = "Test Fence Spaced"
	fence_sp_def.slug = "test_fence_sp"
	fence_sp_def.variants = ["block"]
	fence_sp_def.cbm_kind = "fence"
	fence_sp_def.cbm_group = "test_fence_grp"
	fence_sp_def.cbm_post_spacing = 2
	reg.call("save_definition", fence_sp_def)

	var fence_cond_def := DEF_SCRIPT.new()
	fence_cond_def.display_name = "Test Fence Conditional"
	fence_cond_def.slug = "test_fence_cond"
	fence_cond_def.variants = ["block"]
	fence_cond_def.cbm_kind = "fence"
	fence_cond_def.cbm_group = "test_fence_grp"
	fence_cond_def.cbm_post_spacing = 2
	fence_cond_def.cbm_post_on_above = true
	fence_cond_def.cbm_post_on_below = true
	fence_cond_def.cbm_post_on_neighbor = true
	reg.call("save_definition", fence_cond_def)

	var wall_def := DEF_SCRIPT.new()
	wall_def.display_name = "Test Wall"
	wall_def.slug = "test_wall"
	wall_def.variants = ["block"]
	wall_def.cbm_kind = "wall"
	reg.call("save_definition", wall_def)

	var stair_def := DEF_SCRIPT.new()
	stair_def.display_name = "Test CBM Stairs"
	stair_def.slug = "test_cbm_stairs"
	stair_def.variants = ["stairs"]
	stair_def.cbm_kind = "stairs_connect"
	reg.call("save_definition", stair_def)

	var container := Node3D.new()
	root.add_child(container)

	var grid := NavGridMap.new()
	grid.sync_settings_on_ready = false
	grid.baked_ao_enabled = false
	grid.mesh_library = load(BLOCKS_LIBRARY_PATH) as MeshLibrary
	grid.enable_greedy_meshing = true
	grid.enable_flow_fields = false
	grid.auto_generate_stairs = false
	grid.wall_force_enabled = false
	container.add_child(grid)
	await _pump_frames(2)

	var dir_id := int(reg.call("get_variant_item_id", "dir_crate", "block"))
	var bar_id := int(reg.call("get_variant_item_id", "dir_crate", "bar_center"))
	var bar_side_id := int(reg.call("get_variant_item_id", "dir_crate", "bar_side"))
	var fence_id := int(reg.call("get_variant_item_id", "test_fence", "block"))
	var fence_sp_id := int(reg.call("get_variant_item_id", "test_fence_sp", "block"))
	var fence_cond_id := int(reg.call("get_variant_item_id", "test_fence_cond", "block"))
	var wall_id := int(reg.call("get_variant_item_id", "test_wall", "block"))
	var stair_id := int(reg.call("get_variant_item_id", "test_cbm_stairs", "stairs"))

	_expect("grid has custom dir item", grid.mesh_library.get_item_mesh(dir_id) != null)
	_expect("grid registered directional kind", grid.get_directional_kind(dir_id) == NavGridMap.DirectionalKind.CARDINAL)
	_expect("grid registered fence CBM", grid.is_cbm_item(fence_id))

	var mesher := grid.get_mesher()
	_expect("ChunkMesher active", mesher != null)
	if mesher != null:
		mesher.threaded_meshing = false
		var dir_info: Dictionary = mesher._item_info.get(dir_id, {})
		var bar_info: Dictionary = mesher._item_info.get(bar_id, {})
		var bar_side_info: Dictionary = mesher._item_info.get(bar_side_id, {})
		var fence_info: Dictionary = mesher._item_info.get(fence_id, {})
		_expect("directional block bypasses greedy cube", not bool(dir_info.get("cube", true)))
		_expect("transparent bar opaque == false", not bool(bar_info.get("opaque", true)))
		_expect("transparent bar_side bypasses greedy box", not bool(bar_side_info.get("box", true)))
		_expect("fence CBM flag == true", bool(fence_info.get("cbm", false)))

		# Test fence connection vertex count increases when neighbor fence is added.
		grid.place_block(Vector3i(2, 1, 2), fence_id, 0)
		await _pump_frames(3)
		var isolated_verts := _count_chunk_vertices(mesher, Vector2i(0, 0))
		grid.place_block(Vector3i(3, 1, 2), fence_id, 0)
		await _pump_frames(3)
		var connected_verts := _count_chunk_vertices(mesher, Vector2i(0, 0))
		_expect("fence CBM adds arm geometry on neighbor", connected_verts > isolated_verts * 2, "%d vs %d" % [connected_verts, isolated_verts])

		# Test wall CBM + trimesh collision generation.
		grid.place_block(Vector3i(6, 1, 6), wall_id, 0)
		await _pump_frames(3)
		var col_node := mesher._collision_nodes.get(Vector2i(0, 0)) as StaticBody3D
		_expect("CBM chunk builds trimesh collision body", col_node != null and col_node.get_child_count() > 0)

		# Test connecting stairs inner/outer corner change.
		var ori_n := grid.get_stair_orientation(Vector3i(0, 0, -1), Vector3.BACK)
		var ori_e := grid.get_stair_orientation(Vector3i(1, 0, 0), Vector3.BACK)
		grid.place_block(Vector3i(10, 1, 10), stair_id, ori_n)
		await _pump_frames(3)
		var stair_solo_verts := _count_chunk_vertices(mesher, Vector2i(0, 0))
		grid.place_block(Vector3i(10, 1, 11), stair_id, ori_e)
		await _pump_frames(3)
		var stair_corner_verts := _count_chunk_vertices(mesher, Vector2i(0, 0))
		_expect("connecting stairs corner changes geometry", stair_corner_verts > stair_solo_verts, "%d vs %d" % [stair_corner_verts, stair_solo_verts])

		# Test cbm_post_spacing omits post on straight middle cell (x=2, period=3),
		# and cbm_post_on_above/below/neighbor conditionally re-enable the post.
		var parts_sp := MESH_BUILDER.build_cbm_parts(fence_sp_def, "block", "fence")
		_expect("fence CBM parts include arm_no_post_+x", parts_sp.has("arm_no_post_+x"))

		# Compare 3-fence straight run at x=1,2,3: spacing=0 vs spacing=2 (x=2 is postless).
		var base_before_run := _count_chunk_vertices(mesher, Vector2i(0, 0))
		grid.place_block(Vector3i(1, 5, 13), fence_id, 0)
		grid.place_block(Vector3i(2, 5, 13), fence_id, 0)
		grid.place_block(Vector3i(3, 5, 13), fence_id, 0)
		await _pump_frames(3)
		var run_all_posts_delta := _count_chunk_vertices(mesher, Vector2i(0, 0)) - base_before_run

		grid.place_block(Vector3i(2, 5, 13), fence_sp_id, 0)
		await _pump_frames(3)
		var run_spaced_delta := _count_chunk_vertices(mesher, Vector2i(0, 0)) - base_before_run
		_expect("post_spacing omits post on straight middle fence", run_spaced_delta < run_all_posts_delta, "%d vs %d" % [run_spaced_delta, run_all_posts_delta])

		# Switch middle fence to conditional post rules (still postless when nothing above/below/beside).
		grid.place_block(Vector3i(2, 5, 13), fence_cond_id, 0)
		await _pump_frames(3)
		var run_cond_plain_delta := _count_chunk_vertices(mesher, Vector2i(0, 0)) - base_before_run
		_expect("conditional fence stays postless without triggers", run_cond_plain_delta == run_spaced_delta, "%d vs %d" % [run_cond_plain_delta, run_spaced_delta])

		# Place non-same-group block (wall_id) above x=2 -> forces post to generate!
		var post_verts_diff := run_all_posts_delta - run_spaced_delta
		grid.place_block(Vector3i(2, 6, 13), wall_id, 0)
		await _pump_frames(3)
		var with_above_trigger := _count_chunk_vertices(mesher, Vector2i(0, 0))
		# Compare against fence_sp_id (post_on_above=false) with the exact same wall above:
		grid.place_block(Vector3i(2, 5, 13), fence_sp_id, 0)
		await _pump_frames(3)
		var without_above_trigger := _count_chunk_vertices(mesher, Vector2i(0, 0))
		_expect("post_on_above forces post when non-group block is above", with_above_trigger - without_above_trigger == post_verts_diff, "%d vs %d" % [with_above_trigger - without_above_trigger, post_verts_diff])

		# Clean above and test post_on_below with wall_id below x=2.
		grid.place_block(Vector3i(2, 6, 13), -1, 0)
		grid.place_block(Vector3i(2, 4, 13), wall_id, 0)
		grid.place_block(Vector3i(2, 5, 13), fence_cond_id, 0)
		await _pump_frames(3)
		var with_below_trigger := _count_chunk_vertices(mesher, Vector2i(0, 0))
		grid.place_block(Vector3i(2, 5, 13), fence_sp_id, 0)
		await _pump_frames(3)
		var without_below_trigger := _count_chunk_vertices(mesher, Vector2i(0, 0))
		_expect("post_on_below forces post when non-group block is below", with_below_trigger - without_below_trigger == post_verts_diff, "%d vs %d" % [with_below_trigger - without_below_trigger, post_verts_diff])

		# Verify fence with connect_non_group=false does NOT connect to adjacent opaque solid block.
		var solid_id := grid.mesh_library.find_item_by_name("Auto_concrete_flat_colorbase")
		if solid_id == -1:
			solid_id = dir_id
		if solid_id != -1:
			var before_iso_test := _count_chunk_vertices(mesher, Vector2i(0, 0))
			grid.place_block(Vector3i(12, 5, 2), fence_id, 0)
			await _pump_frames(3)
			var one_fence_verts := _count_chunk_vertices(mesher, Vector2i(0, 0)) - before_iso_test
			grid.remove_block(Vector3i(12, 5, 2), false)
			grid.place_block(Vector3i(13, 5, 2), solid_id, 0)
			await _pump_frames(3)
			var one_solid_verts := _count_chunk_vertices(mesher, Vector2i(0, 0)) - before_iso_test
			grid.place_block(Vector3i(12, 5, 2), fence_id, 0)
			await _pump_frames(3)
			var combined_verts := _count_chunk_vertices(mesher, Vector2i(0, 0)) - before_iso_test
			_expect("fence without connect_non_group does not add arm to solid block", combined_verts == one_fence_verts + one_solid_verts, "%d vs %d" % [combined_verts, one_fence_verts + one_solid_verts])

	container.queue_free()
	await process_frame


func _pump_frames(count: int) -> void:
	for _i in count:
		await process_frame


func _count_chunk_vertices(mesher: ChunkMesher, chunk: Vector2i) -> int:
	var mi := mesher._chunk_nodes.get(chunk) as MeshInstance3D
	if mi == null or mi.mesh == null:
		return 0
	var total := 0
	for s in mi.mesh.get_surface_count():
		var arr := mi.mesh.surface_get_arrays(s)
		if not arr.is_empty() and arr[Mesh.ARRAY_VERTEX] != null:
			total += (arr[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
	return total


func _test_build_controller_placement() -> void:
	var reg := root.get_node_or_null("CustomBlockRegistry")
	if reg == null:
		return

	var grid := NavGridMap.new()
	grid.mesh_library = load(BLOCKS_LIBRARY_PATH) as MeshLibrary
	grid.enable_greedy_meshing = false
	grid.auto_generate_stairs = false
	root.add_child(grid)

	var fake_player := CharacterBody3D.new()
	fake_player.position = Vector3(0.0, 0.0, 5.0)
	root.add_child(fake_player)

	var bc_script := load("res://scripts/BuildController.gd") as GDScript
	var bc: Node = bc_script.new()
	bc.grid_map = grid
	bc.player = fake_player
	bc._build_library_index()

	var bar_center_id := int(reg.call("get_variant_item_id", "dir_crate", "bar_center"))
	var bar_side_id := int(reg.call("get_variant_item_id", "dir_crate", "bar_side"))
	var bar_top_id := int(reg.call("get_variant_item_id", "dir_crate", "bar_top"))

	var test_cells: Array[Vector3i] = [Vector3i(0, 1, 0)]

	# Center quadrant -> Bar_Center
	bc._last_face_info = {
		"axis": Vector3.UP,
		"zone": bc.FACE_ZONE_CENTER,
		"tangent_u": Vector3.RIGHT,
		"tangent_v": Vector3.BACK,
	}
	var res_center: Dictionary = bc._resolve_placement(bar_center_id, test_cells)
	_expect("Bar center quadrant resolves Bar_Center", int(res_center["item"]) == bar_center_id)

	# Outer right quadrant on floor -> Bar_Side
	bc._last_face_info["zone"] = bc.FACE_ZONE_RIGHT
	var res_side: Dictionary = bc._resolve_placement(bar_center_id, test_cells)
	_expect("Bar outer quadrant on floor resolves Bar_Side", int(res_side["item"]) == bar_side_id)

	# Top quadrant on wall -> Bar_Top
	bc._last_face_info = {
		"axis": Vector3.BACK,
		"zone": bc.FACE_ZONE_TOP,
		"tangent_u": Vector3.RIGHT,
		"tangent_v": Vector3.UP,
	}
	var res_top: Dictionary = bc._resolve_placement(bar_center_id, test_cells)
	_expect("Bar top quadrant on wall resolves Bar_Top", int(res_top["item"]) == bar_top_id)

	bc.free()
	fake_player.queue_free()
	grid.queue_free()


func _test_block_materials_custom() -> void:
	var reg := root.get_node_or_null("CustomBlockRegistry")
	if reg == null:
		return
	var wood_def := DEF_SCRIPT.new()
	wood_def.display_name = "Oak Custom"
	wood_def.slug = "oak_custom"
	wood_def.material_id = "planks"
	wood_def.variants = ["block", "bar"]
	reg.call("save_definition", wood_def)

	_expect("BlockMaterials variant_of bar_center == bar", BLOCK_MATERIALS.variant_of("Custom_Bar_Center_oak_custom") == "bar")
	_expect("BlockMaterials material_name strips Custom_Bar_Center_", BLOCK_MATERIALS.material_name("Custom_Bar_Center_oak_custom") == "oak_custom")
	_expect("BlockMaterials material_id resolves custom planks", BLOCK_MATERIALS.material_id("Custom_Bar_Center_oak_custom") == "planks", BLOCK_MATERIALS.material_id("Custom_Bar_Center_oak_custom"))

	# Unified materials across normal, CTM, and custom/CBM
	_expect("Unified Metal: CTM sheetmetal", BLOCK_MATERIALS.material_id("Auto_Connect_sheetmetal_clean_colorbase") == "metal")
	_expect("Unified Metal: normal sheetmetal", BLOCK_MATERIALS.material_id("Auto_sheetmetal_green") == "metal")
	_expect("Unified Planks: CTM hardwood", BLOCK_MATERIALS.material_id("Auto_Connect_hardwood_cornered") == "planks")

	# Colorbase support
	var shoji := DEF_SCRIPT.new()
	shoji.display_name = "Shoji Bars"
	shoji.slug = "shoji_bars"
	shoji.material_id = "metal"
	shoji.transparent = true
	shoji.is_colorbase = true
	shoji.cbm_kind = "bar_connect"
	shoji.variants = ["bar"]
	reg.call("save_definition", shoji)
	var shoji_slots: Array[Dictionary] = shoji.variant_slots()
	_expect("Colorbase bar_center ends with _colorbase", String(shoji_slots[0]["item_name"]) == "Custom_Bar_Center_shoji_bars_colorbase")
	_expect("Colorbase passes ColorPaletteDB.is_colorbase_name", ColorPaletteDB.is_colorbase_name(String(shoji_slots[0]["item_name"])))
	_expect("Colorbase resolves custom metal material", BLOCK_MATERIALS.material_id(String(shoji_slots[0]["item_name"])) == "metal")

	# Material save/delete round-trip on temp path
	var tmp_mat_path := "user://test_block_materials_tmp.json"
	var save_err := BLOCK_MATERIALS.save_material({
		"id": "titanium",
		"label": "Titanium",
		"prefixes": ["titanium"],
		"properties": {"base_stability": 1.0, "stability_reach": 12, "base_durability": 1.0, "base_weight": 1.5, "buoyancy": 0.0, "base_path_cost": 1.0, "flammability": 0.0},
	}, tmp_mat_path)
	_expect("BlockMaterials.save_material OK", save_err == OK)
	var del_err := BLOCK_MATERIALS.delete_material("titanium", tmp_mat_path)
	_expect("BlockMaterials.delete_material OK", del_err == OK)
	if FileAccess.file_exists(tmp_mat_path):
		DirAccess.remove_absolute(tmp_mat_path)

	# Bar 5-quadrant placement with bar_connect CBM
	var cbm_grid := NavGridMap.new()
	cbm_grid.mesh_library = load(BLOCKS_LIBRARY_PATH) as MeshLibrary
	cbm_grid.enable_greedy_meshing = false
	cbm_grid.auto_generate_stairs = false
	root.add_child(cbm_grid)
	var cbm_player := CharacterBody3D.new()
	cbm_player.position = Vector3(0.0, 0.0, 5.0)
	root.add_child(cbm_player)
	var bc_script := load("res://scripts/BuildController.gd") as GDScript
	var bc2: Node = bc_script.new()
	bc2.grid_map = cbm_grid
	bc2.player = cbm_player
	bc2._build_library_index()
	var shoji_center_id := int(reg.call("get_variant_item_id", "shoji_bars", "bar_center"))
	var shoji_side_id := int(reg.call("get_variant_item_id", "shoji_bars", "bar_side"))
	var shoji_top_id := int(reg.call("get_variant_item_id", "shoji_bars", "bar_top"))
	var shoji_bot_id := int(reg.call("get_variant_item_id", "shoji_bars", "bar_bottom"))
	var cells2: Array[Vector3i] = [Vector3i(0, 1, 0)]
	bc2._last_face_info = {"axis": Vector3.UP, "zone": bc2.FACE_ZONE_CENTER, "tangent_u": Vector3.RIGHT, "tangent_v": Vector3.BACK}
	var r_c: Dictionary = bc2._resolve_placement(shoji_center_id, cells2)
	_expect("bar_connect CBM center -> Bar_Center ori 0", int(r_c["item"]) == shoji_center_id and int(r_c["orientation"]) == 0)
	bc2._last_face_info["zone"] = bc2.FACE_ZONE_RIGHT
	var r_s: Dictionary = bc2._resolve_placement(shoji_center_id, cells2)
	_expect("bar_connect CBM outer floor -> Bar_Side", int(r_s["item"]) == shoji_side_id)
	bc2._last_face_info = {"axis": Vector3.BACK, "zone": bc2.FACE_ZONE_TOP, "tangent_u": Vector3.RIGHT, "tangent_v": Vector3.UP}
	var r_t: Dictionary = bc2._resolve_placement(shoji_center_id, cells2)
	_expect("bar_connect CBM wall top -> Bar_Top", int(r_t["item"]) == shoji_top_id)
	bc2._last_face_info["zone"] = bc2.FACE_ZONE_BOTTOM
	var r_b: Dictionary = bc2._resolve_placement(shoji_center_id, cells2)
	_expect("bar_connect CBM wall bottom -> Bar_Bottom", int(r_b["item"]) == shoji_bot_id)
	bc2.free()
	cbm_player.queue_free()
	cbm_grid.queue_free()


func _test_menu_scenes_load() -> void:
	var be_scene := load("res://scenes/menu/block_editor.tscn") as PackedScene
	_expect("block_editor.tscn loads", be_scene != null)
	if be_scene != null:
		var be := be_scene.instantiate()
		_expect("block_editor.tscn instantiates", be != null)
		if be != null:
			root.add_child(be)
			await process_frame
			be.queue_free()
			await process_frame

	var mm_scene := load("res://scenes/menu/main_menu.tscn") as PackedScene
	_expect("main_menu.tscn loads", mm_scene != null)
	if mm_scene != null:
		var mm := mm_scene.instantiate()
		_expect("main_menu.tscn instantiates", mm != null)
		if mm != null:
			var btn := mm.get_node_or_null("Panel/ExtrasPanel/BlockEditor")
			_expect("main_menu has ExtrasPanel/BlockEditor button", btn != null)
			mm.free()

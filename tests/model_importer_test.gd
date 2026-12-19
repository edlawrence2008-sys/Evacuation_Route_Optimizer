extends SceneTree

## Headless tests for the 3D Model Importer:
##   - CIE76 CIELAB conversion & nearest palette matching
##   - Outer-shell vs solid-fill SAT triangle voxelization
##   - Surface-normal classification (blocks, stairs, upside-down stairs, slabs)
##   - Runtime .glb export & reload via GLTFDocument
##   - ModelBlueprintStore save/load/delete, preview mesh, and NavGridMap stamping
##   - Scene loading for model_importer.tscn, model_importer_tool.tscn, main_menu.tscn

const CIE76 := preload("res://scripts/model_importer/color_cie76.gd")
const VOXELIZER := preload("res://scripts/model_importer/model_voxelizer.gd")
const BLUEPRINT_STORE := preload("res://scripts/model_importer/model_blueprint_store.gd")
const BLOCKS_LIBRARY_PATH := "res://resources/blocks/.tres"
const TEST_BP_DIR := "user://model_importer_test_tmp"
const TEST_GLB_PATH := "user://model_importer_test_mesh.glb"

var _checks: int = 0
var _failures: int = 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	print("=== model importer tests ===")

	_test_cie76()
	_test_shell_vs_solid_and_slopes()
	_test_glb_runtime_roundtrip()
	await _test_blueprint_store_and_stamping()
	await _test_scenes_load()
	_cleanup()

	print("checks=%d failures=%d" % [_checks, _failures])
	print("=== %s ===" % ("PASS" if _failures == 0 else "FAIL"))
	quit(1 if _failures > 0 else 0)


func _expect(label: String, condition: bool, detail: String = "") -> void:
	_checks += 1
	if not condition:
		_failures += 1
		var suffix := "" if detail.is_empty() else " (" + detail + ")"
		printerr("FAIL: %s%s" % [label, suffix])


func _cleanup() -> void:
	var global_glb := ProjectSettings.globalize_path(TEST_GLB_PATH)
	if FileAccess.file_exists(global_glb):
		DirAccess.remove_absolute(global_glb)
	var global_dir := ProjectSettings.globalize_path(TEST_BP_DIR)
	if DirAccess.dir_exists_absolute(global_dir):
		var dir := DirAccess.open(TEST_BP_DIR)
		if dir != null:
			dir.list_dir_begin()
			var f := dir.get_next()
			while not f.is_empty():
				if not dir.current_is_dir():
					DirAccess.remove_absolute(global_dir.path_join(f))
				f = dir.get_next()
			dir.list_dir_end()
		DirAccess.remove_absolute(global_dir)


func _test_cie76() -> void:
	var lab_black := CIE76.srgb_to_lab(Color(0, 0, 0, 1))
	var lab_white := CIE76.srgb_to_lab(Color(1, 1, 1, 1))
	_expect("CIE76 black L* ~= 0", absf(lab_black.x) < 0.01, str(lab_black))
	_expect("CIE76 white L* ~= 100", absf(lab_white.x - 100.0) < 0.1, str(lab_white))

	var palette: Array[Color] = [
		Color(0.9, 0.1, 0.1, 1.0),
		Color(0.1, 0.85, 0.15, 1.0),
		Color(0.1, 0.15, 0.9, 1.0),
	]
	var labs := CIE76.precompute_lab_palette(palette)
	_expect("CIE76 matches red", CIE76.find_nearest_palette_index(Color(0.8, 0.2, 0.15), labs) == 0)
	_expect("CIE76 matches green", CIE76.find_nearest_palette_index(Color(0.15, 0.7, 0.2), labs) == 1)
	_expect("CIE76 matches blue", CIE76.find_nearest_palette_index(Color(0.05, 0.2, 0.8), labs) == 2)


func _test_shell_vs_solid_and_slopes() -> void:
	var lib := load(BLOCKS_LIBRARY_PATH) as MeshLibrary
	_expect("blocks MeshLibrary loaded", lib != null)
	if lib == null:
		return

	# 1. BoxMesh: outer shell must be hollow (fewer cells than solid fill).
	var box := BoxMesh.new()
	box.size = Vector3(2, 2, 2)
	var box_tris := VOXELIZER.extract_mesh_triangles(box)
	_expect("BoxMesh triangle extraction ok", bool(box_tris["ok"]))

	var bp_shell := VOXELIZER.voxelize_triangles(box_tris["triangles"], lib, {
		"target_size": 8,
		"shell_only": true,
		"use_slopes": false,
	})
	var bp_solid := VOXELIZER.voxelize_triangles(box_tris["triangles"], lib, {
		"target_size": 8,
		"shell_only": false,
		"use_slopes": false,
	})
	_expect("shell voxelization ok", bool(bp_shell["ok"]))
	_expect("solid voxelization ok", bool(bp_solid["ok"]))
	var shell_count := (bp_shell["cells"] as Array).size()
	var solid_count := (bp_solid["cells"] as Array).size()
	_expect("outer shell has fewer cells than solid fill", shell_count > 0 and shell_count < solid_count, "%d vs %d" % [shell_count, solid_count])

	# 2. SphereMesh: normal classification must produce stairs and upside-down stairs.
	var sphere := SphereMesh.new()
	sphere.radius = 1.0
	sphere.height = 2.0
	var sp_mat := StandardMaterial3D.new()
	sp_mat.albedo_color = Color(0.2, 0.75, 0.3, 1.0)
	var sp_tris := VOXELIZER.extract_mesh_triangles(sphere, Transform3D.IDENTITY, sp_mat)
	var bp_sloped := VOXELIZER.voxelize_triangles(sp_tris["triangles"], lib, {
		"target_size": 12,
		"shell_only": true,
		"use_slopes": true,
		"color_mode": VOXELIZER.COLOR_MODE_PALETTE,
	})
	_expect("sphere sloped voxelization ok", bool(bp_sloped["ok"]))
	var palette_items: Array = bp_sloped.get("palette_items", [])
	var has_stairs := false
	var has_ud_stairs := false
	for nm_var: Variant in palette_items:
		var nm := String(nm_var)
		if nm.contains("Stairs_UpsideDown_"):
			has_ud_stairs = true
		elif nm.contains("Stairs_"):
			has_stairs = true
	_expect("normal classification emits upright Stairs on upper sphere slopes", has_stairs, str(palette_items))
	_expect("normal classification emits UpsideDown Stairs on lower sphere slopes", has_ud_stairs, str(palette_items))

	# 3. Block library CIE76 mode also succeeds.
	var bp_lib := VOXELIZER.voxelize_triangles(sp_tris["triangles"], lib, {
		"target_size": 8,
		"shell_only": true,
		"use_slopes": true,
		"color_mode": VOXELIZER.COLOR_MODE_LIBRARY,
	})
	_expect("block_library CIE76 mode succeeds", bool(bp_lib["ok"]) and (bp_lib["cells"] as Array).size() > 0)


func _test_glb_runtime_roundtrip() -> void:
	var lib := load(BLOCKS_LIBRARY_PATH) as MeshLibrary
	if lib == null:
		return

	# Export a real .glb using GLTFDocument and load it back via ModelVoxelizer.
	var scene_root := Node3D.new()
	var mi := MeshInstance3D.new()
	var prism := PrismMesh.new()
	prism.size = Vector3(2.0, 2.0, 2.0)
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.85, 0.3, 0.2, 1.0)
	prism.material = mat
	mi.mesh = prism
	scene_root.add_child(mi)

	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	var append_err := doc.append_from_scene(scene_root, state)
	var write_err := doc.write_to_filesystem(state, ProjectSettings.globalize_path(TEST_GLB_PATH))
	scene_root.free()
	_expect("temporary .glb exported cleanly", append_err == OK and write_err == OK, "%d / %d" % [append_err, write_err])

	var loaded := VOXELIZER.load_gltf_triangles(TEST_GLB_PATH)
	_expect("load_gltf_triangles succeeded on .glb", bool(loaded["ok"]), String(loaded.get("error", "")))
	if bool(loaded["ok"]):
		var bp := VOXELIZER.voxelize_triangles(loaded["triangles"], lib, {
			"target_size": 10,
			"shell_only": true,
			"use_slopes": true,
		})
		_expect("GLB voxelization produced cells", bool(bp["ok"]) and (bp["cells"] as Array).size() > 0)


func _test_blueprint_store_and_stamping() -> void:
	var lib := load(BLOCKS_LIBRARY_PATH) as MeshLibrary
	if lib == null:
		return

	var box := BoxMesh.new()
	box.size = Vector3(1, 1, 1)
	var tris := VOXELIZER.extract_mesh_triangles(box)
	var bp := VOXELIZER.voxelize_triangles(tris["triangles"], lib, {
		"target_size": 4,
		"shell_only": true,
		"use_slopes": false,
	})
	var slug := BLUEPRINT_STORE.save_blueprint(bp, "Test Crate Model", TEST_GLB_PATH, TEST_BP_DIR)
	_expect("blueprint saved with sanitized slug", slug == "test_crate_model", slug)

	var listed := BLUEPRINT_STORE.list_blueprints(TEST_BP_DIR)
	_expect("list_blueprints finds saved blueprint", listed.size() == 1, str(listed.size()))

	var reloaded := BLUEPRINT_STORE.load_blueprint(slug, TEST_BP_DIR)
	_expect("reloaded blueprint matches cell count", (reloaded.get("cells", []) as Array).size() == (bp.get("cells", []) as Array).size())

	var preview_mesh := BLUEPRINT_STORE.build_preview_mesh(reloaded, lib)
	_expect("preview mesh built with surfaces", preview_mesh != null and preview_mesh.get_surface_count() > 0)

	# Stamp into NavGridMap
	var grid := NavGridMap.new()
	grid.sync_settings_on_ready = false
	grid.baked_ao_enabled = false
	grid.mesh_library = lib
	grid.enable_greedy_meshing = false
	grid.enable_flow_fields = false
	grid.auto_generate_stairs = false
	grid.wall_force_enabled = false
	root.add_child(grid)
	await process_frame

	var placed := BLUEPRINT_STORE.stamp_to_grid(reloaded, grid, Vector3i(4, 1, 4), 1, true)
	_expect("stamp_to_grid placed all blueprint cells", placed == (reloaded.get("cells", []) as Array).size(), str(placed))
	grid.queue_free()
	await process_frame

	_expect("delete_blueprint removes saved file", BLUEPRINT_STORE.delete_blueprint(slug, TEST_BP_DIR))


func _test_scenes_load() -> void:
	for path: String in [
		"res://scenes/menu/model_importer.tscn",
		"res://scenes/useables/model_importer_tool.tscn",
		"res://scenes/menu/main_menu.tscn",
	]:
		var ps := load(path) as PackedScene
		_expect("PackedScene loads: " + path.get_file(), ps != null)
		if ps != null:
			var inst := ps.instantiate()
			_expect("Scene instantiates: " + path.get_file(), inst != null)
			if inst != null:
				inst.free()
	await process_frame

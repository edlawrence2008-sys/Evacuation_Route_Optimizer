extends SceneTree

## Structural draw-order & transparency architecture lint + runtime test:
## 1. Verifies RenderOrder band ordering invariants.
## 2. Static audit of `scripts/**/*.gd` ensuring zero raw integer `render_priority`
##    assignments and that every `no_depth_test = true` sits in a RenderOrder XRAY/MENU band.
## 3. Runtime verification of:
##    - Framed CTM glass -> TRANSPARENCY_ALPHA_DEPTH_PRE_PASS + RenderOrder.WORLD_TRANSPARENT
##    - ChunkMesher transparent surface separation into tight-AABB `_transparent_chunk_nodes`
##      while preserving full trimesh collision
##    - WorldFire per-chunk MultiMeshInstance3D bucketing at RenderOrder.WORLD_TRANSPARENT
##    - WaterWorld & HazardWorld render priorities and coplanar sorting_offset

const CTM_BUILDER = preload("res://scripts/connected_texture_builder.gd")
const WORLD_FIRE = preload("res://scripts/world/world_fire.gd")
const WATER_WORLD = preload("res://scripts/world/water_world.gd")
const HAZARD_WORLD = preload("res://scripts/world/hazard_world.gd")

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


func _collect_gd_files(dir_path: String, out: Array[String]) -> void:
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return
	dir.list_dir_begin()
	var name := dir.get_next()
	while not name.is_empty():
		if not name.begins_with("."):
			var full := dir_path.path_join(name)
			if dir.current_is_dir():
				_collect_gd_files(full, out)
			elif name.ends_with(".gd"):
				out.append(full)
		name = dir.get_next()
	dir.list_dir_end()


func _run() -> void:
	# 1. Band ordering invariants
	_expect("CLOUDS_FAR < CLOUDS_NEAR", RenderOrder.CLOUDS_FAR < RenderOrder.CLOUDS_NEAR)
	_expect("CLOUDS_NEAR < UNDERWATER_CAUSTICS", RenderOrder.CLOUDS_NEAR < RenderOrder.UNDERWATER_CAUSTICS)
	_expect("UNDERWATER_CAUSTICS < WORLD_TRANSPARENT", RenderOrder.UNDERWATER_CAUSTICS < RenderOrder.WORLD_TRANSPARENT)
	_expect("WORLD_TRANSPARENT == 0", RenderOrder.WORLD_TRANSPARENT == 0)
	_expect("WORLD_TRANSPARENT < BUILD_GHOST", RenderOrder.WORLD_TRANSPARENT < RenderOrder.BUILD_GHOST)
	_expect("BUILD_GHOST < FACE_INDICATOR", RenderOrder.BUILD_GHOST < RenderOrder.FACE_INDICATOR)
	_expect("FACE_INDICATOR < XRAY_FILL", RenderOrder.FACE_INDICATOR < RenderOrder.XRAY_FILL)
	_expect("XRAY_FILL < XRAY_WIRE < XRAY_LABEL", RenderOrder.XRAY_FILL < RenderOrder.XRAY_WIRE and RenderOrder.XRAY_WIRE < RenderOrder.XRAY_LABEL)
	_expect("XRAY_LABEL < MENU_BG", RenderOrder.XRAY_LABEL < RenderOrder.MENU_BG)
	_expect("water sorting offsets are positive", RenderOrder.WATER_FOAM_SORTING_OFFSET > 0.0 and RenderOrder.WATER_RIPPLE_SORTING_OFFSET > 0.0)

	# 2. Static audit of scripts/**/*.gd
	var gd_files: Array[String] = []
	_collect_gd_files("res://scripts", gd_files)
	var raw_prio_re := RegEx.new()
	raw_prio_re.compile("render_priority\\s*=\\s*-?\\d+")
	var raw_hits: Array[String] = []
	var missing_xray_prio: Array[String] = []

	for path: String in gd_files:
		if path.ends_with("/render_order.gd"):
			continue
		var txt := FileAccess.get_file_as_string(path)
		var lines := txt.split("\n")
		for idx in lines.size():
			var trimmed := lines[idx].strip_edges()
			if trimmed.begins_with("#"):
				continue
			if raw_prio_re.search(trimmed) != null:
				raw_hits.append("%s:%d: %s" % [path, idx + 1, trimmed])
			if trimmed.contains("no_depth_test = true"):
				var found_band := false
				var lo := maxi(0, idx - 6)
				var hi := mini(lines.size() - 1, idx + 10)
				for j in range(lo, hi + 1):
					if lines[j].contains("RenderOrder.XRAY_") or lines[j].contains("RenderOrder.MENU_"):
						found_band = true
						break
				if not found_band:
					missing_xray_prio.append("%s:%d: %s" % [path, idx + 1, trimmed])

	_expect("zero raw integer render_priority in scripts/", raw_hits.is_empty(), ", ".join(raw_hits))
	_expect("every no_depth_test=true in scripts/ uses RenderOrder.XRAY/MENU", missing_xray_prio.is_empty(), ", ".join(missing_xray_prio))

	# 3. Framed CTM glass -> ALPHA_FRAMED_BLEND (TRANSPARENCY_ALPHA_DEPTH_PRE_PASS)
	var glass_img := Image.create(16, 16, false, Image.FORMAT_RGBA8)
	glass_img.fill(Color(0.8, 0.9, 1.0, 0.35))
	for x in 16:
		glass_img.set_pixel(x, 0, Color(0.9, 0.9, 0.9, 1.0))
		glass_img.set_pixel(x, 15, Color(0.9, 0.9, 0.9, 1.0))
	_expect("framed CTM glass classifies as ALPHA_FRAMED_BLEND", CTM_BUILDER._atlas_alpha_mode(glass_img) == CTM_BUILDER.ALPHA_FRAMED_BLEND)
	var pure_glass_img := Image.create(16, 16, false, Image.FORMAT_RGBA8)
	pure_glass_img.fill(Color(0.8, 0.9, 1.0, 0.35))
	_expect("pure translucent CTM classifies as ALPHA_BLEND", CTM_BUILDER._atlas_alpha_mode(pure_glass_img) == CTM_BUILDER.ALPHA_BLEND)

	# 4. ChunkMesher separates blended transparent surfaces into tight-AABB node + keeps collision
	var lib := MeshLibrary.new()
	var opaque_box := BoxMesh.new()
	opaque_box.size = Vector3.ONE
	var opaque_mat := StandardMaterial3D.new()
	opaque_box.material = opaque_mat
	lib.create_item(1)
	lib.set_item_mesh(1, opaque_box)
	lib.set_item_name(1, "stone")

	var glass_box := BoxMesh.new()
	glass_box.size = Vector3.ONE
	var glass_mat := StandardMaterial3D.new()
	glass_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	glass_mat.albedo_color = Color(0.7, 0.9, 1.0, 0.4)
	glass_mat.render_priority = RenderOrder.WORLD_TRANSPARENT
	glass_box.material = glass_mat
	lib.create_item(2)
	lib.set_item_mesh(2, glass_box)
	lib.set_item_name(2, "glass")

	var grid := NavGridMap.new()
	grid.sync_settings_on_ready = false
	grid.mesh_library = lib
	grid.enable_greedy_meshing = true
	grid.baked_ao_enabled = false
	root.add_child(grid)
	await process_frame
	await process_frame

	grid.place_block(Vector3i(0, 0, 0), 1)
	grid.place_block(Vector3i(12, 5, 12), 2)
	var mesher: ChunkMesher = grid.get_mesher()
	if mesher != null:
		mesher.threaded_meshing = false
		mesher.process()
		await process_frame
		mesher.process()
		var ck := Vector2i(0, 0)
		var has_trans := mesher._transparent_chunk_nodes.has(ck)
		_expect("ChunkMesher splits blended transparents into _transparent_chunk_nodes", has_trans)
		if has_trans:
			var tnode: MeshInstance3D = mesher._transparent_chunk_nodes[ck]
			var taabb: AABB = tnode.mesh.get_aabb()
			_expect("transparent chunk node has tight AABB around glass only", taabb.size.length() < 2.5, str(taabb))
		_expect("chunk with opaque + transparent keeps collision", mesher.has_chunk_collision(ck))

	# 5. WorldFire per-chunk bucketing & priority
	var wf := WORLD_FIRE.new()
	root.add_child(wf)
	wf.setup(grid)
	grid.place_block(Vector3i(20, 0, 20), 1)
	wf.ignite_cell(Vector3i(0, 0, 0))
	wf.ignite_cell(Vector3i(20, 0, 20))
	wf.refresh_visual()
	_expect("WorldFire buckets flames per chunk (2 chunks -> 2 buckets)", wf._chunk_visuals.size() == 2, str(wf._chunk_visuals.size()))
	_expect("WorldFire material priority == WORLD_TRANSPARENT", wf._material != null and wf._material.render_priority == RenderOrder.WORLD_TRANSPARENT)
	_expect("WorldFire glow material priority == WORLD_TRANSPARENT", wf._glow_material != null and wf._glow_material.render_priority == RenderOrder.WORLD_TRANSPARENT)
	var full_instances := 0
	for ck_key: Variant in wf._chunk_visuals:
		var mm_full: MultiMesh = (wf._chunk_visuals[ck_key] as Dictionary)["mm"] as MultiMesh
		full_instances += mm_full.visible_instance_count
	var glow_visible_on := 0
	for ck_key: Variant in wf._chunk_glow_visuals:
		var gnode_on: MultiMeshInstance3D = (wf._chunk_glow_visuals[ck_key] as Dictionary)["node"] as MultiMeshInstance3D
		if is_instance_valid(gnode_on) and gnode_on.visible:
			glow_visible_on += 1
	_expect("WorldFire glow chunks visible when enabled", glow_visible_on == 2, str(glow_visible_on))

	wf.apply_fire_settings(false, false, false)
	var reduced_instances := 0
	for ck_key: Variant in wf._chunk_visuals:
		var mm_red: MultiMesh = (wf._chunk_visuals[ck_key] as Dictionary)["mm"] as MultiMesh
		reduced_instances += mm_red.visible_instance_count
	var glow_visible_off := 0
	for ck_key: Variant in wf._chunk_glow_visuals:
		var gnode_off: MultiMeshInstance3D = (wf._chunk_glow_visuals[ck_key] as Dictionary)["node"] as MultiMeshInstance3D
		if is_instance_valid(gnode_off) and gnode_off.visible:
			glow_visible_off += 1
	var lights_visible_off := 0
	for l in wf._lights:
		if is_instance_valid(l) and l.visible:
			lights_visible_off += 1
	_expect("WorldFire disabling embers reduces instance count", reduced_instances < full_instances, "%d vs %d" % [reduced_instances, full_instances])
	_expect("WorldFire disabling glow hides glow nodes", glow_visible_off == 0, str(glow_visible_off))
	_expect("WorldFire disabling lights hides cluster lights", lights_visible_off == 0, str(lights_visible_off))

	wf.apply_fire_settings(true, true, true)
	var restored_instances := 0
	for ck_key: Variant in wf._chunk_visuals:
		var mm_res: MultiMesh = (wf._chunk_visuals[ck_key] as Dictionary)["mm"] as MultiMesh
		restored_instances += mm_res.visible_instance_count
	_expect("WorldFire re-enabling settings restores embers", restored_instances > reduced_instances and restored_instances >= full_instances, "%d vs %d/%d" % [restored_instances, reduced_instances, full_instances])

	# 6. WaterWorld & HazardWorld priorities
	var ww := WATER_WORLD.new()
	root.add_child(ww)
	await process_frame
	var w_mat := ww._make_material()
	var e_mat := ww._make_edge_material()
	_expect("WaterWorld surface priority == WORLD_TRANSPARENT", w_mat != null and w_mat.render_priority == RenderOrder.WORLD_TRANSPARENT)
	_expect("WaterWorld edge foam priority == WORLD_TRANSPARENT", e_mat != null and e_mat.render_priority == RenderOrder.WORLD_TRANSPARENT)
	if ww._caustics_material != null:
		_expect("WaterWorld caustics priority == UNDERWATER_CAUSTICS", ww._caustics_material.render_priority == RenderOrder.UNDERWATER_CAUSTICS)

	var hw := HAZARD_WORLD.new()
	root.add_child(hw)
	await process_frame
	var hw_mm := hw._make_multimesh(Color(1, 1, 1, 0.3))
	var hw_mat := (hw_mm.mesh as BoxMesh).material as StandardMaterial3D
	_expect("HazardWorld smoke/gas priority == WORLD_TRANSPARENT", hw_mat != null and hw_mat.render_priority == RenderOrder.WORLD_TRANSPARENT)

	print("checks=%d failures=%d" % [_checks, _failures])
	if _failures == 0:
		print("=== PASS ===")
	quit(1 if _failures > 0 else 0)

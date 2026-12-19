class_name ModelVoxelizer
extends RefCounted

## Runtime 3D mesh (.glb / .gltf or Godot Mesh) -> voxel converter.
##
## Pipeline inspired by outer-shell brick voxelization:
##   1. Load .glb/.gltf at runtime via Godot's built-in GLTFDocument.
##   2. Extract world-space triangles, normals, UVs, vertex colors, and albedo textures.
##   3. Outer-shell voxelize via exact triangle-AABB SAT intersection (with optional
##      3D flood-fill solid interior).
##   4. Classify each voxel's block shape (block, stairs, upside-down stairs, slab,
##      panel) from the accumulated surface normal angle to the horizon.
##   5. Match each voxel's sampled surface color via CIE76 (CIELAB Delta-E) against
##      either ColorPaletteDB (on a `_colorbase` material) or the full block library.

const CIE76 := preload("res://scripts/model_importer/color_cie76.gd")
const COLOR_PALETTE := preload("res://scripts/color_palette_db.gd")

const COLOR_MODE_PALETTE := "colorbase_palette"
const COLOR_MODE_LIBRARY := "block_library"

const DEFAULT_BASE_MATERIAL := "concrete_flat_colorbase"
const MAX_RESOLUTION: int = 64
const MIN_RESOLUTION: int = 4

# Orthogonal GridMap orientation indices matching Basis.IDENTITY rotated around +Y.
# Matches Godot MeshLibrary / GridMap orthogonal basis table:
#   rot 0 (0 deg):   +Z -> (0,0,1)
#   rot 1 (90 CCW):  +Z -> (1,0,0)
#   rot 2 (180 deg): +Z -> (0,0,-1)
#   rot 3 (270 CCW): +Z -> (-1,0,0)
static var _y_orientations_cached: bool = false
static var _cardinal_back_to_ori: Dictionary = {}


static func _ensure_orientation_table() -> void:
	if _y_orientations_cached:
		return
	_y_orientations_cached = true
	var probe := GridMap.new()
	var dirs: Array[Vector3i] = [
		Vector3i(0, 0, 1),
		Vector3i(0, 0, -1),
		Vector3i(1, 0, 0),
		Vector3i(-1, 0, 0),
	]
	for d: Vector3i in dirs:
		var best_ori := 0
		var best_dot := -2.0
		var target := Vector3(d).normalized()
		for ori in 24:
			var b: Basis = probe.get_basis_with_orthogonal_index(ori)
			# Keep upright (y axis pointing +Y).
			if b.y.dot(Vector3.UP) < 0.9:
				continue
			# Mesh stairs have their tall back at -Z, so sloped front faces +Z.
			var dot := b.z.dot(target)
			if dot > best_dot:
				best_dot = dot
				best_ori = ori
		_cardinal_back_to_ori[d] = best_ori
	probe.free()


static func orientation_for_front_dir(front_dir: Vector3i) -> int:
	_ensure_orientation_table()
	return int(_cardinal_back_to_ori.get(front_dir, 0))


## Rotates a cardinal Y-only orientation by `steps` * 90 degrees CCW around +Y.
static func rotate_orientation_y(orientation: int, steps: int) -> int:
	var s := ((steps % 4) + 4) % 4
	if s == 0:
		return orientation
	var probe := GridMap.new()
	var b: Basis = probe.get_basis_with_orthogonal_index(orientation)
	var rot := Basis(Vector3.UP, float(s) * PI * 0.5)
	var target := rot * b
	var best_ori := orientation
	var best_score := -INF
	for ori in 24:
		var cand: Basis = probe.get_basis_with_orthogonal_index(ori)
		var score := cand.x.dot(target.x) + cand.y.dot(target.y) + cand.z.dot(target.z)
		if score > best_score:
			best_score = score
			best_ori = ori
	probe.free()
	return best_ori


## Loads a .glb or .gltf file at runtime and returns:
## { "ok": bool, "error": String, "triangles": Array[Dictionary], "aabb": AABB }
static func load_gltf_triangles(file_path: String) -> Dictionary:
	if file_path.is_empty():
		return {"ok": false, "error": "No file path provided."}
	var global_path := (
		ProjectSettings.globalize_path(file_path)
		if file_path.begins_with("res://") or file_path.begins_with("user://")
		else file_path
	)
	if not FileAccess.file_exists(global_path):
		return {"ok": false, "error": "File not found: " + file_path}

	var ext := global_path.get_extension().to_lower()
	if ext != "glb" and ext != "gltf":
		return {"ok": false, "error": "Unsupported format '.%s'. Use .glb or .gltf." % ext}

	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	var err := doc.append_from_file(global_path, state)
	if err != OK:
		return {"ok": false, "error": "GLTF load failed (error %d)." % err}

	var scene_root := doc.generate_scene(state)
	if scene_root == null:
		return {"ok": false, "error": "GLTF scene generation returned null."}

	var triangles: Array[Dictionary] = []
	var tex_image_cache: Dictionary = {}
	_collect_node_triangles(scene_root, Transform3D.IDENTITY, triangles, tex_image_cache)
	scene_root.free()

	if triangles.is_empty():
		return {"ok": false, "error": "No mesh triangles found in GLTF file."}

	var aabb := _compute_triangles_aabb(triangles)
	return {
		"ok": true,
		"error": "",
		"triangles": triangles,
		"aabb": aabb,
	}


## Extracts triangles directly from an in-memory Godot Mesh (useful for tests/tools).
static func extract_mesh_triangles(
	mesh: Mesh,
	xform: Transform3D = Transform3D.IDENTITY,
	material_override: Material = null
) -> Dictionary:
	var triangles: Array[Dictionary] = []
	var tex_image_cache: Dictionary = {}
	_extract_mesh_into(mesh, xform, material_override, [], triangles, tex_image_cache)
	if triangles.is_empty():
		return {"ok": false, "error": "Mesh has no triangles."}
	return {
		"ok": true,
		"error": "",
		"triangles": triangles,
		"aabb": _compute_triangles_aabb(triangles),
	}


static func _collect_node_triangles(
	node: Node,
	parent_xform: Transform3D,
	out_triangles: Array[Dictionary],
	tex_image_cache: Dictionary
) -> void:
	var xform := parent_xform
	if node is Node3D:
		xform = parent_xform * (node as Node3D).transform

	if node is MeshInstance3D:
		var mi := node as MeshInstance3D
		if mi.mesh != null:
			var overrides: Array[Material] = []
			overrides.resize(mi.mesh.get_surface_count())
			for s in mi.mesh.get_surface_count():
				overrides[s] = mi.get_surface_override_material(s)
			_extract_mesh_into(
				mi.mesh,
				xform,
				mi.material_override,
				overrides,
				out_triangles,
				tex_image_cache
			)

	for child: Node in node.get_children():
		_collect_node_triangles(child, xform, out_triangles, tex_image_cache)


static func _extract_mesh_into(
	mesh: Mesh,
	xform: Transform3D,
	mat_override: Material,
	surface_overrides: Array[Material],
	out_triangles: Array[Dictionary],
	tex_image_cache: Dictionary
) -> void:
	if mesh == null:
		return
	var normal_basis := xform.basis.inverse().transposed()
	for s_idx in mesh.get_surface_count():
		var arrays := mesh.surface_get_arrays(s_idx)
		if arrays.is_empty():
			continue
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		if verts.is_empty():
			continue
		var uvs: PackedVector2Array = (
			arrays[Mesh.ARRAY_TEX_UV]
			if arrays.size() > Mesh.ARRAY_TEX_UV and arrays[Mesh.ARRAY_TEX_UV] != null
			else PackedVector2Array()
		)
		var vcols: PackedColorArray = (
			arrays[Mesh.ARRAY_COLOR]
			if arrays.size() > Mesh.ARRAY_COLOR and arrays[Mesh.ARRAY_COLOR] != null
			else PackedColorArray()
		)
		var indices: PackedInt32Array = (
			arrays[Mesh.ARRAY_INDEX]
			if arrays.size() > Mesh.ARRAY_INDEX and arrays[Mesh.ARRAY_INDEX] != null
			else PackedInt32Array()
		)

		var mat: Material = mat_override
		if mat == null and s_idx < surface_overrides.size():
			mat = surface_overrides[s_idx]
		if mat == null:
			mat = mesh.surface_get_material(s_idx)

		var base_color := Color.WHITE
		var albedo_img: Image = null
		if mat is BaseMaterial3D:
			var bmat := mat as BaseMaterial3D
			base_color = bmat.albedo_color
			if bmat.albedo_texture != null:
				albedo_img = _get_decoded_image(bmat.albedo_texture, tex_image_cache)

		var has_uv := uvs.size() == verts.size()
		var has_vcol := vcols.size() == verts.size()

		var tri_count := indices.size() / 3 if not indices.is_empty() else verts.size() / 3
		for t in tri_count:
			var i0 := indices[t * 3] if not indices.is_empty() else t * 3
			var i1 := indices[t * 3 + 1] if not indices.is_empty() else t * 3 + 1
			var i2 := indices[t * 3 + 2] if not indices.is_empty() else t * 3 + 2
			if i0 >= verts.size() or i1 >= verts.size() or i2 >= verts.size():
				continue
			var v0 := xform * verts[i0]
			var v1 := xform * verts[i1]
			var v2 := xform * verts[i2]
			var e1 := v1 - v0
			var e2 := v2 - v0
			var cross := e1.cross(e2)
			var area2 := cross.length()
			if area2 < 1e-8:
				continue
			var face_n := cross / area2
			# Keep outward orientation consistent if xform had negative determinant.
			if xform.basis.determinant() < 0.0:
				face_n = -face_n
			var _nb := normal_basis # kept for future per-vertex normal blending
			out_triangles.append({
				"v0": v0,
				"v1": v1,
				"v2": v2,
				"normal": face_n,
				"uv0": uvs[i0] if has_uv else Vector2.ZERO,
				"uv1": uvs[i1] if has_uv else Vector2.ZERO,
				"uv2": uvs[i2] if has_uv else Vector2.ZERO,
				"has_uv": has_uv,
				"c0": vcols[i0] if has_vcol else Color.WHITE,
				"c1": vcols[i1] if has_vcol else Color.WHITE,
				"c2": vcols[i2] if has_vcol else Color.WHITE,
				"base_color": base_color,
				"image": albedo_img,
			})


static func _get_decoded_image(tex: Texture2D, cache: Dictionary) -> Image:
	var key := tex.get_instance_id()
	if cache.has(key):
		return cache[key] as Image
	var img := tex.get_image()
	if img == null or img.is_empty():
		cache[key] = null
		return null
	img = img.duplicate()
	if img.is_compressed():
		if img.decompress() != OK:
			cache[key] = null
			return null
	img.convert(Image.FORMAT_RGBA8)
	cache[key] = img
	return img


static func _compute_triangles_aabb(triangles: Array[Dictionary]) -> AABB:
	if triangles.is_empty():
		return AABB()
	var mn: Vector3 = triangles[0]["v0"]
	var mx: Vector3 = mn
	for tri: Dictionary in triangles:
		for k: String in ["v0", "v1", "v2"]:
			var v: Vector3 = tri[k]
			mn = Vector3(minf(mn.x, v.x), minf(mn.y, v.y), minf(mn.z, v.z))
			mx = Vector3(maxf(mx.x, v.x), maxf(mx.y, v.y), maxf(mx.z, v.z))
	return AABB(mn, mx - mn)


## Voxelizes `triangles` into a blueprint dictionary ready for preview, saving,
## or stamping into NavGridMap / SubLevel.
##
## `options` keys:
##   - target_size: int (longest axis in blocks, 4..64, default 16)
##   - shell_only: bool (default true; false fills enclosed interior)
##   - use_slopes: bool (default true; normal-based stairs & slabs)
##   - use_panels: bool (default false; thin panels for very flat caps)
##   - color_mode: String ("colorbase_palette" or "block_library")
##   - base_material: String (e.g. "concrete_flat_colorbase")
static func voxelize_triangles(
	triangles: Array[Dictionary],
	mesh_library: MeshLibrary,
	options: Dictionary = {}
) -> Dictionary:
	if triangles.is_empty() or mesh_library == null:
		return {"ok": false, "error": "Empty mesh or missing MeshLibrary."}

	var target_size := clampi(int(options.get("target_size", 16)), MIN_RESOLUTION, MAX_RESOLUTION)
	var shell_only := bool(options.get("shell_only", true))
	var use_slopes := bool(options.get("use_slopes", true))
	var use_panels := bool(options.get("use_panels", false))
	var color_mode := String(options.get("color_mode", COLOR_MODE_PALETTE))
	var base_material := String(options.get("base_material", DEFAULT_BASE_MATERIAL))

	var aabb := _compute_triangles_aabb(triangles)
	var max_dim := maxf(aabb.size.x, maxf(aabb.size.y, aabb.size.z))
	if max_dim < 1e-6:
		return {"ok": false, "error": "Degenerate mesh bounds."}

	var scale := float(target_size) / max_dim
	var dims := Vector3i(
		maxi(1, ceili(aabb.size.x * scale)),
		maxi(1, ceili(aabb.size.y * scale)),
		maxi(1, ceili(aabb.size.z * scale))
	)
	var origin := aabb.position

	# Accumulator per occupied shell voxel: Vector3i -> Dictionary
	var voxel_acc: Dictionary = {}

	for tri: Dictionary in triangles:
		var v0: Vector3 = (tri["v0"] - origin) * scale
		var v1: Vector3 = (tri["v1"] - origin) * scale
		var v2: Vector3 = (tri["v2"] - origin) * scale

		var tmin := Vector3(
			minf(v0.x, minf(v1.x, v2.x)),
			minf(v0.y, minf(v1.y, v2.y)),
			minf(v0.z, minf(v1.z, v2.z))
		)
		var tmax := Vector3(
			maxf(v0.x, maxf(v1.x, v2.x)),
			maxf(v0.y, maxf(v1.y, v2.y)),
			maxf(v0.z, maxf(v1.z, v2.z))
		)

		var x0 := clampi(floori(tmin.x), 0, dims.x - 1)
		var y0 := clampi(floori(tmin.y), 0, dims.y - 1)
		var z0 := clampi(floori(tmin.z), 0, dims.z - 1)
		var x1 := clampi(floori(tmax.x), 0, dims.x - 1)
		var y1 := clampi(floori(tmax.y), 0, dims.y - 1)
		var z1 := clampi(floori(tmax.z), 0, dims.z - 1)

		var face_n: Vector3 = tri["normal"]

		for x in range(x0, x1 + 1):
			for y in range(y0, y1 + 1):
				for z in range(z0, z1 + 1):
					var box_center := Vector3(float(x) + 0.5, float(y) + 0.5, float(z) + 0.5)
					if not _tri_intersects_unit_box(v0 - box_center, v1 - box_center, v2 - box_center):
						continue
					var cell := Vector3i(x, y, z)
					var sample := _sample_triangle_at_point(tri, v0, v1, v2, box_center)
					var col: Color = sample["color"]
					var closest: Vector3 = sample["point"]
					var local_y := clampf(closest.y - float(y), 0.0, 1.0)

					var entry: Variant = voxel_acc.get(cell, null)
					if entry == null:
						voxel_acc[cell] = {
							"normal_sum": face_n,
							"r": col.r,
							"g": col.g,
							"b": col.b,
							"count": 1,
							"min_y": local_y,
							"max_y": local_y,
						}
					else:
						var d: Dictionary = entry
						d["normal_sum"] = (d["normal_sum"] as Vector3) + face_n
						d["r"] = float(d["r"]) + col.r
						d["g"] = float(d["g"]) + col.g
						d["b"] = float(d["b"]) + col.b
						d["count"] = int(d["count"]) + 1
						d["min_y"] = minf(float(d["min_y"]), local_y)
						d["max_y"] = maxf(float(d["max_y"]), local_y)

	if voxel_acc.is_empty():
		return {"ok": false, "error": "Voxelization produced 0 cells."}

	# Optional solid fill: 3D BFS flood-fill from 1-cell padded exterior.
	var interior_cells: Array[Vector3i] = []
	if not shell_only:
		interior_cells = _find_interior_cells(voxel_acc, dims)

	# Build item lookup & CIE76 color match tables.
	var item_index := _build_library_lookup(mesh_library)
	var palette_labs: Array[Vector3] = []
	var lib_entries: Array[Dictionary] = []
	var lib_labs: Array[Vector3] = []

	if color_mode == COLOR_MODE_LIBRARY:
		lib_entries = _build_library_color_table(mesh_library)
		var lib_colors: Array[Color] = []
		for e: Dictionary in lib_entries:
			lib_colors.append(e["color"] as Color)
		lib_labs = CIE76.precompute_lab_palette(lib_colors)
	else:
		palette_labs = CIE76.precompute_lab_palette(COLOR_PALETTE.colors())

	# Resolve each voxel into (item_name, orientation, color_index).
	var palette_item_names: Array[String] = []
	var name_to_pidx: Dictionary = {}
	var cells_out: Array = []

	for cell_var: Variant in voxel_acc:
		var cell: Vector3i = cell_var
		var acc: Dictionary = voxel_acc[cell]
		var cnt := float(maxi(1, int(acc["count"])))
		var avg_color := Color(float(acc["r"]) / cnt, float(acc["g"]) / cnt, float(acc["b"]) / cnt, 1.0)
		var n_sum: Vector3 = acc["normal_sum"]
		var n := n_sum.normalized() if n_sum.length_squared() > 1e-6 else Vector3.UP

		var resolved_mat := base_material
		var color_idx := -1
		if color_mode == COLOR_MODE_LIBRARY and not lib_entries.is_empty():
			var best := CIE76.find_nearest_palette_index(avg_color, lib_labs)
			if best >= 0:
				resolved_mat = String(lib_entries[best]["material"])
		else:
			color_idx = CIE76.find_nearest_palette_index(avg_color, palette_labs)

		var shape_res := _classify_voxel_shape(
			n,
			float(acc["min_y"]),
			float(acc["max_y"]),
			use_slopes,
			use_panels
		)
		var item_name := _resolve_variant_item_name(
			item_index,
			resolved_mat,
			String(shape_res["shape"])
		)
		if item_name.is_empty():
			continue

		var pidx := _intern_name(item_name, palette_item_names, name_to_pidx)
		cells_out.append([cell.x, cell.y, cell.z, pidx, int(shape_res["orientation"]), color_idx])

	if not interior_cells.is_empty():
		var fill_mat := base_material
		var fill_color_idx := -1
		if color_mode == COLOR_MODE_LIBRARY and not lib_entries.is_empty():
			fill_mat = String(lib_entries[0]["material"])
		else:
			fill_color_idx = CIE76.find_nearest_palette_index(Color(0.5, 0.5, 0.5, 1.0), palette_labs)
		var fill_item := _resolve_variant_item_name(item_index, fill_mat, "block")
		if not fill_item.is_empty():
			var fill_pidx := _intern_name(fill_item, palette_item_names, name_to_pidx)
			for ic: Vector3i in interior_cells:
				cells_out.append([ic.x, ic.y, ic.z, fill_pidx, 0, fill_color_idx])

	return {
		"ok": true,
		"error": "",
		"size": [dims.x, dims.y, dims.z],
		"palette_items": palette_item_names,
		"cells": cells_out,
		"settings": {
			"target_size": target_size,
			"shell_only": shell_only,
			"use_slopes": use_slopes,
			"use_panels": use_panels,
			"color_mode": color_mode,
			"base_material": base_material,
		},
	}


## Classifies a voxel's block shape and orientation from its surface normal.
static func _classify_voxel_shape(
	normal: Vector3,
	local_min_y: float,
	local_max_y: float,
	use_slopes: bool,
	use_panels: bool
) -> Dictionary:
	if not use_slopes:
		return {"shape": "block", "orientation": 0}

	var abs_ny := absf(normal.y)
	var horiz := Vector2(normal.x, normal.z)
	var horiz_len := horiz.length()

	# Diagonal slope (~22..58 deg to horizon) -> stairs or upside-down stairs.
	if abs_ny >= 0.38 and abs_ny <= 0.85 and horiz_len > 0.25:
		var front_dir: Vector3i
		if absf(normal.x) >= absf(normal.z):
			front_dir = Vector3i(1 if normal.x >= 0.0 else -1, 0, 0)
		else:
			front_dir = Vector3i(0, 0, 1 if normal.z >= 0.0 else -1)
		var ori := orientation_for_front_dir(front_dir)
		return {
			"shape": "stairs" if normal.y >= 0.0 else "stairs_upsidedown",
			"orientation": ori,
		}

	# Nearly flat horizontal cap -> slab or optional thin panel.
	if abs_ny > 0.85:
		if local_max_y <= 0.55:
			if use_panels and local_max_y <= 0.25:
				return {"shape": "panel_bottom", "orientation": 0}
			return {"shape": "slab_bottom", "orientation": 0}
		if local_min_y >= 0.45:
			if use_panels and local_min_y >= 0.75:
				return {"shape": "panel_top", "orientation": 0}
			return {"shape": "slab_top", "orientation": 0}

	return {"shape": "block", "orientation": 0}


static func _intern_name(name: String, arr: Array[String], map: Dictionary) -> int:
	if map.has(name):
		return int(map[name])
	var idx := arr.size()
	arr.append(name)
	map[name] = idx
	return idx


## Builds a fast lookup of available block item names in `mesh_library`.
static func _build_library_lookup(mesh_library: MeshLibrary) -> Dictionary:
	var lookup: Dictionary = {}
	for id: int in mesh_library.get_item_list():
		var nm := String(mesh_library.get_item_name(id))
		lookup[nm] = id
	return lookup


## Resolves `material` + `shape` to an existing MeshLibrary item name, falling
## back to the full block if a specific variant isn't present.
static func _resolve_variant_item_name(
	item_lookup: Dictionary,
	material: String,
	shape: String
) -> String:
	var candidates: Array[String] = []
	match shape:
		"stairs":
			candidates = [
				"Auto_Stairs_" + material,
				"Auto_Connect_Stairs_" + material,
				"Custom_Stairs_" + material,
			]
		"stairs_upsidedown":
			candidates = [
				"Auto_Stairs_UpsideDown_" + material,
				"Auto_Connect_Stairs_UpsideDown_" + material,
				"Custom_Stairs_UpsideDown_" + material,
			]
		"slab_bottom":
			candidates = [
				"Auto_Slab_Bottom_" + material,
				"Auto_Connect_Slab_Bottom_" + material,
				"Custom_Slab_Bottom_" + material,
			]
		"slab_top":
			candidates = [
				"Auto_Slab_Top_" + material,
				"Auto_Connect_Slab_Top_" + material,
				"Custom_Slab_Top_" + material,
			]
		"panel_bottom":
			candidates = [
				"Auto_Panel_Bottom_" + material,
				"Auto_Connect_Panel_Bottom_" + material,
				"Custom_Panel_Bottom_" + material,
			]
		"panel_top":
			candidates = [
				"Auto_Panel_Top_" + material,
				"Auto_Connect_Panel_Top_" + material,
				"Custom_Panel_Top_" + material,
			]
	# Always fall back to the full block for this material, then any concrete block.
	candidates.append("Auto_" + material)
	candidates.append("Auto_Connect_" + material)
	candidates.append("Custom_" + material)
	candidates.append("Auto_" + DEFAULT_BASE_MATERIAL)
	for cand: String in candidates:
		if item_lookup.has(cand):
			return cand
	for k: Variant in item_lookup:
		return String(k)
	return ""


## Returns a list of available `_colorbase` base material names in `mesh_library`.
static func list_colorbase_materials(mesh_library: MeshLibrary) -> Array[String]:
	var out: Array[String] = []
	if mesh_library == null:
		return out
	for id: int in mesh_library.get_item_list():
		var nm := String(mesh_library.get_item_name(id))
		if not nm.begins_with("Auto_"):
			continue
		var rest := nm.substr(5)
		var lower := rest.to_lower()
		if (
			lower.begins_with("slab_")
			or lower.begins_with("stairs_")
			or lower.begins_with("panel_")
			or lower.begins_with("connect_")
			or lower.begins_with("water_")
		):
			continue
		if lower.ends_with("_colorbase") and not out.has(rest):
			out.append(rest)
	out.sort()
	return out


## Builds [{material, color}] for full non-colorbase Auto_* blocks in `mesh_library`.
static func _build_library_color_table(mesh_library: MeshLibrary) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for id: int in mesh_library.get_item_list():
		var nm := String(mesh_library.get_item_name(id))
		if not nm.begins_with("Auto_"):
			continue
		var rest := nm.substr(5)
		var lower := rest.to_lower()
		if (
			lower.begins_with("slab_")
			or lower.begins_with("stairs_")
			or lower.begins_with("panel_")
			or lower.begins_with("connect_")
			or lower.begins_with("water_")
			or lower.contains("_colorbase")
		):
			continue
		var mesh := mesh_library.get_item_mesh(id)
		if mesh == null or mesh.get_surface_count() == 0:
			continue
		var mat := mesh.surface_get_material(0) as BaseMaterial3D
		if mat == null:
			continue
		var avg := mat.albedo_color
		if mat.albedo_texture != null:
			var img := mat.albedo_texture.get_image()
			if img != null and not img.is_empty():
				img = img.duplicate()
				if not img.is_compressed() or img.decompress() == OK:
					img.convert(Image.FORMAT_RGBA8)
					avg = _average_image_color(img) * mat.albedo_color
		out.append({"material": rest, "color": avg})
	return out


static func _average_image_color(img: Image) -> Color:
	var w := img.get_width()
	var h := img.get_height()
	var step := maxi(1, mini(w, h) / 8)
	var r := 0.0
	var g := 0.0
	var b := 0.0
	var count := 0
	var y := 0
	while y < h:
		var x := 0
		while x < w:
			var p := img.get_pixel(x, y)
			if p.a > 0.25:
				r += p.r
				g += p.g
				b += p.b
				count += 1
			x += step
		y += step
	if count == 0:
		return Color.WHITE
	return Color(r / float(count), g / float(count), b / float(count), 1.0)


## 3D exterior flood-fill to find interior cells enclosed by `shell_cells`.
static func _find_interior_cells(shell_cells: Dictionary, dims: Vector3i) -> Array[Vector3i]:
	var sx := dims.x + 2
	var sy := dims.y + 2
	var sz := dims.z + 2
	var total := sx * sy * sz
	var visited := PackedByteArray()
	visited.resize(total)
	visited.fill(0)

	# Mark shell cells as blocked (2).
	for cell_var: Variant in shell_cells:
		var c: Vector3i = cell_var
		var ix := (c.x + 1) + (c.z + 1) * sx + (c.y + 1) * sx * sz
		visited[ix] = 2

	# BFS from (0, 0, 0) in padded space.
	var queue: Array[Vector3i] = [Vector3i(0, 0, 0)]
	visited[0] = 1
	var head := 0
	var offsets: Array[Vector3i] = [
		Vector3i(1, 0, 0), Vector3i(-1, 0, 0),
		Vector3i(0, 1, 0), Vector3i(0, -1, 0),
		Vector3i(0, 0, 1), Vector3i(0, 0, -1),
	]
	while head < queue.size():
		var cur := queue[head]
		head += 1
		for off: Vector3i in offsets:
			var nxt := cur + off
			if nxt.x < 0 or nxt.x >= sx or nxt.y < 0 or nxt.y >= sy or nxt.z < 0 or nxt.z >= sz:
				continue
			var ix := nxt.x + nxt.z * sx + nxt.y * sx * sz
			if visited[ix] == 0:
				visited[ix] = 1
				queue.append(nxt)

	var interior: Array[Vector3i] = []
	for y in dims.y:
		for z in dims.z:
			for x in dims.x:
				var ix := (x + 1) + (z + 1) * sx + (y + 1) * sx * sz
				if visited[ix] == 0:
					interior.append(Vector3i(x, y, z))
	return interior


## Samples the color of `tri` at the closest point on the triangle to `p`.
static func _sample_triangle_at_point(
	tri: Dictionary,
	v0: Vector3,
	v1: Vector3,
	v2: Vector3,
	p: Vector3
) -> Dictionary:
	var bary := _closest_barycentric_on_triangle(p, v0, v1, v2)
	var closest := v0 * bary.x + v1 * bary.y + v2 * bary.z
	var vcol: Color = tri["c0"] * bary.x + tri["c1"] * bary.y + tri["c2"] * bary.z
	var col: Color = (tri["base_color"] as Color) * vcol

	var img: Image = tri["image"]
	if img != null and bool(tri["has_uv"]):
		var uv: Vector2 = tri["uv0"] * bary.x + tri["uv1"] * bary.y + tri["uv2"] * bary.z
		var u := fposmod(uv.x, 1.0)
		var v := fposmod(uv.y, 1.0)
		var px := clampi(int(u * float(img.get_width())), 0, img.get_width() - 1)
		var py := clampi(int(v * float(img.get_height())), 0, img.get_height() - 1)
		col = col * img.get_pixel(px, py)

	return {"color": col, "point": closest}


## Closest point on triangle (a, b, c) to point p, returned as barycentric Vector3(u, v, w).
static func _closest_barycentric_on_triangle(
	p: Vector3,
	a: Vector3,
	b: Vector3,
	c: Vector3
) -> Vector3:
	var ab := b - a
	var ac := c - a
	var ap := p - a
	var d1 := ab.dot(ap)
	var d2 := ac.dot(ap)
	if d1 <= 0.0 and d2 <= 0.0:
		return Vector3(1.0, 0.0, 0.0)

	var bp := p - b
	var d3 := ab.dot(bp)
	var d4 := ac.dot(bp)
	if d3 >= 0.0 and d4 <= d3:
		return Vector3(0.0, 1.0, 0.0)

	var vc := d1 * d4 - d3 * d2
	if vc <= 0.0 and d1 >= 0.0 and d3 <= 0.0:
		var v := d1 / maxf(d1 - d3, 1e-8)
		return Vector3(1.0 - v, v, 0.0)

	var cp := p - c
	var d5 := ab.dot(cp)
	var d6 := ac.dot(cp)
	if d6 >= 0.0 and d5 <= d6:
		return Vector3(0.0, 0.0, 1.0)

	var vb := d5 * d2 - d1 * d6
	if vb <= 0.0 and d2 >= 0.0 and d6 <= 0.0:
		var w := d2 / maxf(d2 - d6, 1e-8)
		return Vector3(1.0 - w, 0.0, w)

	var va := d3 * d6 - d5 * d4
	if va <= 0.0 and (d4 - d3) >= 0.0 and (d5 - d6) >= 0.0:
		var w := (d4 - d3) / maxf((d4 - d3) + (d5 - d6), 1e-8)
		return Vector3(0.0, 1.0 - w, w)

	var denom := 1.0 / maxf(va + vb + vc, 1e-8)
	var v2 := vb * denom
	var w2 := vc * denom
	return Vector3(1.0 - v2 - w2, v2, w2)


## Exact SAT triangle-AABB intersection test for a unit box centered at origin
## (extents 0.5, 0.5, 0.5) and triangle vertices (v0, v1, v2) relative to box center.
static func _tri_intersects_unit_box(v0: Vector3, v1: Vector3, v2: Vector3) -> bool:
	const H: float = 0.5
	# 1. Test AABB axes (X, Y, Z).
	if maxf(v0.x, maxf(v1.x, v2.x)) < -H or minf(v0.x, minf(v1.x, v2.x)) > H:
		return false
	if maxf(v0.y, maxf(v1.y, v2.y)) < -H or minf(v0.y, minf(v1.y, v2.y)) > H:
		return false
	if maxf(v0.z, maxf(v1.z, v2.z)) < -H or minf(v0.z, minf(v1.z, v2.z)) > H:
		return false

	# 2. Test triangle plane normal.
	var e0 := v1 - v0
	var e1 := v2 - v1
	var e2 := v0 - v2
	var n := e0.cross(v2 - v0)
	var r_plane := H * (absf(n.x) + absf(n.y) + absf(n.z))
	if absf(n.dot(v0)) > r_plane:
		return false

	# 3. Test 9 edge x box-axis cross products.
	var edges: Array[Vector3] = [e0, e1, e2]
	for e: Vector3 in edges:
		# Axis = (1,0,0) x e = (0, -e.z, e.y)
		if not _sat_axis_test(Vector3(0.0, -e.z, e.y), v0, v1, v2, H):
			return false
		# Axis = (0,1,0) x e = (e.z, 0, -e.x)
		if not _sat_axis_test(Vector3(e.z, 0.0, -e.x), v0, v1, v2, H):
			return false
		# Axis = (0,0,1) x e = (-e.y, e.x, 0)
		if not _sat_axis_test(Vector3(-e.y, e.x, 0.0), v0, v1, v2, H):
			return false

	return true


static func _sat_axis_test(
	axis: Vector3,
	v0: Vector3,
	v1: Vector3,
	v2: Vector3,
	half_extent: float
) -> bool:
	if axis.length_squared() < 1e-10:
		return true
	var p0 := v0.dot(axis)
	var p1 := v1.dot(axis)
	var p2 := v2.dot(axis)
	var r := half_extent * (absf(axis.x) + absf(axis.y) + absf(axis.z))
	return not (maxf(p0, maxf(p1, p2)) < -r or minf(p0, minf(p1, p2)) > r)

class_name CustomBlockMeshBuilder
extends RefCounted

## Procedural mesh, collision, CBM-part, and preview builder for CustomBlockDef.

const DEF_SCRIPT := preload("res://scripts/custom_blocks/custom_block_def.gd")
const CTM_BUILDER := preload("res://scripts/connected_texture_builder.gd")
const BLOCK_SIZE := Vector3(1.0, 1.0, 1.0)
const SLAB_HEIGHT: float = 0.5
const PANEL_THICKNESS: float = 3.0 / 16.0
const OVERLAY_THICKNESS: float = 0.01
const OVERLAY_OFFSET: float = 0.006
const BAR_THICKNESS: float = 1.0 / 16.0

const FACE_NORMALS := {
	"+x": Vector3(1.0, 0.0, 0.0),
	"-x": Vector3(-1.0, 0.0, 0.0),
	"+y": Vector3(0.0, 1.0, 0.0),
	"-y": Vector3(0.0, -1.0, 0.0),
	"+z": Vector3(0.0, 0.0, 1.0),
	"-z": Vector3(0.0, 0.0, -1.0),
}


static func load_texture(path: String, cache: Dictionary = {}) -> Texture2D:
	if path.is_empty():
		return null
	if cache.has(path):
		return cache[path] as Texture2D

	var tex: Texture2D = null
	if path.begins_with("user://"):
		if FileAccess.file_exists(path):
			var img := Image.load_from_file(path)
			if img != null and not img.is_empty():
				tex = ImageTexture.create_from_image(img)
	elif ResourceLoader.exists(path):
		tex = ResourceLoader.load(path) as Texture2D
	elif FileAccess.file_exists(path):
		var img := Image.load_from_file(path)
		if img != null and not img.is_empty():
			tex = ImageTexture.create_from_image(img)

	if tex != null:
		cache[path] = tex
	return tex


static func load_ctm_tile_texture(
	source_path: String,
	mask: int = 0,
	cache: Dictionary = {}
) -> Texture2D:
	if source_path.is_empty():
		return null
	var key := "ctm_tile:%d:%s" % [mask, source_path]
	if cache.has(key):
		return cache[key] as Texture2D
	var tex: Texture2D = CTM_BUILDER.build_tile_texture(source_path, mask)
	if tex == null:
		tex = load_texture(source_path, cache)
	if tex != null:
		cache[key] = tex
	return tex


static func make_material(
	texture: Texture2D,
	transparent: bool = false,
	tint: Color = Color.WHITE,
	roughness: float = 1.0,
	metallic: float = 0.0,
	metallic_specular: float = 0.5,
	unshaded: bool = false,
	no_cell_tint: bool = false,
	self_lit: bool = false,
	emission_color: Color = Color(1.0, 0.92, 0.78, 1.0)
) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.albedo_texture = texture
	mat.albedo_color = tint
	mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST
	mat.roughness = clampf(roughness, 0.0, 1.0)
	mat.metallic = clampf(metallic, 0.0, 1.0)
	mat.metallic_specular = clampf(metallic_specular, 0.0, 1.0)
	mat.shading_mode = (
		BaseMaterial3D.SHADING_MODE_UNSHADED
		if unshaded
		else BaseMaterial3D.SHADING_MODE_PER_PIXEL
	)
	if self_lit:
		mat.emission_enabled = true
		mat.emission = emission_color
		mat.emission_energy_multiplier = 0.85
		if texture != null:
			mat.emission_texture = texture
			mat.emission_operator = BaseMaterial3D.EMISSION_OP_MULTIPLY
	if no_cell_tint:
		mat.set_meta("no_cell_tint", true)
	if transparent:
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
		mat.alpha_scissor_threshold = 0.5
		mat.cull_mode = BaseMaterial3D.CULL_BACK
	return mat


static func build_boxes_mesh(
	boxes: Array[Dictionary],
	def: RefCounted,
	texture_cache: Dictionary = {}
) -> ArrayMesh:
	var mesh := ArrayMesh.new()
	if boxes.is_empty() or def == null:
		return mesh

	# Group faces by (texture_path, no_cell_tint) so faces sharing a texture
	# and tint eligibility share one surface.
	var groups: Dictionary = {}
	var group_order: Array[String] = []
	var def_is_cb := bool(def.get("is_colorbase"))

	for box: Dictionary in boxes:
		var size: Vector3 = box.get("size", BLOCK_SIZE)
		var offset: Vector3 = box.get("offset", Vector3.ZERO)
		if size.x <= 0.0001 or size.y <= 0.0001 or size.z <= 0.0001:
			continue
		var half := size * 0.5
		var bmin := offset - half
		var bmax := offset + half

		for face_key: String in DEF_SCRIPT.FACE_KEYS:
			var tex_path: String = String(def.call("get_face_texture", face_key))
			var rot: int = int(def.call("get_face_rot", face_key))
			var no_tint: bool = def_is_cb and not bool(def.call("is_face_tinted", face_key))
			var gkey: String = tex_path + ("|nt" if no_tint else "|t")
			if not groups.has(gkey):
				groups[gkey] = {
					"tex_path": tex_path,
					"no_tint": no_tint,
					"vertices": PackedVector3Array(),
					"normals": PackedVector3Array(),
					"uvs": PackedVector2Array(),
					"indices": PackedInt32Array(),
				}
				group_order.append(gkey)
			_append_box_face(
				groups[gkey],
				face_key,
				bmin,
				bmax,
				rot
			)

	var mat_roughness := float(def.get("roughness"))
	var mat_metallic := float(def.get("metallic"))
	var mat_specular := float(def.get("metallic_specular"))
	var mat_unshaded := bool(def.get("unshaded"))
	var mat_self_lit := bool(def.get("self_lit"))
	var mat_light_col_v: Variant = def.get("light_color")
	var mat_light_col: Color = mat_light_col_v as Color if mat_light_col_v is Color else Color(1.0, 0.92, 0.78, 1.0)
	var ctm_on := bool(def.get("ctm_enabled"))
	var ctm_src := String(def.call("effective_ctm_source")) if ctm_on else ""

	for gkey: String in group_order:
		var g: Dictionary = groups[gkey]
		var verts: PackedVector3Array = g["vertices"]
		if verts.is_empty():
			continue
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = verts
		arrays[Mesh.ARRAY_NORMAL] = g["normals"]
		arrays[Mesh.ARRAY_TEX_UV] = g["uvs"]
		arrays[Mesh.ARRAY_INDEX] = g["indices"]

		var surf_idx := mesh.get_surface_count()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		var g_tex_path := String(g["tex_path"])
		var use_ctm_tile := ctm_on and not ctm_src.is_empty() and g_tex_path == ctm_src
		var tex := (
			load_ctm_tile_texture(ctm_src, 0, texture_cache)
			if use_ctm_tile
			else load_texture(g_tex_path, texture_cache)
		)
		var mat := make_material(
			tex,
			bool(def.get("transparent")),
			Color.WHITE,
			mat_roughness,
			mat_metallic,
			mat_specular,
			mat_unshaded,
			bool(g["no_tint"]),
			mat_self_lit,
			mat_light_col
		)
		if use_ctm_tile and tex != null:
			var tile_img := tex.get_image()
			if tile_img != null:
				match CTM_BUILDER._atlas_alpha_mode(tile_img):
					CTM_BUILDER.ALPHA_CUTOUT:
						mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
						mat.alpha_scissor_threshold = 0.5
						mat.cull_mode = BaseMaterial3D.CULL_BACK
					CTM_BUILDER.ALPHA_FRAMED_BLEND:
						mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_DEPTH_PRE_PASS
						mat.cull_mode = BaseMaterial3D.CULL_BACK
					CTM_BUILDER.ALPHA_BLEND:
						mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
						mat.cull_mode = BaseMaterial3D.CULL_BACK
		mesh.surface_set_material(surf_idx, mat)

	return mesh


static func _append_box_face(
	surface: Dictionary,
	face_key: String,
	bmin: Vector3,
	bmax: Vector3,
	rot_deg: int
) -> void:
	var normal: Vector3 = FACE_NORMALS[face_key]
	var corners: Array[Vector3] = []

	# Ordered so (c1 - c0) x (c2 - c0) points opposite `normal` (Godot CW front face).
	match face_key:
		"+x":
			corners = [
				Vector3(bmax.x, bmax.y, bmax.z),
				Vector3(bmax.x, bmax.y, bmin.z),
				Vector3(bmax.x, bmin.y, bmin.z),
				Vector3(bmax.x, bmin.y, bmax.z),
			]
		"-x":
			corners = [
				Vector3(bmin.x, bmax.y, bmin.z),
				Vector3(bmin.x, bmax.y, bmax.z),
				Vector3(bmin.x, bmin.y, bmax.z),
				Vector3(bmin.x, bmin.y, bmin.z),
			]
		"+y":
			corners = [
				Vector3(bmin.x, bmax.y, bmin.z),
				Vector3(bmax.x, bmax.y, bmin.z),
				Vector3(bmax.x, bmax.y, bmax.z),
				Vector3(bmin.x, bmax.y, bmax.z),
			]
		"-y":
			corners = [
				Vector3(bmin.x, bmin.y, bmax.z),
				Vector3(bmax.x, bmin.y, bmax.z),
				Vector3(bmax.x, bmin.y, bmin.z),
				Vector3(bmin.x, bmin.y, bmin.z),
			]
		"+z":
			corners = [
				Vector3(bmin.x, bmax.y, bmax.z),
				Vector3(bmax.x, bmax.y, bmax.z),
				Vector3(bmax.x, bmin.y, bmax.z),
				Vector3(bmin.x, bmin.y, bmax.z),
			]
		"-z":
			corners = [
				Vector3(bmax.x, bmax.y, bmin.z),
				Vector3(bmin.x, bmax.y, bmin.z),
				Vector3(bmin.x, bmin.y, bmin.z),
				Vector3(bmax.x, bmin.y, bmin.z),
			]
		_:
			return

	var verts: PackedVector3Array = surface["vertices"]
	var norms: PackedVector3Array = surface["normals"]
	var uvs: PackedVector2Array = surface["uvs"]
	var indices: PackedInt32Array = surface["indices"]
	var base_idx := verts.size()

	for c: Vector3 in corners:
		verts.append(c)
		norms.append(normal)
		uvs.append(_face_uv(c, normal, rot_deg))

	indices.append_array(PackedInt32Array([
		base_idx, base_idx + 1, base_idx + 2,
		base_idx, base_idx + 2, base_idx + 3,
	]))


static func _face_uv(point: Vector3, normal: Vector3, rot_deg: int) -> Vector2:
	var half := BLOCK_SIZE * 0.5
	var u: float = 0.0
	var v: float = 0.0

	if absf(normal.x) > 0.5:
		u = (point.z + half.z) / BLOCK_SIZE.z
		v = (half.y - point.y) / BLOCK_SIZE.y
		if normal.x < 0.0:
			u = 1.0 - u
	elif absf(normal.z) > 0.5:
		u = (point.x + half.x) / BLOCK_SIZE.x
		v = (half.y - point.y) / BLOCK_SIZE.y
		if normal.z < 0.0:
			u = 1.0 - u
	else:
		u = (point.x + half.x) / BLOCK_SIZE.x
		v = (point.z + half.z) / BLOCK_SIZE.z
		if normal.y < 0.0:
			v = 1.0 - v

	u = clampf(u, 0.0, 1.0)
	v = clampf(v, 0.0, 1.0)

	match rot_deg:
		90:
			return Vector2(1.0 - v, u)
		180:
			return Vector2(1.0 - u, 1.0 - v)
		270:
			return Vector2(v, 1.0 - u)
		_:
			return Vector2(u, v)


static func variant_boxes(shape: String, sub_variant: String = "default") -> Array[Dictionary]:
	match shape:
		"block":
			return [{"size": BLOCK_SIZE, "offset": Vector3.ZERO}]
		"slab":
			match sub_variant:
				"top":
					return [{"size": Vector3(1.0, SLAB_HEIGHT, 1.0), "offset": Vector3(0.0, SLAB_HEIGHT * 0.5, 0.0)}]
				"bottom":
					return [{"size": Vector3(1.0, SLAB_HEIGHT, 1.0), "offset": Vector3(0.0, -SLAB_HEIGHT * 0.5, 0.0)}]
				"side":
					return [{"size": Vector3(0.5, 1.0, 1.0), "offset": Vector3(0.25, 0.0, 0.0)}]
		"panel":
			var p_off := (1.0 - PANEL_THICKNESS) * 0.5
			match sub_variant:
				"top":
					return [{"size": Vector3(1.0, PANEL_THICKNESS, 1.0), "offset": Vector3(0.0, p_off, 0.0)}]
				"bottom":
					return [{"size": Vector3(1.0, PANEL_THICKNESS, 1.0), "offset": Vector3(0.0, -p_off, 0.0)}]
				"side":
					return [{"size": Vector3(PANEL_THICKNESS, 1.0, 1.0), "offset": Vector3(p_off, 0.0, 0.0)}]
		"overlay":
			var o_off := (1.0 - OVERLAY_THICKNESS) * 0.5 - OVERLAY_OFFSET
			match sub_variant:
				"top":
					return [{"size": Vector3(1.0, OVERLAY_THICKNESS, 1.0), "offset": Vector3(0.0, o_off, 0.0)}]
				"bottom":
					return [{"size": Vector3(1.0, OVERLAY_THICKNESS, 1.0), "offset": Vector3(0.0, -o_off, 0.0)}]
				"side":
					return [{"size": Vector3(OVERLAY_THICKNESS, 1.0, 1.0), "offset": Vector3(o_off, 0.0, 0.0)}]
		"stairs":
			var step_y := SLAB_HEIGHT * 0.5 if sub_variant == "upsidedown" else -SLAB_HEIGHT * 0.5
			return [
				{"size": Vector3(1.0, 1.0, 0.5), "offset": Vector3(0.0, 0.0, -0.25)},
				{"size": Vector3(1.0, SLAB_HEIGHT, 0.5), "offset": Vector3(0.0, step_y, 0.25)},
			]
		"bar":
			var b_off := (1.0 - BAR_THICKNESS) * 0.5
			match sub_variant:
				"top":
					return [{"size": Vector3(1.0, BAR_THICKNESS, 1.0), "offset": Vector3(0.0, b_off, 0.0)}]
				"bottom":
					return [{"size": Vector3(1.0, BAR_THICKNESS, 1.0), "offset": Vector3(0.0, -b_off, 0.0)}]
				"side":
					return [{"size": Vector3(BAR_THICKNESS, 1.0, 1.0), "offset": Vector3(b_off, 0.0, 0.0)}]
				_:
					return [{"size": Vector3(1.0, 1.0, BAR_THICKNESS), "offset": Vector3.ZERO}]
	return [{"size": BLOCK_SIZE, "offset": Vector3.ZERO}]


static func build_variant_mesh(
	def: RefCounted,
	shape: String,
	sub_variant: String = "default",
	texture_cache: Dictionary = {}
) -> ArrayMesh:
	return build_boxes_mesh(variant_boxes(shape, sub_variant), def, texture_cache)


static func build_variant_shapes(shape: String, sub_variant: String = "default") -> Array:
	var shapes: Array = []
	for box: Dictionary in variant_boxes(shape, sub_variant):
		var col := BoxShape3D.new()
		col.size = box["size"]
		shapes.append(col)
		shapes.append(Transform3D(Basis.IDENTITY, box["offset"]))
	return shapes


static func build_cbm_parts(
	def: RefCounted,
	shape: String,
	cbm_kind: String,
	texture_cache: Dictionary = {}
) -> Dictionary:
	var parts: Dictionary = {}
	match cbm_kind:
		"fence":
			var post_w := 4.0 / 16.0
			var rail_w := 2.0 / 16.0
			var rail_h := 3.0 / 16.0
			var arm_len := 0.5 - post_w * 0.5
			var arm_center := post_w * 0.5 + arm_len * 0.5
			parts["post"] = build_boxes_mesh(
				[{"size": Vector3(post_w, 1.0, post_w), "offset": Vector3.ZERO}],
				def,
				texture_cache
			)
			parts["arm_+x"] = build_boxes_mesh([
				{"size": Vector3(arm_len, rail_h, rail_w), "offset": Vector3(arm_center, 0.25, 0.0)},
				{"size": Vector3(arm_len, rail_h, rail_w), "offset": Vector3(arm_center, -0.125, 0.0)},
			], def, texture_cache)
			parts["arm_-x"] = build_boxes_mesh([
				{"size": Vector3(arm_len, rail_h, rail_w), "offset": Vector3(-arm_center, 0.25, 0.0)},
				{"size": Vector3(arm_len, rail_h, rail_w), "offset": Vector3(-arm_center, -0.125, 0.0)},
			], def, texture_cache)
			parts["arm_+z"] = build_boxes_mesh([
				{"size": Vector3(rail_w, rail_h, arm_len), "offset": Vector3(0.0, 0.25, arm_center)},
				{"size": Vector3(rail_w, rail_h, arm_len), "offset": Vector3(0.0, -0.125, arm_center)},
			], def, texture_cache)
			parts["arm_-z"] = build_boxes_mesh([
				{"size": Vector3(rail_w, rail_h, arm_len), "offset": Vector3(0.0, 0.25, -arm_center)},
				{"size": Vector3(rail_w, rail_h, arm_len), "offset": Vector3(0.0, -0.125, -arm_center)},
			], def, texture_cache)
			parts["arm_no_post_+x"] = build_boxes_mesh([
				{"size": Vector3(0.5, rail_h, rail_w), "offset": Vector3(0.25, 0.25, 0.0)},
				{"size": Vector3(0.5, rail_h, rail_w), "offset": Vector3(0.25, -0.125, 0.0)},
			], def, texture_cache)
			parts["arm_no_post_-x"] = build_boxes_mesh([
				{"size": Vector3(0.5, rail_h, rail_w), "offset": Vector3(-0.25, 0.25, 0.0)},
				{"size": Vector3(0.5, rail_h, rail_w), "offset": Vector3(-0.25, -0.125, 0.0)},
			], def, texture_cache)
			parts["arm_no_post_+z"] = build_boxes_mesh([
				{"size": Vector3(rail_w, rail_h, 0.5), "offset": Vector3(0.0, 0.25, 0.25)},
				{"size": Vector3(rail_w, rail_h, 0.5), "offset": Vector3(0.0, -0.125, 0.25)},
			], def, texture_cache)
			parts["arm_no_post_-z"] = build_boxes_mesh([
				{"size": Vector3(rail_w, rail_h, 0.5), "offset": Vector3(0.0, 0.25, -0.25)},
				{"size": Vector3(rail_w, rail_h, 0.5), "offset": Vector3(0.0, -0.125, -0.25)},
			], def, texture_cache)

		"wall":
			var post_w := 8.0 / 16.0
			var arm_w := 6.0 / 16.0
			var arm_h := 14.0 / 16.0
			var arm_y := -1.0 / 16.0
			parts["post_tall"] = build_boxes_mesh(
				[{"size": Vector3(post_w, 1.0, post_w), "offset": Vector3.ZERO}],
				def,
				texture_cache
			)
			parts["post_low"] = build_boxes_mesh(
				[{"size": Vector3(arm_w, arm_h, arm_w), "offset": Vector3(0.0, arm_y, 0.0)}],
				def,
				texture_cache
			)
			parts["arm_+x"] = build_boxes_mesh(
				[{"size": Vector3(0.5, arm_h, arm_w), "offset": Vector3(0.25, arm_y, 0.0)}],
				def,
				texture_cache
			)
			parts["arm_-x"] = build_boxes_mesh(
				[{"size": Vector3(0.5, arm_h, arm_w), "offset": Vector3(-0.25, arm_y, 0.0)}],
				def,
				texture_cache
			)
			parts["arm_+z"] = build_boxes_mesh(
				[{"size": Vector3(arm_w, arm_h, 0.5), "offset": Vector3(0.0, arm_y, 0.25)}],
				def,
				texture_cache
			)
			parts["arm_-z"] = build_boxes_mesh(
				[{"size": Vector3(arm_w, arm_h, 0.5), "offset": Vector3(0.0, arm_y, -0.25)}],
				def,
				texture_cache
			)

		"bar_connect":
			var half_b := BAR_THICKNESS * 0.5
			var arm_len := 0.5 - half_b
			var arm_center := half_b + arm_len * 0.5
			parts["post"] = build_boxes_mesh(
				[{"size": Vector3(BAR_THICKNESS, 1.0, BAR_THICKNESS), "offset": Vector3.ZERO}],
				def,
				texture_cache
			)
			parts["arm_+x"] = build_boxes_mesh(
				[{"size": Vector3(arm_len, 1.0, BAR_THICKNESS), "offset": Vector3(arm_center, 0.0, 0.0)}],
				def,
				texture_cache
			)
			parts["arm_-x"] = build_boxes_mesh(
				[{"size": Vector3(arm_len, 1.0, BAR_THICKNESS), "offset": Vector3(-arm_center, 0.0, 0.0)}],
				def,
				texture_cache
			)
			parts["arm_+z"] = build_boxes_mesh(
				[{"size": Vector3(BAR_THICKNESS, 1.0, arm_len), "offset": Vector3(0.0, 0.0, arm_center)}],
				def,
				texture_cache
			)
			parts["arm_-z"] = build_boxes_mesh(
				[{"size": Vector3(BAR_THICKNESS, 1.0, arm_len), "offset": Vector3(0.0, 0.0, -arm_center)}],
				def,
				texture_cache
			)

		"stairs_connect":
			parts["straight"] = build_variant_mesh(def, "stairs", "normal", texture_cache)
			parts["outer_right"] = build_boxes_mesh([
				{"size": Vector3(1.0, 0.5, 1.0), "offset": Vector3(0.0, -0.25, 0.0)},
				{"size": Vector3(0.5, 0.5, 0.5), "offset": Vector3(0.25, 0.25, -0.25)},
			], def, texture_cache)
			parts["outer_left"] = build_boxes_mesh([
				{"size": Vector3(1.0, 0.5, 1.0), "offset": Vector3(0.0, -0.25, 0.0)},
				{"size": Vector3(0.5, 0.5, 0.5), "offset": Vector3(-0.25, 0.25, -0.25)},
			], def, texture_cache)
			parts["inner_right"] = build_boxes_mesh([
				{"size": Vector3(1.0, 0.5, 1.0), "offset": Vector3(0.0, -0.25, 0.0)},
				{"size": Vector3(1.0, 0.5, 0.5), "offset": Vector3(0.0, 0.25, -0.25)},
				{"size": Vector3(0.5, 0.5, 0.5), "offset": Vector3(0.25, 0.25, 0.25)},
			], def, texture_cache)
			parts["inner_left"] = build_boxes_mesh([
				{"size": Vector3(1.0, 0.5, 1.0), "offset": Vector3(0.0, -0.25, 0.0)},
				{"size": Vector3(1.0, 0.5, 0.5), "offset": Vector3(0.0, 0.25, -0.25)},
				{"size": Vector3(0.5, 0.5, 0.5), "offset": Vector3(-0.25, 0.25, 0.25)},
			], def, texture_cache)
	return parts


static func build_preview_texture(
	def: RefCounted,
	shape: String = "block",
	texture_cache: Dictionary = {}
) -> Texture2D:
	var ctm_on := bool(def.get("ctm_enabled"))
	var ctm_src := String(def.call("effective_ctm_source")) if ctm_on else ""
	var front_path := String(def.get_face_texture("+z"))
	var front_tex: Texture2D = (
		load_ctm_tile_texture(ctm_src, 0, texture_cache)
		if ctm_on and not ctm_src.is_empty() and front_path == ctm_src
		else load_texture(front_path, texture_cache)
	)
	if front_tex == null:
		var top_path := String(def.get_face_texture("+y"))
		front_tex = (
			load_ctm_tile_texture(ctm_src, 0, texture_cache)
			if ctm_on and not ctm_src.is_empty() and top_path == ctm_src
			else load_texture(top_path, texture_cache)
		)
	if front_tex == null:
		return null

	var img := front_tex.get_image()
	if img == null or img.is_empty():
		return front_tex

	img = img.duplicate()
	if img.is_compressed():
		if img.decompress() != OK:
			return front_tex
	img.convert(Image.FORMAT_RGBA8)
	img.resize(64, 64, Image.INTERPOLATE_NEAREST)

	if shape == "slab":
		for y in range(0, 32):
			for x in range(64):
				img.set_pixel(x, y, Color(0, 0, 0, 0))
	elif shape == "panel":
		for y in range(0, 52):
			for x in range(64):
				img.set_pixel(x, y, Color(0, 0, 0, 0))
	elif shape == "overlay":
		for y in range(0, 59):
			for x in range(64):
				img.set_pixel(x, y, Color(0, 0, 0, 0))
	elif shape == "stairs":
		for y in range(0, 32):
			for x in range(32, 64):
				img.set_pixel(x, y, Color(0, 0, 0, 0))
	elif shape == "bar":
		# Keep the entire front pattern visible in a centered 48x56 frame
		# instead of cropping to a thin 8px side slit.
		var framed := img.duplicate()
		framed.resize(48, 56, Image.INTERPOLATE_NEAREST)
		img.fill(Color(0, 0, 0, 0))
		img.blit_rect(framed, Rect2i(0, 0, 48, 56), Vector2i(8, 4))

	return ImageTexture.create_from_image(img)

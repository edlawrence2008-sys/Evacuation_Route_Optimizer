class_name CustomBlockDef
extends RefCounted

## Data model and JSON serialization for user-authored custom blocks.

const FACE_KEYS: Array[String] = ["+x", "-x", "+y", "-y", "+z", "-z"]
const ALL_VARIANTS: Array[String] = [
	"block",
	"slab",
	"panel",
	"overlay",
	"stairs",
	"bar",
]
const CBM_KINDS: Array[String] = [
	"none",
	"fence",
	"wall",
	"bar_connect",
	"stairs_connect",
]

const DIR_NONE: int = -1
const DIR_CARDINAL: int = 0
const DIR_FACING: int = 1
const DIR_PILLAR: int = 2

const DEFAULT_TEXTURE := "res://textures/autoblocks/concrete_plain.png"

var slug: String = ""
var display_name: String = ""
var material_id: String = "concrete"
var directional_kind: int = DIR_NONE
var transparent: bool = false
var is_colorbase: bool = false
var roughness: float = 1.0
var metallic: float = 0.0
var metallic_specular: float = 0.5
var unshaded: bool = false
var light_level: int = 0
var light_color: Color = Color(1.0, 0.92, 0.78, 1.0)
var self_lit: bool = false
var ctm_enabled: bool = false
var ctm_source_texture: String = ""
var ctm_group: String = ""
var source_layer: String = "builtin"
var faces: Dictionary = {}
var variants: Array[String] = ["block"]
var cbm_kind: String = "none"
var cbm_group: String = ""
var cbm_connect_non_group: bool = false
var cbm_post_spacing: int = 0
var cbm_post_on_above: bool = false
var cbm_post_on_below: bool = false
var cbm_post_on_neighbor: bool = false
var variant_ids: Dictionary = {}


func _init() -> void:
	set_all_faces(DEFAULT_TEXTURE, 0)


static func sanitize_slug(raw: String) -> String:
	var lower := raw.strip_edges().to_lower()
	var out := ""
	var prev_underscore := false
	for i in lower.length():
		var ch := lower.unicode_at(i)
		var is_alnum := (ch >= 97 and ch <= 122) or (ch >= 48 and ch <= 57)
		if is_alnum:
			out += char(ch)
			prev_underscore = false
		elif not prev_underscore and not out.is_empty():
			out += "_"
			prev_underscore = true
	out = out.trim_suffix("_")
	if out.is_empty():
		return "custom_block"
	return out


func get_face_texture(face_key: String) -> String:
	var entry: Variant = faces.get(face_key, null)
	if entry is Dictionary:
		var tex := String((entry as Dictionary).get("texture", DEFAULT_TEXTURE))
		if not tex.is_empty():
			return tex
	return DEFAULT_TEXTURE


func get_face_rot(face_key: String) -> int:
	var entry: Variant = faces.get(face_key, null)
	if entry is Dictionary:
		var rot := int((entry as Dictionary).get("rot", 0))
		return ((rot % 360) + 360) % 360
	return 0


func is_face_tinted(face_key: String) -> bool:
	var entry: Variant = faces.get(face_key, null)
	if entry is Dictionary:
		return bool((entry as Dictionary).get("tint", true))
	return true


func set_face_tinted(face_key: String, tinted: bool) -> void:
	if not FACE_KEYS.has(face_key):
		return
	var entry: Variant = faces.get(face_key, null)
	if entry is Dictionary:
		(entry as Dictionary)["tint"] = tinted
	else:
		faces[face_key] = {
			"texture": DEFAULT_TEXTURE,
			"rot": 0,
			"tint": tinted,
		}


## Bitmask of faces excluded from colorbase tinting (+x=1, -x=2, +y=4, -y=8, +z=16, -z=32).
func no_tint_face_mask() -> int:
	var mask := 0
	for i in FACE_KEYS.size():
		if not is_face_tinted(FACE_KEYS[i]):
			mask |= (1 << i)
	return mask


func set_face(face_key: String, texture_path: String, rot: int = 0) -> void:
	if not FACE_KEYS.has(face_key):
		return
	var norm_rot := (((rot % 360) + 360) % 360)
	if norm_rot % 90 != 0:
		norm_rot = (roundi(float(norm_rot) / 90.0) * 90) % 360
	var prev_tint := is_face_tinted(face_key)
	faces[face_key] = {
		"texture": texture_path if not texture_path.is_empty() else DEFAULT_TEXTURE,
		"rot": norm_rot,
		"tint": prev_tint,
	}


func set_all_faces(texture_path: String, rot: int = 0) -> void:
	for fk in FACE_KEYS:
		set_face(fk, texture_path, rot)


func effective_ctm_group() -> String:
	var clean := ctm_group.strip_edges()
	return clean if not clean.is_empty() else slug


func effective_ctm_source() -> String:
	var clean := ctm_source_texture.strip_edges()
	return clean if not clean.is_empty() else get_face_texture("+z")


func effective_cbm_group() -> String:
	var clean := cbm_group.strip_edges()
	return clean if not clean.is_empty() else slug


func has_variant(variant_name: String) -> bool:
	return variants.has(variant_name)


func set_variant_enabled(variant_name: String, enabled: bool) -> void:
	if not ALL_VARIANTS.has(variant_name):
		return
	if enabled:
		if not variants.has(variant_name):
			variants.append(variant_name)
	else:
		variants.erase(variant_name)


## Returns all MeshLibrary item slots spawned by this definition.
## Each entry has: slot_key, item_name, shape, sub_variant, cbm_kind.
func variant_slots() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	var s := sanitize_slug(slug if not slug.is_empty() else display_name)
	var cb_suffix := "_colorbase" if is_colorbase else ""

	if has_variant("block"):
		var block_cbm := cbm_kind if cbm_kind in ["fence", "wall", "bar_connect"] else "none"
		result.append({
			"slot_key": "block",
			"item_name": "Custom_" + s + cb_suffix,
			"shape": "block",
			"sub_variant": "default",
			"cbm_kind": block_cbm,
		})

	if has_variant("slab"):
		result.append({
			"slot_key": "slab_top",
			"item_name": "Custom_Slab_Top_" + s + cb_suffix,
			"shape": "slab",
			"sub_variant": "top",
			"cbm_kind": "none",
		})
		result.append({
			"slot_key": "slab_bottom",
			"item_name": "Custom_Slab_Bottom_" + s + cb_suffix,
			"shape": "slab",
			"sub_variant": "bottom",
			"cbm_kind": "none",
		})
		result.append({
			"slot_key": "slab_side",
			"item_name": "Custom_Slab_Side_" + s + cb_suffix,
			"shape": "slab",
			"sub_variant": "side",
			"cbm_kind": "none",
		})

	if has_variant("panel"):
		result.append({
			"slot_key": "panel_top",
			"item_name": "Custom_Panel_Top_" + s + cb_suffix,
			"shape": "panel",
			"sub_variant": "top",
			"cbm_kind": "none",
		})
		result.append({
			"slot_key": "panel_bottom",
			"item_name": "Custom_Panel_Bottom_" + s + cb_suffix,
			"shape": "panel",
			"sub_variant": "bottom",
			"cbm_kind": "none",
		})
		result.append({
			"slot_key": "panel_side",
			"item_name": "Custom_Panel_Side_" + s + cb_suffix,
			"shape": "panel",
			"sub_variant": "side",
			"cbm_kind": "none",
		})

	if has_variant("overlay"):
		result.append({
			"slot_key": "overlay_top",
			"item_name": "Custom_Overlay_Top_" + s + cb_suffix,
			"shape": "overlay",
			"sub_variant": "top",
			"cbm_kind": "none",
		})
		result.append({
			"slot_key": "overlay_bottom",
			"item_name": "Custom_Overlay_Bottom_" + s + cb_suffix,
			"shape": "overlay",
			"sub_variant": "bottom",
			"cbm_kind": "none",
		})
		result.append({
			"slot_key": "overlay_side",
			"item_name": "Custom_Overlay_Side_" + s + cb_suffix,
			"shape": "overlay",
			"sub_variant": "side",
			"cbm_kind": "none",
		})

	if has_variant("stairs"):
		var stair_cbm := "stairs_connect" if cbm_kind == "stairs_connect" else "none"
		result.append({
			"slot_key": "stairs",
			"item_name": "Custom_Stairs_" + s + cb_suffix,
			"shape": "stairs",
			"sub_variant": "normal",
			"cbm_kind": stair_cbm,
		})
		result.append({
			"slot_key": "stairs_upsidedown",
			"item_name": "Custom_Stairs_UpsideDown_" + s + cb_suffix,
			"shape": "stairs",
			"sub_variant": "upsidedown",
			"cbm_kind": stair_cbm,
		})

	if has_variant("bar"):
		var bar_cbm := "bar_connect" if cbm_kind == "bar_connect" else "none"
		result.append({
			"slot_key": "bar_center",
			"item_name": "Custom_Bar_Center_" + s + cb_suffix,
			"shape": "bar",
			"sub_variant": "center",
			"cbm_kind": bar_cbm,
		})
		result.append({
			"slot_key": "bar_top",
			"item_name": "Custom_Bar_Top_" + s + cb_suffix,
			"shape": "bar",
			"sub_variant": "top",
			"cbm_kind": "none",
		})
		result.append({
			"slot_key": "bar_bottom",
			"item_name": "Custom_Bar_Bottom_" + s + cb_suffix,
			"shape": "bar",
			"sub_variant": "bottom",
			"cbm_kind": "none",
		})
		result.append({
			"slot_key": "bar_side",
			"item_name": "Custom_Bar_Side_" + s + cb_suffix,
			"shape": "bar",
			"sub_variant": "side",
			"cbm_kind": "none",
		})

	return result


func to_dict() -> Dictionary:
	var faces_out: Dictionary = {}
	for fk in FACE_KEYS:
		faces_out[fk] = {
			"texture": get_face_texture(fk),
			"rot": get_face_rot(fk),
			"tint": is_face_tinted(fk),
		}
	var vids_out: Dictionary = {}
	for k: Variant in variant_ids:
		vids_out[String(k)] = int(variant_ids[k])
	return {
		"slug": slug,
		"display_name": display_name,
		"material_id": material_id,
		"directional_kind": directional_kind,
		"transparent": transparent,
		"is_colorbase": is_colorbase,
		"roughness": roughness,
		"metallic": metallic,
		"metallic_specular": metallic_specular,
		"unshaded": unshaded,
		"light_level": light_level,
		"light_color": "#" + light_color.to_html(false),
		"self_lit": self_lit,
		"ctm_enabled": ctm_enabled,
		"ctm_source_texture": ctm_source_texture,
		"ctm_group": ctm_group,
		"faces": faces_out,
		"variants": variants.duplicate(),
		"cbm_kind": cbm_kind,
		"cbm_group": cbm_group,
		"cbm_connect_non_group": cbm_connect_non_group,
		"cbm_post_spacing": cbm_post_spacing,
		"cbm_post_on_above": cbm_post_on_above,
		"cbm_post_on_below": cbm_post_on_below,
		"cbm_post_on_neighbor": cbm_post_on_neighbor,
		"variant_ids": vids_out,
	}


static func from_dict(d: Dictionary) -> RefCounted:
	var script := load("res://scripts/custom_blocks/custom_block_def.gd") as GDScript
	var def: RefCounted = script.new()
	var raw_slug := String(d.get("slug", ""))
	var raw_name := String(d.get("display_name", raw_slug))
	def.slug = sanitize_slug(raw_slug if not raw_slug.is_empty() else raw_name)
	def.display_name = raw_name if not raw_name.is_empty() else def.slug.replace("_", " ").capitalize()
	def.material_id = String(d.get("material_id", "concrete"))
	def.directional_kind = int(d.get("directional_kind", DIR_NONE))
	def.transparent = bool(d.get("transparent", false))
	def.is_colorbase = bool(d.get("is_colorbase", false))
	def.roughness = clampf(float(d.get("roughness", 1.0)), 0.0, 1.0)
	def.metallic = clampf(float(d.get("metallic", 0.0)), 0.0, 1.0)
	def.metallic_specular = clampf(float(d.get("metallic_specular", 0.5)), 0.0, 1.0)
	def.unshaded = bool(d.get("unshaded", false))
	def.light_level = clampi(int(d.get("light_level", 0)), 0, 15)
	var raw_lc: Variant = d.get("light_color", "#ffebc7")
	if raw_lc is Color:
		def.light_color = raw_lc as Color
	else:
		def.light_color = Color.html(String(raw_lc)) if Color.html_is_valid(String(raw_lc)) else Color(1.0, 0.92, 0.78, 1.0)
	def.self_lit = bool(d.get("self_lit", false))
	def.ctm_enabled = bool(d.get("ctm_enabled", false))
	def.ctm_source_texture = String(d.get("ctm_source_texture", ""))
	def.ctm_group = String(d.get("ctm_group", ""))

	var raw_faces: Variant = d.get("faces", {})
	if raw_faces is Dictionary:
		for fk in FACE_KEYS:
			var f_entry: Variant = (raw_faces as Dictionary).get(fk, null)
			if f_entry is Dictionary:
				def.set_face(
					fk,
					String((f_entry as Dictionary).get("texture", DEFAULT_TEXTURE)),
					int((f_entry as Dictionary).get("rot", 0))
				)
				def.set_face_tinted(fk, bool((f_entry as Dictionary).get("tint", true)))

	var raw_variants: Variant = d.get("variants", ["block"])
	def.variants.clear()
	if raw_variants is Array:
		for v: Variant in raw_variants:
			var vs := String(v)
			if ALL_VARIANTS.has(vs) and not def.variants.has(vs):
				def.variants.append(vs)
	if def.variants.is_empty():
		def.variants.append("block")

	var raw_cbm := String(d.get("cbm_kind", "none"))
	def.cbm_kind = raw_cbm if CBM_KINDS.has(raw_cbm) else "none"
	def.cbm_group = String(d.get("cbm_group", ""))
	var default_connect: bool = (def.cbm_kind == "wall" or def.cbm_kind == "bar_connect")
	def.cbm_connect_non_group = bool(d.get("cbm_connect_non_group", default_connect))
	def.cbm_post_spacing = maxi(0, int(d.get("cbm_post_spacing", 0)))
	def.cbm_post_on_above = bool(d.get("cbm_post_on_above", false))
	def.cbm_post_on_below = bool(d.get("cbm_post_on_below", false))
	def.cbm_post_on_neighbor = bool(d.get("cbm_post_on_neighbor", false))

	var raw_vids: Variant = d.get("variant_ids", {})
	if raw_vids is Dictionary:
		for k: Variant in (raw_vids as Dictionary):
			def.variant_ids[String(k)] = int((raw_vids as Dictionary)[k])

	return def


func duplicate_def() -> RefCounted:
	var copy: RefCounted = from_dict(to_dict())
	copy.set("source_layer", source_layer)
	return copy

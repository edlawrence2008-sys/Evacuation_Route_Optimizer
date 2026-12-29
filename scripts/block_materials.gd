class_name BlockMaterials
extends RefCounted

## Block material registry backed by resources/block_materials.json.
##
## A material (Concrete, Dirt, Grass, ...) owns the base properties shown in the
## Property tab. A block group is one texture's normal block plus its slab,
## stair and panel variants; variants inherit the material values and apply the
## variant modifiers from the same JSON file.

const DATA_PATH := "res://resources/block_materials.json"

## Canonical property keys shared by the JSON, the Property tab and future
## gameplay systems (stability, support limits, fire, buoyancy, pathing).
const PROPERTY_KEYS: Array[String] = [
	"base_stability",
	"base_durability",
	"base_weight",
	"buoyancy",
	"base_path_cost",
	"flammability",
]

## Properties that a shape variant modifies. Buoyancy, path cost and
## flammability stay at the material level.
const VARIANT_PROPERTY_KEYS: Array[String] = [
	"base_stability",
	"base_durability",
	"base_weight",
]

const FALLBACK_PROPERTIES := {
	"base_stability": 0.0,
	"base_durability": 0.0,
	"base_weight": 0.0,
	"buoyancy": 0.0,
	"base_path_cost": 1.0,
	"flammability": 0.0,
}

## Structural stability is an integer reach, not the 0..1 `base_stability`
## inspector value. A cell that reaches 0 is unsupported and falls.
##
## Vertical propagation (pillar stacking) never decrements: a column keeps the
## reach of its anchor/neighbour. Each horizontal step costs 1.
const STABILITY_ANCHORED: int = 255
const STABILITY_UNSUPPORTED: int = 0
const FALLBACK_STABILITY_REACH: int = 4

## Longest prefixes first so "stairs_upsidedown_" wins over "stairs_".
const SHAPE_PREFIXES: Array[String] = [
	"stairs_upsidedown_",
	"slab_bottom_",
	"slab_top_",
	"slab_side_",
	"panel_bottom_",
	"panel_top_",
	"panel_side_",
	"overlay_bottom_",
	"overlay_top_",
	"overlay_side_",
	"bar_center_",
	"bar_bottom_",
	"bar_top_",
	"bar_side_",
	"stairs_",
	"slab_",
	"panel_",
	"overlay_",
	"bar_",
	"stair_",
	"connect_",
]

static var _materials: Array = []
static var _variants: Dictionary = {}
static var _version: int = 3
static var _description: String = ""
static var _loaded := false


static func _ensure_loaded() -> void:
	if _loaded:
		return
	_loaded = true

	if not FileAccess.file_exists(DATA_PATH):
		push_warning("BlockMaterials: missing " + DATA_PATH)
		return

	var file := FileAccess.open(DATA_PATH, FileAccess.READ)
	if file == null:
		push_warning("BlockMaterials: could not read " + DATA_PATH)
		return
	var parsed: Variant = JSON.parse_string(file.get_as_text())
	file.close()

	if not parsed is Dictionary:
		push_warning("BlockMaterials: malformed JSON in " + DATA_PATH)
		return

	var data: Dictionary = parsed
	_version = int(data.get("version", 3))
	_description = String(data.get("description", ""))
	var materials: Variant = data.get("materials", [])
	if materials is Array:
		_materials = materials
	var variants: Variant = data.get("variant_modifiers", {})
	if variants is Dictionary:
		_variants = variants


static func all_materials() -> Array:
	_ensure_loaded()
	return _materials.duplicate(true)


static func variant_modifiers() -> Dictionary:
	_ensure_loaded()
	return _variants.duplicate(true)


static func save_material(definition: Dictionary, path: String = DATA_PATH) -> Error:
	var mat_id := String(definition.get("id", "")).strip_edges().to_lower()
	if mat_id.is_empty():
		return ERR_INVALID_PARAMETER

	var data: Dictionary = _read_raw_json(path)
	var mats: Array = []
	var raw_mats: Variant = data.get("materials", [])
	if raw_mats is Array:
		mats = (raw_mats as Array).duplicate(true)

	var clean_def := definition.duplicate(true)
	clean_def["id"] = mat_id

	var replaced := false
	for i in mats.size():
		if mats[i] is Dictionary and String((mats[i] as Dictionary).get("id", "")) == mat_id:
			mats[i] = clean_def
			replaced = true
			break
	if not replaced:
		mats.append(clean_def)

	mats.sort_custom(func(a: Variant, b: Variant) -> bool:
		var ida := String((a as Dictionary).get("id", "")) if a is Dictionary else ""
		var idb := String((b as Dictionary).get("id", "")) if b is Dictionary else ""
		return ida < idb
	)
	data["materials"] = mats

	var err := _write_raw_json(data, path)
	if err == OK and path == DATA_PATH:
		reload()
	return err


static func delete_material(mat_id: String, path: String = DATA_PATH) -> Error:
	var clean_id := mat_id.strip_edges().to_lower()
	if clean_id.is_empty():
		return ERR_INVALID_PARAMETER

	var data: Dictionary = _read_raw_json(path)
	var mats: Array = []
	var raw_mats: Variant = data.get("materials", [])
	if raw_mats is Array:
		for entry: Variant in (raw_mats as Array):
			if entry is Dictionary and String((entry as Dictionary).get("id", "")) == clean_id:
				continue
			mats.append(entry)
	data["materials"] = mats

	var err := _write_raw_json(data, path)
	if err == OK and path == DATA_PATH:
		reload()
	return err


static func _read_raw_json(path: String) -> Dictionary:
	if FileAccess.file_exists(path):
		var file := FileAccess.open(path, FileAccess.READ)
		if file != null:
			var parsed: Variant = JSON.parse_string(file.get_as_text())
			file.close()
			if parsed is Dictionary:
				return parsed as Dictionary
	return {
		"version": _version if _version > 0 else 3,
		"description": _description,
		"materials": _materials.duplicate(true),
		"variant_modifiers": _variants.duplicate(true),
	}


static func _write_raw_json(data: Dictionary, path: String) -> Error:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	file.store_string(JSON.stringify(data, "  "))
	file.close()
	return OK


## Reloads the JSON. Useful for editor tools and tests.
static func reload() -> void:
	_materials = []
	_variants = {}
	_loaded = false
	_ensure_loaded()


## The lower-case texture/material name after removing Auto_ and any shape
## prefix. Example: Auto_Slab_Top_concrete_brick_yellow -> concrete_brick_yellow.
static func material_name(item_name: String) -> String:
	var clean := item_name
	if clean.begins_with("Auto_"):
		clean = clean.substr(5)
	elif clean.begins_with("Custom_"):
		clean = clean.substr(7)
	var lower := clean.to_lower()

	# CTM items carry Connect_ before the shape prefix:
	# Auto_Connect_Slab_Top_foo -> slab_top_foo -> foo.
	var is_ctm := lower.begins_with("connect_")
	if is_ctm:
		lower = lower.substr(8)

	for prefix in SHAPE_PREFIXES:
		if lower.begins_with(prefix) and prefix != "connect_":
			lower = lower.substr(prefix.length())
			break

	# Autoblock color variants keep `_colorbase_cNN` in the item name but
	# belong to the same inventory group as the uncolored base. For CTM
	# sources the `_colorbase` suffix is part of the source name: merging
	# hardwood_cornered and hardwood_cornered_colorbase would hide one of
	# them, so CTM groups keep `_colorbase` and strip only the trailing color
	# index (`_cNN`). Color variants of one CTM source therefore share a
	# group, while the plain source stays separate.
	if is_ctm:
		var color_pos := lower.rfind("_c")
		if color_pos != -1 and lower.length() - color_pos == 4:
			var color_tail := lower.substr(color_pos + 2)
			if color_tail.is_valid_int():
				lower = lower.substr(0, color_pos)
	else:
		var colorbase := lower.find("_colorbase")
		if colorbase != -1:
			lower = lower.substr(0, colorbase)

	return lower


## The material definition dictionary for an item, or {} when unknown.
static func material_for(item_name: String) -> Dictionary:
	_ensure_loaded()
	var name := material_name(item_name)

	if item_name.begins_with("Custom_"):
		var tree := Engine.get_main_loop() as SceneTree
		if tree != null:
			var reg := tree.root.get_node_or_null("CustomBlockRegistry")
			if reg != null and reg.has_method("get_definition"):
				var def: Variant = reg.call("get_definition", name)
				if def != null:
					var target_mat_id := String(def.get("material_id"))
					for material: Variant in _materials:
						if material is Dictionary and String((material as Dictionary).get("id", "")) == target_mat_id:
							return material as Dictionary

	var best: Dictionary = {}
	var best_length := -1

	for material: Variant in _materials:
		if not material is Dictionary:
			continue
		var definition: Dictionary = material
		var prefixes: Variant = definition.get("prefixes", [])
		if not prefixes is Array:
			continue
		for prefix_value: Variant in prefixes:
			var prefix := String(prefix_value)
			if (
				not prefix.is_empty()
				and name.begins_with(prefix)
				and prefix.length() > best_length
			):
				best = definition
				best_length = prefix.length()

	return best


static func material_id(item_name: String) -> String:
	return String(material_for(item_name).get("id", ""))


static func material_label(item_name: String) -> String:
	var definition := material_for(item_name)
	return String(definition.get("label", ""))


## Human-readable name for the texture-level block group (normal block plus
## its variants): Concrete Brick Yellow, Dirt Rough, ...
static func block_group_label(item_name: String) -> String:
	var name := material_name(item_name)
	if name.is_empty():
		return ""
	return name.replace("_", " ").capitalize()


## Removes the Auto_ prefix and every shape prefix, leaving the bare group name.
static func block_group_id(item_name: String) -> String:
	return material_name(item_name)


## "block", "slab", "stairs", "panel", "overlay" or "bar".
static func variant_of(item_name: String) -> String:
	var lower := item_name.to_lower()
	if lower.begins_with("auto_"):
		lower = lower.substr(5)
	elif lower.begins_with("custom_"):
		lower = lower.substr(7)
	if lower.begins_with("connect_"):
		lower = lower.substr(8)

	if lower.begins_with("bar_"):
		return "bar"
	if lower.begins_with("slab_"):
		return "slab"
	if lower.begins_with("panel_"):
		return "panel"
	if lower.begins_with("overlay_"):
		return "overlay"
	if lower.begins_with("stairs_") or lower.begins_with("stair_"):
		return "stairs"
	return "block"


static func variant_label(item_name: String) -> String:
	var variant := variant_of(item_name)
	var definition: Variant = _variants.get(variant, {})
	if definition is Dictionary:
		return String((definition as Dictionary).get("label", variant.capitalize()))
	return variant.capitalize()


## Resolved values for the six Property-tab rows. Variants inherit the
## material values and scale stability, durability and weight by their modifier.
static func properties_for_item(item_name: String) -> Dictionary:
	_ensure_loaded()
	var definition := material_for(item_name)
	var base: Dictionary = definition.get("properties", {})
	var variant := variant_of(item_name)
	var modifiers: Dictionary = {}
	var modifier_value: Variant = _variants.get(variant, {})
	if modifier_value is Dictionary:
		modifiers = modifier_value

	var result: Dictionary = {}
	for key in PROPERTY_KEYS:
		var value := float(base.get(key, FALLBACK_PROPERTIES[key]))
		if key in VARIANT_PROPERTY_KEYS:
			value *= float(modifiers.get(key, 1.0))
		result[key] = value
	return result


## Convenience for the Property tab and tooltips.
static func default_properties() -> Dictionary:
	return FALLBACK_PROPERTIES.duplicate()


## 0..1 burn likelihood for a block. Fire only ignites and spreads through
## materials that report a real value here, so concrete/stone stay fireproof
## even next to a burning wooden wall.
static func flammability_for_item(item_name: String) -> float:
	return float(properties_for_item(item_name).get("flammability", 0.0))


## True when a block can catch fire at all. The small threshold keeps
## rounding noise out of the spread roll.
static func is_flammable(item_name: String) -> bool:
	return flammability_for_item(item_name) > 0.04


## True when the material can never become unsupported (Bedrock). Anchored
## materials are the roots the structural pass floods from.
static func is_anchored(item_name: String) -> bool:
	if item_name.begins_with("NavMarker"):
		return true
	var definition := material_for(item_name)
	return bool(definition.get("anchored", false))


## Integer horizontal reach for the structural pass. 255 = anchored/infinite.
## Variants scale the material reach with the same `base_stability` modifier
## that shapes their inspector stability, so a concrete slab reaches slightly
## less far than a concrete block.
static func stability_reach_for_item(item_name: String) -> int:
	if item_name.begins_with("NavMarker"):
		return STABILITY_ANCHORED
	var definition := material_for(item_name)
	if definition.is_empty():
		return FALLBACK_STABILITY_REACH
	if bool(definition.get("anchored", false)):
		return STABILITY_ANCHORED

	var base: Dictionary = definition.get("properties", {})
	var reach: int = int(base.get("stability_reach", FALLBACK_STABILITY_REACH))
	var variant := variant_of(item_name)
	if variant == "block":
		return maxi(1, reach)

	var modifier_value: Variant = _variants.get(variant, {})
	var modifier := 1.0
	if modifier_value is Dictionary:
		modifier = float((modifier_value as Dictionary).get("base_stability", 1.0))
	return maxi(1, roundi(float(reach) * modifier))


## Display helper for the Property tab and diagnostics.
static func stability_reach_name(value: int) -> String:
	if value >= STABILITY_ANCHORED:
		return "Infinite"
	if value <= STABILITY_UNSUPPORTED:
		return "0 (falls)"
	return str(value)


## Largest finite reach in the registry. The structural pass uses it to size the
## evaluation window; anchored (255) materials do not count.
static func max_stability_reach() -> int:
	_ensure_loaded()
	var best: int = FALLBACK_STABILITY_REACH

	for material: Variant in _materials:
		if not material is Dictionary:
			continue
		if bool((material as Dictionary).get("anchored", false)):
			continue
		var base: Dictionary = (material as Dictionary).get("properties", {})
		best = maxi(best, int(base.get("stability_reach", FALLBACK_STABILITY_REACH)))

	return best


## Acoustic absorption coefficient (0 = perfectly reflective, 1 = fully absorptive).
## Used by AcousticListener3D to weight ray-traced reverb damping and wet level.
const FALLBACK_ACOUSTIC_ABSORPTION: float = 0.25
## Fallback surface mass density (kg/m^2) for a full 1m block in Mass Law occlusion.
const FALLBACK_ACOUSTIC_DENSITY: float = 160.0
const FALLBACK_SOUND_GROUP: StringName = &"concrete"


static func acoustic_absorption_for_item(item_name: String) -> float:
	if item_name.is_empty() or item_name.begins_with("NavMarker"):
		return 0.0
	var definition := material_for(item_name)
	if definition.is_empty():
		return FALLBACK_ACOUSTIC_ABSORPTION
	var base: Dictionary = definition.get("properties", {})
	return clampf(float(base.get("acoustic_absorption", FALLBACK_ACOUSTIC_ABSORPTION)), 0.0, 0.98)


## Effective surface mass density (kg/m^2) of a block or shape variant for
## Acoustic Mass Law transmission loss: base material density scaled by shape
## acoustic_thickness (block = 1.0, slab = 0.5, panel = 0.25, bar = 0.12, etc.).
static func acoustic_surface_density_for_item(item_name: String) -> float:
	if item_name.is_empty() or item_name.begins_with("NavMarker"):
		return 0.0
	var definition := material_for(item_name)
	var base_density: float = FALLBACK_ACOUSTIC_DENSITY
	if not definition.is_empty():
		var base: Dictionary = definition.get("properties", {})
		if base.has("acoustic_density"):
			base_density = float(base.get("acoustic_density", FALLBACK_ACOUSTIC_DENSITY))
		else:
			base_density = maxf(10.0, float(base.get("base_weight", 0.7)) * 240.0)
	var variant := variant_of(item_name)
	var thickness := 1.0
	var modifier_value: Variant = _variants.get(variant, {})
	if modifier_value is Dictionary:
		thickness = float((modifier_value as Dictionary).get(
			"acoustic_thickness",
			(modifier_value as Dictionary).get("base_weight", 1.0)
		))
	return maxf(0.0, base_density * thickness)


## Surface sound category used by material-aware footsteps and impact SFX.
static func sound_group_for_item(item_name: String) -> StringName:
	if item_name.is_empty() or item_name.begins_with("NavMarker"):
		return FALLBACK_SOUND_GROUP
	var definition := material_for(item_name)
	if definition.is_empty():
		return FALLBACK_SOUND_GROUP
	var base: Dictionary = definition.get("properties", {})
	var group_str := String(base.get("sound_group", "")).strip_edges().to_lower()
	if group_str.is_empty():
		return FALLBACK_SOUND_GROUP
	return StringName(group_str)

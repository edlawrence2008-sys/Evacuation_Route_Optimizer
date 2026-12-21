extends Node

## Runtime registry & persistence manager for custom blocks.
## Autoloaded as `CustomBlockRegistry`.
##
## Supports two storage layers:
##   - "builtin": `res://resources/custom_blocks/` (IDs 10000..19999) for dev-authored game blocks.
##   - "user":    `user://custom_blocks/` (IDs 20000+) for future user packs.
## Tests can call `set_storage_dir(path)` to isolate persistence to a temp dir.

signal registry_changed

const DEF_SCRIPT := preload("res://scripts/custom_blocks/custom_block_def.gd")
const MESH_BUILDER := preload("res://scripts/custom_blocks/custom_block_mesh_builder.gd")
const CTM_BUILDER := preload("res://scripts/connected_texture_builder.gd")

const BUILTIN_STORAGE_DIR := "res://resources/custom_blocks"
const USER_STORAGE_DIR := "user://custom_blocks"
const ID_REGISTRY_FILE := "id_registry.json"
const BUILTIN_START_ID: int = 10000
const USER_START_ID: int = 20000

var _override_storage_dir: String = ""
var _layer_next_id: Dictionary = {
	"builtin": BUILTIN_START_ID,
	"user": USER_START_ID,
}
var _layer_slot_to_id: Dictionary = {
	"builtin": {},
	"user": {},
}
var _defs_by_slug: Dictionary = {}
var _item_to_slug: Dictionary = {}
var _item_to_slot: Dictionary = {}
var _texture_cache: Dictionary = {}


func _ready() -> void:
	reload()


## Overrides storage to a single directory (primarily for headless tests).
## Pass "" to restore the default dual-layer ("builtin" + "user") mode.
func set_storage_dir(dir_path: String) -> void:
	_override_storage_dir = dir_path
	reload()


func _dir_for_layer(layer: String) -> String:
	if not _override_storage_dir.is_empty():
		return _override_storage_dir
	return BUILTIN_STORAGE_DIR if layer == "builtin" else USER_STORAGE_DIR


func _start_id_for_layer(layer: String) -> int:
	return BUILTIN_START_ID if layer == "builtin" else USER_START_ID


func reload() -> void:
	_defs_by_slug.clear()
	_item_to_slug.clear()
	_item_to_slot.clear()
	_layer_next_id = {
		"builtin": BUILTIN_START_ID,
		"user": USER_START_ID,
	}
	_layer_slot_to_id = {
		"builtin": {},
		"user": {},
	}

	if not _override_storage_dir.is_empty():
		_load_layer("builtin", _override_storage_dir)
	else:
		_load_layer("builtin", BUILTIN_STORAGE_DIR)
		_load_layer("user", USER_STORAGE_DIR)

	_rebuild_item_index()


func _load_layer(layer: String, dir_path: String) -> void:
	if not DirAccess.dir_exists_absolute(dir_path):
		return

	_load_id_registry(layer, dir_path)

	var dir := DirAccess.open(dir_path)
	if dir == null:
		return

	dir.list_dir_begin()
	var file_name := dir.get_next()
	while not file_name.is_empty():
		if (
			not dir.current_is_dir()
			and file_name.ends_with(".json")
			and file_name != ID_REGISTRY_FILE
		):
			var full_path := dir_path.path_join(file_name)
			var file := FileAccess.open(full_path, FileAccess.READ)
			if file != null:
				var parsed: Variant = JSON.parse_string(file.get_as_text())
				file.close()
				if parsed is Dictionary:
					var def: RefCounted = DEF_SCRIPT.from_dict(parsed as Dictionary)
					def.set("source_layer", layer)
					_ensure_slot_ids(def, layer, dir_path)
					_defs_by_slug[String(def.get("slug"))] = def
		file_name = dir.get_next()
	dir.list_dir_end()


func list_definitions() -> Array:
	var result: Array = []
	var slugs := _defs_by_slug.keys()
	slugs.sort()
	for s: Variant in slugs:
		var def := _defs_by_slug[s] as RefCounted
		if def != null:
			result.append(def)
	return result


func get_definition(slug: String) -> RefCounted:
	var clean := DEF_SCRIPT.sanitize_slug(slug)
	if clean.ends_with("_colorbase"):
		clean = clean.substr(0, clean.length() - 10)
	return _defs_by_slug.get(clean, null) as RefCounted


func get_definition_by_item(item_id: int) -> RefCounted:
	var slug := String(_item_to_slug.get(item_id, ""))
	if slug.is_empty():
		return null
	return _defs_by_slug.get(slug, null) as RefCounted


func get_slot_info_by_item(item_id: int) -> Dictionary:
	return _item_to_slot.get(item_id, {}) as Dictionary


func get_variant_item_id(slug: String, slot_key: String) -> int:
	var clean_slug := DEF_SCRIPT.sanitize_slug(slug)
	if clean_slug.ends_with("_colorbase"):
		clean_slug = clean_slug.substr(0, clean_slug.length() - 10)
	var def := _defs_by_slug.get(clean_slug, null) as RefCounted
	if def == null:
		return -1
	var vids: Dictionary = def.get("variant_ids")
	return int(vids.get(slot_key, -1))


func save_definition(def: RefCounted, layer: String = "") -> Error:
	if def == null:
		return ERR_INVALID_PARAMETER

	var slug := String(def.get("slug"))
	var disp := String(def.get("display_name"))
	if slug.is_empty():
		slug = DEF_SCRIPT.sanitize_slug(disp)
	else:
		slug = DEF_SCRIPT.sanitize_slug(slug)
	if disp.strip_edges().is_empty():
		disp = slug.replace("_", " ").capitalize()
	def.set("slug", slug)
	def.set("display_name", disp)

	var target_layer := layer
	if target_layer.is_empty():
		target_layer = String(def.get("source_layer"))
	if target_layer not in ["builtin", "user"]:
		target_layer = "builtin"
	if not _override_storage_dir.is_empty():
		target_layer = "builtin"
	elif target_layer == "builtin" and not OS.has_feature("editor") and not DirAccess.dir_exists_absolute(BUILTIN_STORAGE_DIR):
		target_layer = "user"

	def.set("source_layer", target_layer)
	var dir_path := _dir_for_layer(target_layer)

	var err := DirAccess.make_dir_recursive_absolute(dir_path)
	if err != OK and err != ERR_ALREADY_EXISTS:
		return err

	_ensure_slot_ids(def, target_layer, dir_path)
	_defs_by_slug[slug] = def
	_rebuild_item_index()

	var save_id_err := _save_id_registry(target_layer, dir_path)
	if save_id_err != OK:
		return save_id_err

	var file_path := dir_path.path_join(slug + ".json")
	var file := FileAccess.open(file_path, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	file.store_string(JSON.stringify(def.call("to_dict"), "\t"))
	file.close()

	registry_changed.emit()
	return OK


func delete_definition(slug: String) -> Error:
	var clean_slug := DEF_SCRIPT.sanitize_slug(slug)
	var existing := _defs_by_slug.get(clean_slug, null) as RefCounted
	var layer := String(existing.get("source_layer")) if existing != null else "builtin"
	var dir_path := _dir_for_layer(layer)

	_defs_by_slug.erase(clean_slug)
	_rebuild_item_index()

	var file_path := dir_path.path_join(clean_slug + ".json")
	if FileAccess.file_exists(file_path):
		var err := DirAccess.remove_absolute(file_path)
		if err != OK:
			return err

	registry_changed.emit()
	return OK


## Moves a user-layer block into `res://resources/custom_blocks/` with built-in IDs.
func promote_to_builtin(slug: String) -> Error:
	if not _override_storage_dir.is_empty():
		return ERR_UNAVAILABLE
	var clean_slug := DEF_SCRIPT.sanitize_slug(slug)
	var def := _defs_by_slug.get(clean_slug, null) as RefCounted
	if def == null:
		return ERR_DOES_NOT_EXIST
	if String(def.get("source_layer")) == "builtin":
		return OK

	var user_file := USER_STORAGE_DIR.path_join(clean_slug + ".json")
	(def.get("variant_ids") as Dictionary).clear()
	var err := save_definition(def, "builtin")
	if err != OK:
		return err
	if FileAccess.file_exists(user_file):
		DirAccess.remove_absolute(user_file)
	return OK


## Injects all custom block items into `grid.mesh_library` (cloning the library
## in memory first so the on-disk .tres is never modified). Returns item count.
func inject_into_grid(grid: NavGridMap) -> int:
	if grid == null or grid.mesh_library == null:
		return 0

	var defs := list_definitions()
	if defs.is_empty():
		return 0

	if not bool(grid.mesh_library.get_meta("_custom_cloned", false)):
		var cloned := grid.mesh_library.duplicate(false) as MeshLibrary
		if cloned != null:
			cloned.set_meta("_custom_cloned", true)
			grid.mesh_library = cloned

	var lib := grid.mesh_library
	var count := 0

	for def: RefCounted in defs:
		var vids: Dictionary = def.get("variant_ids")
		var dir_kind := int(def.get("directional_kind"))
		var cbm_group := String(def.call("effective_cbm_group"))
		var ctm_mat: Material = null
		var ctm_group_name: String = ""
		if bool(def.get("ctm_enabled")):
			var ctm_src := String(def.call("effective_ctm_source"))
			ctm_group_name = String(def.call("effective_ctm_group"))
			if not ctm_src.is_empty() and FileAccess.file_exists(ctm_src):
				var built_ctm := CTM_BUILDER.build_material(
					ctm_src,
					float(def.get("roughness")),
					float(def.get("metallic")),
					float(def.get("metallic_specular")),
					bool(def.get("unshaded"))
				)
				if built_ctm != null:
					var nt_mask := int(def.call("no_tint_face_mask"))
					if bool(def.get("is_colorbase")) and nt_mask != 0:
						built_ctm.set_meta("no_tint_face_mask", nt_mask)
					ctm_mat = built_ctm

		for slot: Dictionary in def.call("variant_slots"):
			var slot_key := String(slot["slot_key"])
			var item_id := int(vids.get(slot_key, -1))
			if item_id < BUILTIN_START_ID:
				continue

			var item_name := String(slot["item_name"])
			var shape := String(slot["shape"])
			var sub_variant := String(slot["sub_variant"])
			var slot_cbm := String(slot["cbm_kind"])

			if lib.find_item_by_name(item_name) == -1 and not Array(lib.get_item_list()).has(item_id):
				lib.create_item(item_id)

			var mesh := MESH_BUILDER.build_variant_mesh(
				def,
				shape,
				sub_variant,
				_texture_cache
			)
			var shapes := MESH_BUILDER.build_variant_shapes(shape, sub_variant)
			var preview := MESH_BUILDER.build_preview_texture(
				def,
				shape,
				_texture_cache
			)

			lib.set_item_name(item_id, item_name)
			lib.set_item_mesh(item_id, mesh)
			lib.set_item_mesh_transform(item_id, Transform3D.IDENTITY)
			lib.set_item_shapes(item_id, shapes)
			if preview != null:
				lib.set_item_preview(item_id, preview)

			if dir_kind != DEF_SCRIPT.DIR_NONE:
				grid.set_directional_kind(item_id, dir_kind)

			if ctm_mat != null and slot_cbm == "none" and grid.has_method("register_ctm_item"):
				grid.call("register_ctm_item", item_id, ctm_group_name, ctm_mat)

			if slot_cbm != "none":
				var cbm_parts := MESH_BUILDER.build_cbm_parts(
					def,
					shape,
					slot_cbm,
					_texture_cache
				)
				grid.set_cbm_spec(item_id, {
					"kind": slot_cbm,
					"group": cbm_group,
					"shape": shape,
					"upside_down": sub_variant == "upsidedown",
					"connect_non_group": bool(def.get("cbm_connect_non_group")),
					"post_spacing": int(def.get("cbm_post_spacing")),
					"post_on_above": bool(def.get("cbm_post_on_above")),
					"post_on_below": bool(def.get("cbm_post_on_below")),
					"post_on_neighbor": bool(def.get("cbm_post_on_neighbor")),
					"parts": cbm_parts,
				})

			count += 1

	return count


func _ensure_slot_ids(def: RefCounted, layer: String, dir_path: String) -> void:
	var slot_to_id: Dictionary = _layer_slot_to_id[layer]
	var next_id := int(_layer_next_id[layer])
	var start_id := _start_id_for_layer(layer)
	var vids: Dictionary = def.get("variant_ids")
	var slug := String(def.get("slug"))
	var dirty := false

	for slot: Dictionary in def.call("variant_slots"):
		var slot_key := String(slot["slot_key"])
		var reg_key: String = slug + ":" + slot_key
		var assigned := -1
		if slot_to_id.has(reg_key):
			assigned = int(slot_to_id[reg_key])
		elif vids.has(slot_key) and int(vids[slot_key]) >= start_id:
			assigned = int(vids[slot_key])
			slot_to_id[reg_key] = assigned
			next_id = maxi(next_id, assigned + 1)
			dirty = true
		else:
			assigned = next_id
			next_id += 1
			slot_to_id[reg_key] = assigned
			dirty = true
		vids[slot_key] = assigned

	_layer_next_id[layer] = next_id
	if dirty and DirAccess.dir_exists_absolute(dir_path):
		_save_id_registry(layer, dir_path)


func _rebuild_item_index() -> void:
	_item_to_slug.clear()
	_item_to_slot.clear()
	for slug: Variant in _defs_by_slug:
		var def := _defs_by_slug[slug] as RefCounted
		if def == null:
			continue
		var vids: Dictionary = def.get("variant_ids")
		for slot: Dictionary in def.call("variant_slots"):
			var slot_key := String(slot["slot_key"])
			var item_id := int(vids.get(slot_key, -1))
			if item_id >= BUILTIN_START_ID:
				_item_to_slug[item_id] = String(def.get("slug"))
				_item_to_slot[item_id] = slot


func _load_id_registry(layer: String, dir_path: String) -> void:
	var path := dir_path.path_join(ID_REGISTRY_FILE)
	if not FileAccess.file_exists(path):
		return
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return
	var parsed: Variant = JSON.parse_string(file.get_as_text())
	file.close()
	if not parsed is Dictionary:
		return
	var data := parsed as Dictionary
	var start_id := _start_id_for_layer(layer)
	var next_id := maxi(start_id, int(data.get("next_id", start_id)))
	var slot_to_id: Dictionary = _layer_slot_to_id[layer]
	var raw_map: Variant = data.get("slot_to_id", {})
	if raw_map is Dictionary:
		for k: Variant in (raw_map as Dictionary):
			var id_val := int((raw_map as Dictionary)[k])
			slot_to_id[String(k)] = id_val
			next_id = maxi(next_id, id_val + 1)
	_layer_next_id[layer] = next_id


func _save_id_registry(layer: String, dir_path: String) -> Error:
	var path := dir_path.path_join(ID_REGISTRY_FILE)
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	file.store_string(JSON.stringify({
		"next_id": int(_layer_next_id[layer]),
		"slot_to_id": _layer_slot_to_id[layer],
	}, "\t"))
	file.close()
	return OK

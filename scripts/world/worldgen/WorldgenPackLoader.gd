class_name WorldgenPackLoader
extends RefCounted

## Loads JSON worldgen data packs (noise_config, density_function, biome,
## surface_rule, modifier), evaluates config-gated modifiers, and resolves
## block names into packed VoxelSectionStore cell integers on the main thread.

const BLOCK_IDS = preload("res://scripts/world/block_ids.gd")
const SECTION_STORE = preload("res://scripts/world/VoxelSectionStore.gd")
const BIOME_REGISTRY = preload("res://scripts/world/worldgen/BiomeRegistry.gd")


static func load_pack(
	pack_roots: Array[String],
	config_params: Dictionary,
	fallback_stone_item: int
) -> Dictionary:
	var noise_configs: Dictionary = {}
	var density_functions: Dictionary = {}
	var biome_reg := BIOME_REGISTRY.new()
	var surface_rule: Dictionary = {"type": "sequence", "sequence": []}
	var noise_router: Dictionary = {
		"final_density": "final_density",
		"surface_density": "base_terrain",
		"temperature": "temperature",
		"humidity": "humidity",
		"continentalness": "raw_continents",
		"erosion": "erosion_folded",
		"ridges": "ridges_folded",
	}
	var modifiers: Array[Dictionary] = []
	var raw_bank_styles: Dictionary = {}

	for root_raw in pack_roots:
		var root := root_raw.trim_suffix("/")
		if root.is_empty() or not DirAccess.dir_exists_absolute(root):
			continue

		_load_json_dir(root + "/noise_config", noise_configs)
		_load_json_dir(root + "/density_function", density_functions)

		var biome_files: Dictionary = {}
		_load_json_dir(root + "/biome", biome_files)
		var bkeys: Array = biome_files.keys()
		bkeys.sort()
		for bk in bkeys:
			var bval: Variant = biome_files[bk]
			if bval is Dictionary:
				biome_reg.register_biome(String(bk), bval as Dictionary)

		var rule_files: Dictionary = {}
		_load_json_dir(root + "/surface_rule", rule_files)
		var rkeys: Array = rule_files.keys()
		rkeys.sort()
		for rk in rkeys:
			var rval: Variant = rule_files[rk]
			if rval is Dictionary:
				var rdict := rval as Dictionary
				if rdict.get("type", "") == "sequence" and rdict.get("sequence", []) is Array:
					for child in (rdict["sequence"] as Array):
						(surface_rule["sequence"] as Array).append(child)
				else:
					(surface_rule["sequence"] as Array).append(rdict)

		var mod_files: Dictionary = {}
		_load_json_dir(root + "/modifier", mod_files)
		var mkeys: Array = mod_files.keys()
		mkeys.sort()
		for mk in mkeys:
			var mval: Variant = mod_files[mk]
			if mval is Dictionary:
				var mdict := (mval as Dictionary).duplicate(true)
				mdict["_name"] = mk
				modifiers.append(mdict)

		_load_json_dir(root + "/bank_style", raw_bank_styles)

		var router_path := root + "/noise_router.json"
		if FileAccess.file_exists(router_path):
			var parsed_router: Variant = _read_json_file(router_path)
			if parsed_router is Dictionary:
				for rk in (parsed_router as Dictionary).keys():
					noise_router[rk] = (parsed_router as Dictionary)[rk]

	# Sort modifiers by explicit priority (lower runs first), then name.
	modifiers.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var pa: int = int(a.get("priority", 0))
		var pb: int = int(b.get("priority", 0))
		if pa != pb:
			return pa < pb
		return String(a.get("_name", "")) < String(b.get("_name", ""))
	)

	# Apply active modifiers whose load_predicate evaluates true.
	for mod in modifiers:
		if mod.has("load_predicate"):
			if not eval_predicate(mod["load_predicate"], config_params):
				continue
		_apply_modifier(mod, density_functions, biome_reg, surface_rule, config_params)

	# Resolve block names -> packed 32-bit VoxelSectionStore cell ints.
	var resolved_rule: Variant = _resolve_blocks_in_rule(surface_rule, fallback_stone_item)
	var compiled_biomes: Array = []
	for b in biome_reg.get_biomes():
		var bc: Dictionary = b.duplicate(true)
		bc["default_surface_packed"] = _resolve_block_spec(
			bc.get("default_surface", "dirt_rough_rock_1"),
			int(bc.get("default_surface_color", -1)),
			fallback_stone_item
		)
		bc["default_subsurface_packed"] = _resolve_block_spec(
			bc.get("default_subsurface", "dirt_rough_rock_1"),
			int(bc.get("default_subsurface_color", -1)),
			fallback_stone_item
		)
		compiled_biomes.append(bc)

	var compiled_bank_styles: Array = _compile_bank_styles(
		raw_bank_styles,
		biome_reg,
		fallback_stone_item
	)

	return {
		"noise_configs": noise_configs,
		"density_functions": density_functions,
		"noise_router": noise_router,
		"biomes": compiled_biomes,
		"biome_tag_bits": biome_reg.get_tag_bits(),
		"surface_rule": resolved_rule,
		"bank_styles": compiled_bank_styles,
	}


static func eval_predicate(pred: Variant, config_params: Dictionary) -> bool:
	if pred is bool:
		return bool(pred)
	if not (pred is Dictionary):
		return true
	var d := pred as Dictionary
	var ptype := String(d.get("type", "true"))
	match ptype:
		"true":
			return true
		"false":
			return false
		"all_of":
			for c in (d.get("predicates", []) as Array):
				if not eval_predicate(c, config_params):
					return false
			return true
		"any_of":
			for c in (d.get("predicates", []) as Array):
				if eval_predicate(c, config_params):
					return true
			return false
		"not":
			return not eval_predicate(d.get("predicate", true), config_params)
		"config_bool":
			var key := String(d.get("key", ""))
			var expected := bool(d.get("equals", true))
			return bool(config_params.get(key, false)) == expected
		"config_number":
			var key := String(d.get("key", ""))
			var val := float(config_params.get(key, 0.0))
			if d.has("not_equals") and is_equal_approx(val, float(d["not_equals"])):
				return false
			if d.has("min") and val < float(d["min"]):
				return false
			if d.has("max") and val > float(d["max"]):
				return false
			return true
		_:
			return true


static func _apply_modifier(
	mod: Dictionary,
	density_functions: Dictionary,
	biome_reg,
	surface_rule: Dictionary,
	config_params: Dictionary
) -> void:
	var mtype := String(mod.get("type", ""))
	match mtype:
		"wrap_density_function":
			var target := String(mod.get("target", ""))
			if target.is_empty() or not density_functions.has(target):
				return
			var original_def: Variant = _deep_copy(density_functions[target])
			var wrapper: Variant = _substitute_tokens(mod.get("wrapper", "$original"), original_def, config_params)
			density_functions[target] = wrapper
		"inject_biome_points":
			var entries: Variant = mod.get("biomes", [])
			if entries is Array:
				for b in (entries as Array):
					if b is Dictionary:
						var bd := b as Dictionary
						biome_reg.register_biome(String(bd.get("name", "")), bd)
		"override_biome_climate":
			var bname := String(mod.get("target", ""))
			var climate: Variant = mod.get("climate", {})
			if not bname.is_empty() and climate is Dictionary:
				biome_reg.override_climate(bname, climate as Dictionary)
		"prepend_surface_rule":
			var rule: Variant = mod.get("rule", null)
			if rule is Dictionary:
				(surface_rule["sequence"] as Array).push_front((rule as Dictionary).duplicate(true))
		"append_surface_rule":
			var rule: Variant = mod.get("rule", null)
			if rule is Dictionary:
				(surface_rule["sequence"] as Array).append((rule as Dictionary).duplicate(true))


static func _substitute_tokens(node: Variant, original_def: Variant, config_params: Dictionary) -> Variant:
	if node is String:
		var s := String(node)
		if s == "$original":
			return _deep_copy(original_def)
		if s.begins_with("$config:"):
			var key := s.substr(8)
			return config_params.get(key, 1.0)
		return s
	if node is Array:
		var out: Array = []
		for item in (node as Array):
			out.append(_substitute_tokens(item, original_def, config_params))
		return out
	if node is Dictionary:
		var out_d: Dictionary = {}
		var d := node as Dictionary
		for k in d.keys():
			out_d[k] = _substitute_tokens(d[k], original_def, config_params)
		return out_d
	return node


static func _resolve_blocks_in_rule(node: Variant, fallback_stone_item: int) -> Variant:
	if node is Array:
		var out: Array = []
		for item in (node as Array):
			out.append(_resolve_blocks_in_rule(item, fallback_stone_item))
		return out
	if not (node is Dictionary):
		return node

	var d := (node as Dictionary).duplicate(true)
	var rtype := String(d.get("type", ""))
	if rtype == "block":
		var bname := String(d.get("block", ""))
		var cidx: int = int(d.get("color", -1))
		d["packed_cell"] = _resolve_block_spec(bname, cidx, fallback_stone_item)
	elif rtype == "bandlands":
		var bands: Variant = d.get("bands", [])
		var packed_bands: Array = []
		if bands is Array:
			for entry in (bands as Array):
				if entry is Dictionary:
					var ed := entry as Dictionary
					packed_bands.append(_resolve_block_spec(
						String(ed.get("block", "")),
						int(ed.get("color", -1)),
						fallback_stone_item
					))
				else:
					packed_bands.append(_resolve_block_spec(String(entry), -1, fallback_stone_item))
		d["packed_bands"] = packed_bands

	if d.has("sequence") and d["sequence"] is Array:
		d["sequence"] = _resolve_blocks_in_rule(d["sequence"], fallback_stone_item)
	if d.has("then_run"):
		d["then_run"] = _resolve_blocks_in_rule(d["then_run"], fallback_stone_item)
	return d


static func _compile_bank_styles(
	raw_styles: Dictionary,
	biome_reg,
	fallback_stone_item: int
) -> Array:
	var tag_bits: Dictionary = biome_reg.get_tag_bits()
	var styles: Array = []
	var keys: Array = raw_styles.keys()
	keys.sort()
	for k in keys:
		var val: Variant = raw_styles[k]
		if not (val is Dictionary):
			continue
		var d := val as Dictionary
		var tag_mask: int = 0
		var tags_val: Variant = d.get("tags", [])
		if tags_val is Array:
			for rt in (tags_val as Array):
				var t := String(rt).strip_edges()
				if t.begins_with("#"):
					t = t.substr(1)
				if tag_bits.has(t):
					tag_mask |= (1 << int(tag_bits[t]))
		var biome_ids: Array = []
		var biomes_val: Variant = d.get("biomes", [])
		if biomes_val is Array:
			for bn in (biomes_val as Array):
				var bdict: Dictionary = biome_reg.get_biome(String(bn))
				if not bdict.is_empty():
					biome_ids.append(int(bdict.get("id", -1)))
		styles.append({
			"name": String(k),
			"priority": int(d.get("priority", 0)),
			"tag_mask": tag_mask,
			"biome_ids": biome_ids,
			"bed_packed": _resolve_block_spec(String(d.get("bed", "dirt_rough")), -1, fallback_stone_item),
			"waterline_packed": _resolve_block_spec(String(d.get("waterline", "dirt_flat")), -1, fallback_stone_item),
			"bank_packed": _resolve_block_spec(String(d.get("bank", "dirt_normal")), -1, fallback_stone_item),
			"top_bank_packed": _resolve_block_spec(String(d.get("top_bank", "grass_dirty")), -1, fallback_stone_item),
			"cliff_packed": _resolve_block_spec(String(d.get("cliff_override", "dirt_rough_rock")), -1, fallback_stone_item),
			"waterline_reach": float(d.get("waterline_reach", 0.35)),
			"bank_reach": float(d.get("bank_reach", 0.9)),
			"top_bank_reach": float(d.get("top_bank_reach", 1.7)),
		})
	styles.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var pa: int = int(a.get("priority", 0))
		var pb: int = int(b.get("priority", 0))
		if pa != pb:
			return pa > pb
		return String(a.get("name", "")) < String(b.get("name", ""))
	)
	return styles


static func _resolve_block_spec(block_name: String, color_idx: int, fallback_stone_item: int) -> int:
	var item_id: int = BLOCK_IDS.id_for_name(block_name)
	if item_id < 0:
		item_id = fallback_stone_item
	if item_id < 0:
		return -1
	return SECTION_STORE.pack_cell(item_id, 0, color_idx)


static func _load_json_dir(dir_path: String, out_dict: Dictionary) -> void:
	if not DirAccess.dir_exists_absolute(dir_path):
		return
	var da := DirAccess.open(dir_path)
	if da == null:
		return
	da.list_dir_begin()
	var files: Array[String] = []
	while true:
		var fname := da.get_next()
		if fname.is_empty():
			break
		if da.current_is_dir():
			continue
		if fname.ends_with(".json"):
			files.append(fname)
	da.list_dir_end()
	files.sort()

	for fname in files:
		var key := fname.trim_suffix(".json")
		var parsed: Variant = _read_json_file(dir_path + "/" + fname)
		if parsed != null:
			out_dict[key] = parsed


static func _read_json_file(path: String) -> Variant:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		push_warning("WorldgenPackLoader: failed to open " + path)
		return null
	var text := file.get_as_text()
	file.close()
	var parsed: Variant = JSON.parse_string(text)
	if parsed == null:
		push_warning("WorldgenPackLoader: failed to parse JSON " + path)
	return parsed


static func _deep_copy(v: Variant) -> Variant:
	if v is Dictionary:
		return (v as Dictionary).duplicate(true)
	if v is Array:
		return (v as Array).duplicate(true)
	return v

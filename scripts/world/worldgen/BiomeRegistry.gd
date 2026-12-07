class_name BiomeRegistry
extends RefCounted

## Registry of data-driven biomes and biome tags loaded from JSON packs.
##
## Assigns stable sequential integer IDs and 64-bit tag bitmasks so C++
## WorldgenNative can evaluate `is_biome` and `has_biome_tag` in O(1).

var _biomes: Array[Dictionary] = []
var _by_name: Dictionary = {}
var _tag_bits: Dictionary = {}
var _next_tag_bit: int = 0


func clear() -> void:
	_biomes.clear()
	_by_name.clear()
	_tag_bits.clear()
	_next_tag_bit = 0


func register_biome(name: String, data: Dictionary) -> void:
	var clean_name := name.strip_edges()
	if clean_name.is_empty():
		return
	var entry: Dictionary = data.duplicate(true)
	entry["name"] = clean_name

	if _by_name.has(clean_name):
		var existing_idx: int = int(_by_name[clean_name])
		entry["id"] = int(_biomes[existing_idx].get("id", existing_idx))
		entry["tag_mask"] = _compute_tag_mask(entry.get("tags", []))
		_biomes[existing_idx] = entry
		return

	var bid: int = _biomes.size()
	entry["id"] = bid
	entry["tag_mask"] = _compute_tag_mask(entry.get("tags", []))
	_by_name[clean_name] = bid
	_biomes.append(entry)


func override_climate(name: String, climate_patch: Dictionary) -> void:
	if not _by_name.has(name):
		return
	var idx: int = int(_by_name[name])
	var climate: Dictionary = _biomes[idx].get("climate", {}).duplicate(true)
	for k in climate_patch.keys():
		climate[k] = climate_patch[k]
	_biomes[idx]["climate"] = climate


func get_biome(name: String) -> Dictionary:
	if not _by_name.has(name):
		return {}
	return _biomes[int(_by_name[name])]


func get_biomes() -> Array[Dictionary]:
	return _biomes


func get_tag_bits() -> Dictionary:
	return _tag_bits


func _compute_tag_mask(tags_val: Variant) -> int:
	if not (tags_val is Array):
		return 0
	var mask: int = 0
	for raw_tag in (tags_val as Array):
		var tag: String = String(raw_tag).strip_edges()
		if tag.begins_with("#"):
			tag = tag.substr(1)
		if tag.is_empty():
			continue
		if not _tag_bits.has(tag):
			if _next_tag_bit >= 63:
				push_warning("BiomeRegistry: exceeded 63 biome tags, ignoring '%s'" % tag)
				continue
			_tag_bits[tag] = _next_tag_bit
			_next_tag_bit += 1
		var bit_idx: int = int(_tag_bits[tag])
		mask |= (1 << bit_idx)
	return mask

class_name AcousticVoxelSampler
extends RefCounted

## Fast O(1) voxel acoustic sampler and 3D Amanatides-Woo DDA raymarcher.
##
## Bridges NavGridMap cells to BlockMaterials acoustic properties:
##   - `acoustic_surface_density` (kg/m^2) for Acoustic Mass Law occlusion
##   - `acoustic_absorption` (0..1) for material-weighted ray-traced reverb
##   - `sound_group` for material-aware footsteps and surface impacts
##
## Item acoustic properties are cached by integer MeshLibrary item ID so runtime
## raymarching performs zero string parsing or allocations per voxel step.

const BLOCK_MATERIALS = preload("res://scripts/block_materials.gd")

## Mass Law frequency knee constant: f_c = MASS_LAW_FREQ_KNEE / sigma.
## Yields ~8000 Hz for glass (35 kg/m^2), ~3300 Hz for wood (85 kg/m^2),
## ~1170 Hz for concrete (240 kg/m^2), ~580 Hz for 2m concrete (480 kg/m^2).
const MASS_LAW_FREQ_KNEE: float = 280000.0
const MASS_LAW_REF_FREQ_HZ: float = 250.0
const MASS_LAW_BASE_OFFSET_DB: float = 62.0

var _grid_map: Node = null
var _item_cache: Dictionary = {} # int item_id -> { "solid": bool, "density": float, "absorption": float, "sound_group": StringName }


func bind_grid_map(grid_map: Node) -> void:
	if _grid_map == grid_map:
		return
	_grid_map = grid_map
	_item_cache.clear()


func auto_bind_from_tree(tree: SceneTree) -> void:
	if _grid_map != null and is_instance_valid(_grid_map) and _grid_map.is_inside_tree():
		return
	if tree == null:
		return
	var gm: Node = tree.get_first_node_in_group("grid_map")
	if gm != null:
		bind_grid_map(gm)


func is_bound() -> bool:
	return (
		_grid_map != null
		and is_instance_valid(_grid_map)
		and _grid_map.has_method("get_block_item")
	)


func clear_cache() -> void:
	_item_cache.clear()


## Returns cached acoustic properties for a MeshLibrary item ID.
func get_item_acoustic(item_id: int) -> Dictionary:
	if item_id == GridMap.INVALID_CELL_ITEM or item_id < 0:
		return {
			"solid": false,
			"density": 0.0,
			"absorption": 0.0,
			"sound_group": &"",
		}
	if _item_cache.has(item_id):
		return _item_cache[item_id]

	var item_name: String = ""
	if _grid_map != null and is_instance_valid(_grid_map) and _grid_map is GridMap:
		var lib: MeshLibrary = (_grid_map as GridMap).mesh_library
		if lib != null:
			item_name = String(lib.get_item_name(item_id))

	var record: Dictionary
	if item_name.begins_with("NavMarker"):
		record = {
			"solid": false,
			"density": 0.0,
			"absorption": 0.0,
			"sound_group": &"",
		}
	else:
		record = {
			"solid": true,
			"density": BLOCK_MATERIALS.acoustic_surface_density_for_item(item_name),
			"absorption": BLOCK_MATERIALS.acoustic_absorption_for_item(item_name),
			"sound_group": BLOCK_MATERIALS.sound_group_for_item(item_name),
		}

	_item_cache[item_id] = record
	return record


func get_cell_acoustic(cell: Vector3i) -> Dictionary:
	if not is_bound():
		return {
			"solid": false,
			"density": 0.0,
			"absorption": BLOCK_MATERIALS.FALLBACK_ACOUSTIC_ABSORPTION,
			"sound_group": BLOCK_MATERIALS.FALLBACK_SOUND_GROUP,
		}
	var item_id: int = int(_grid_map.call("get_block_item", cell))
	return get_item_acoustic(item_id)


## Samples the acoustic material of a raycast hit surface by nudging slightly
## inward along -hit_normal into the struck voxel.
func sample_hit_acoustic(world_pos: Vector3, hit_normal: Vector3) -> Dictionary:
	if not is_bound() or not (_grid_map is GridMap):
		return {
			"solid": true,
			"density": BLOCK_MATERIALS.FALLBACK_ACOUSTIC_DENSITY,
			"absorption": BLOCK_MATERIALS.FALLBACK_ACOUSTIC_ABSORPTION,
			"sound_group": BLOCK_MATERIALS.FALLBACK_SOUND_GROUP,
		}
	var gm: GridMap = _grid_map as GridMap
	var probe_world: Vector3 = world_pos - hit_normal * 0.15
	var cell: Vector3i = gm.local_to_map(gm.to_local(probe_world))
	var rec: Dictionary = get_cell_acoustic(cell)
	if bool(rec["solid"]):
		return rec
	# Fallback: try slightly deeper in case of slab/panel geometry.
	var deep_cell: Vector3i = gm.local_to_map(gm.to_local(world_pos - hit_normal * 0.45))
	var deep_rec: Dictionary = get_cell_acoustic(deep_cell)
	if bool(deep_rec["solid"]):
		return deep_rec
	return {
		"solid": true,
		"density": BLOCK_MATERIALS.FALLBACK_ACOUSTIC_DENSITY,
		"absorption": BLOCK_MATERIALS.FALLBACK_ACOUSTIC_ABSORPTION,
		"sound_group": BLOCK_MATERIALS.FALLBACK_SOUND_GROUP,
	}


## Samples the surface sound group beneath a world position (for footsteps/impacts).
func sample_ground_sound_group(world_pos: Vector3, up_dir: Vector3 = Vector3.UP) -> StringName:
	if not is_bound() or not (_grid_map is GridMap):
		return BLOCK_MATERIALS.FALLBACK_SOUND_GROUP
	var gm: GridMap = _grid_map as GridMap
	var up: Vector3 = up_dir.normalized() if up_dir.length_squared() > 0.0001 else Vector3.UP
	for depth in [0.15, 0.55]:
		var cell: Vector3i = gm.local_to_map(gm.to_local(world_pos - up * depth))
		var rec: Dictionary = get_cell_acoustic(cell)
		if bool(rec["solid"]):
			var sg: StringName = rec["sound_group"]
			if sg != &"":
				return sg
	return BLOCK_MATERIALS.FALLBACK_SOUND_GROUP


## Traverses the voxel grid from `from_world` to `to_world` using 3D
## Amanatides-Woo DDA, accumulating effective surface mass density (kg/m^2)
## weighted by the exact ray path length through each solid voxel.
func trace_mass_dda(from_world: Vector3, to_world: Vector3, max_steps: int = 96) -> Dictionary:
	if not is_bound() or not (_grid_map is GridMap):
		return {
			"used_voxel_grid": false,
			"hit_cells": 0,
			"total_density": 0.0,
			"mean_absorption": BLOCK_MATERIALS.FALLBACK_ACOUSTIC_ABSORPTION,
		}

	var gm: GridMap = _grid_map as GridMap
	var cell_size: Vector3 = gm.cell_size
	if cell_size.x <= 0.0 or cell_size.y <= 0.0 or cell_size.z <= 0.0:
		cell_size = Vector3.ONE

	var p0: Vector3 = gm.to_local(from_world) / cell_size
	var p1: Vector3 = gm.to_local(to_world) / cell_size
	return trace_mass_dda_grid(
		p0,
		p1,
		func(cell: Vector3i) -> Dictionary:
			return get_cell_acoustic(cell),
		max_steps
	)


## Pure grid-space 3D DDA traversal callable directly by unit tests with a
## custom cell lookup callable `(Vector3i) -> Dictionary`.
static func trace_mass_dda_grid(
	p0: Vector3,
	p1: Vector3,
	cell_lookup: Callable,
	max_steps: int = 96
) -> Dictionary:
	var delta: Vector3 = p1 - p0
	var total_len: float = delta.length()
	if total_len < 0.001:
		return {
			"used_voxel_grid": true,
			"hit_cells": 0,
			"total_density": 0.0,
			"mean_absorption": 0.0,
		}

	var dir: Vector3 = delta / total_len
	var cell := Vector3i(floori(p0.x), floori(p0.y), floori(p0.z))
	var end_cell := Vector3i(floori(p1.x), floori(p1.y), floori(p1.z))

	var step_x: int = 1 if dir.x >= 0.0 else -1
	var step_y: int = 1 if dir.y >= 0.0 else -1
	var step_z: int = 1 if dir.z >= 0.0 else -1

	var t_delta_x: float = absf(1.0 / dir.x) if absf(dir.x) > 1e-6 else INF
	var t_delta_y: float = absf(1.0 / dir.y) if absf(dir.y) > 1e-6 else INF
	var t_delta_z: float = absf(1.0 / dir.z) if absf(dir.z) > 1e-6 else INF

	var next_x: float = (float(cell.x + 1) - p0.x) if step_x > 0 else (p0.x - float(cell.x))
	var next_y: float = (float(cell.y + 1) - p0.y) if step_y > 0 else (p0.y - float(cell.y))
	var next_z: float = (float(cell.z + 1) - p0.z) if step_z > 0 else (p0.z - float(cell.z))

	var t_max_x: float = next_x * t_delta_x if is_finite(t_delta_x) else INF
	var t_max_y: float = next_y * t_delta_y if is_finite(t_delta_y) else INF
	var t_max_z: float = next_z * t_delta_z if is_finite(t_delta_z) else INF

	var t_prev: float = 0.0
	var hit_cells: int = 0
	var total_density: float = 0.0
	var absorption_sum: float = 0.0
	var start_cell: Vector3i = cell

	for _step in range(max_steps):
		var t_next: float = minf(minf(t_max_x, t_max_y), minf(t_max_z, total_len))
		var seg_len: float = maxf(0.0, t_next - t_prev)

		# Skip the exact endpoints only if the ray hasn't left the start cell yet
		# and that cell contains a mounted device; otherwise sample solid volume.
		if seg_len > 0.02 and cell != start_cell and cell != end_cell:
			var rec: Dictionary = cell_lookup.call(cell)
			if bool(rec.get("solid", false)):
				hit_cells += 1
				var seg_weight: float = clampf(seg_len, 0.15, 1.732)
				total_density += float(rec.get("density", 0.0)) * seg_weight
				absorption_sum += float(rec.get("absorption", 0.25))

		if cell == end_cell or t_next >= total_len - 1e-4:
			break

		t_prev = t_next
		if t_max_x <= t_max_y and t_max_x <= t_max_z:
			cell.x += step_x
			t_max_x += t_delta_x
		elif t_max_y <= t_max_z:
			cell.y += step_y
			t_max_y += t_delta_y
		else:
			cell.z += step_z
			t_max_z += t_delta_z

	return {
		"used_voxel_grid": true,
		"hit_cells": hit_cells,
		"total_density": total_density,
		"mean_absorption": (absorption_sum / float(hit_cells)) if hit_cells > 0 else 0.0,
	}


## Converts accumulated surface mass density (kg/m^2) into frequency-dependent
## low-pass cutoff and broadband attenuation via the Acoustic Mass Law:
##   TL(f) = 20 * log10(sigma * f) - 47 dB
static func compute_mass_law(
	total_density_kg_m2: float,
	clear_cutoff_hz: float = 20500.0,
	min_cutoff_hz: float = 220.0
) -> Dictionary:
	if total_density_kg_m2 <= 0.5:
		return {
			"loss_db": 0.0,
			"cutoff_hz": clear_cutoff_hz,
			"occlusion": 0.0,
		}

	var sigma: float = maxf(total_density_kg_m2, 1.0)
	# Log10(sigma * f_ref)
	var log10_sf: float = log(sigma * MASS_LAW_REF_FREQ_HZ) / log(10.0)
	var tl_mid: float = maxf(0.0, 20.0 * log10_sf - MASS_LAW_BASE_OFFSET_DB)
	# Broadband dB loss combines logarithmic Mass Law + gentle thickness damping.
	var loss_db: float = -clampf(tl_mid * 0.42 + sigma * 0.014, 1.2, 34.0)
	# Cutoff frequency where high-frequency transmission rolls off: f_c = K / sigma.
	var cutoff_hz: float = clampf(MASS_LAW_FREQ_KNEE / sigma, min_cutoff_hz, clear_cutoff_hz)
	# Normalized occlusion [0..1] in log-frequency space for diagnostics.
	var log_clear: float = log(maxf(clear_cutoff_hz, 100.0))
	var log_min: float = log(maxf(min_cutoff_hz, 50.0))
	var log_cur: float = log(maxf(cutoff_hz, min_cutoff_hz))
	var occ: float = clampf((log_clear - log_cur) / maxf(log_clear - log_min, 0.01), 0.0, 1.0)

	return {
		"loss_db": loss_db,
		"cutoff_hz": cutoff_hz,
		"occlusion": occ,
	}

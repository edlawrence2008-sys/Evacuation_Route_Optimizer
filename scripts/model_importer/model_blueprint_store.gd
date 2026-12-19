class_name ModelBlueprintStore
extends RefCounted

## Saves, loads, previews, and stamps voxelized 3D model blueprints.
##
## Blueprints live as JSON files under `user://model_blueprints/<slug>.json`.
## Item references are stored by MeshLibrary item name (`palette_items`) so
## blueprints stay valid across MeshLibrary rebuilds and custom block updates.

const DEFAULT_DIR := "user://model_blueprints"
const VOXELIZER := preload("res://scripts/model_importer/model_voxelizer.gd")
const COLOR_PALETTE := preload("res://scripts/color_palette_db.gd")


static func sanitize_slug(raw: String) -> String:
	var lower := raw.strip_edges().to_lower()
	var out := ""
	var prev_us := false
	for i in lower.length():
		var ch := lower.unicode_at(i)
		var is_alnum := (ch >= 97 and ch <= 122) or (ch >= 48 and ch <= 57)
		if is_alnum:
			out += char(ch)
			prev_us = false
		elif not prev_us and not out.is_empty():
			out += "_"
			prev_us = true
	out = out.trim_suffix("_")
	return out if not out.is_empty() else "imported_model"


static func _ensure_dir(storage_dir: String) -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(storage_dir))


static func save_blueprint(
	bp: Dictionary,
	display_name: String,
	source_file: String = "",
	storage_dir: String = DEFAULT_DIR
) -> String:
	_ensure_dir(storage_dir)
	var clean_name := display_name.strip_edges()
	if clean_name.is_empty():
		clean_name = source_file.get_file().get_basename()
	if clean_name.is_empty():
		clean_name = "Imported Model"
	var slug := sanitize_slug(clean_name)

	var payload := {
		"version": 1,
		"name": clean_name,
		"slug": slug,
		"source_file": source_file,
		"created_unix": int(Time.get_unix_time_from_system()),
		"size": bp.get("size", [1, 1, 1]),
		"settings": bp.get("settings", {}),
		"palette_items": bp.get("palette_items", []),
		"cells": bp.get("cells", []),
	}

	var path := storage_dir.path_join(slug + ".json")
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return ""
	f.store_string(JSON.stringify(payload, "\t"))
	f.close()
	return slug


static func load_blueprint(
	slug: String,
	storage_dir: String = DEFAULT_DIR
) -> Dictionary:
	var path := storage_dir.path_join(sanitize_slug(slug) + ".json")
	if not FileAccess.file_exists(path):
		return {}
	var text := FileAccess.get_file_as_string(path)
	var parsed: Variant = JSON.parse_string(text)
	if not (parsed is Dictionary):
		return {}
	return parsed as Dictionary


static func list_blueprints(storage_dir: String = DEFAULT_DIR) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var global_dir := ProjectSettings.globalize_path(storage_dir)
	if not DirAccess.dir_exists_absolute(global_dir):
		return out
	var dir := DirAccess.open(storage_dir)
	if dir == null:
		return out
	dir.list_dir_begin()
	var fname := dir.get_next()
	while not fname.is_empty():
		if not dir.current_is_dir() and fname.ends_with(".json"):
			var slug := fname.get_basename()
			var bp := load_blueprint(slug, storage_dir)
			if not bp.is_empty():
				var cells_arr: Variant = bp.get("cells", [])
				out.append({
					"slug": String(bp.get("slug", slug)),
					"name": String(bp.get("name", slug)),
					"size": bp.get("size", [1, 1, 1]),
					"cell_count": (cells_arr as Array).size() if cells_arr is Array else 0,
					"source_file": String(bp.get("source_file", "")),
				})
		fname = dir.get_next()
	dir.list_dir_end()
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return String(a["name"]).naturalnocasecmp_to(String(b["name"])) < 0
	)
	return out


static func delete_blueprint(
	slug: String,
	storage_dir: String = DEFAULT_DIR
) -> bool:
	var path := ProjectSettings.globalize_path(storage_dir.path_join(sanitize_slug(slug) + ".json"))
	if not FileAccess.file_exists(path):
		return false
	return DirAccess.remove_absolute(path) == OK


static func blueprint_size(bp: Dictionary) -> Vector3i:
	var arr: Variant = bp.get("size", [1, 1, 1])
	if arr is Array and (arr as Array).size() >= 3:
		return Vector3i(int(arr[0]), int(arr[1]), int(arr[2]))
	return Vector3i.ONE


## Rotates a local cell coordinate by `rot_steps` * 90 deg CCW around +Y,
## keeping coordinates non-negative inside the rotated bounding box.
static func rotate_cell(cell: Vector3i, size: Vector3i, rot_steps: int) -> Vector3i:
	var s := ((rot_steps % 4) + 4) % 4
	match s:
		1:
			return Vector3i(cell.z, cell.y, size.x - 1 - cell.x)
		2:
			return Vector3i(size.x - 1 - cell.x, cell.y, size.z - 1 - cell.z)
		3:
			return Vector3i(size.z - 1 - cell.z, cell.y, cell.x)
		_:
			return cell


static func rotated_size(size: Vector3i, rot_steps: int) -> Vector3i:
	var s := ((rot_steps % 4) + 4) % 4
	if s == 1 or s == 3:
		return Vector3i(size.z, size.y, size.x)
	return size


static func _resolve_palette_ids(bp: Dictionary, mesh_library: MeshLibrary) -> Array[int]:
	var names: Variant = bp.get("palette_items", [])
	var ids: Array[int] = []
	if not (names is Array) or mesh_library == null:
		return ids
	var name_to_id: Dictionary = {}
	for id: int in mesh_library.get_item_list():
		name_to_id[String(mesh_library.get_item_name(id))] = id
	var fallback_id: int = int(mesh_library.get_item_list()[0]) if mesh_library.get_item_list().size() > 0 else -1
	for nm_var: Variant in (names as Array):
		var nm := String(nm_var)
		ids.append(int(name_to_id.get(nm, fallback_id)))
	return ids


## Stamps `bp` directly into `grid` with its bottom-center placed at `anchor`.
## Returns the number of placed cells.
static func stamp_to_grid(
	bp: Dictionary,
	grid: NavGridMap,
	anchor: Vector3i,
	rot_steps: int = 0,
	overwrite: bool = true
) -> int:
	if grid == null or grid.mesh_library == null or bp.is_empty():
		return 0
	var cells_raw: Variant = bp.get("cells", [])
	if not (cells_raw is Array) or (cells_raw as Array).is_empty():
		return 0

	var ids := _resolve_palette_ids(bp, grid.mesh_library)
	var orig_size := blueprint_size(bp)
	var rot_sz := rotated_size(orig_size, rot_steps)
	var center_xz := Vector3i(rot_sz.x / 2, 0, rot_sz.z / 2)

	var placed: Array[Vector3i] = []
	for row_var: Variant in (cells_raw as Array):
		if not (row_var is Array) or (row_var as Array).size() < 6:
			continue
		var row: Array = row_var
		var pidx := int(row[3])
		if pidx < 0 or pidx >= ids.size() or ids[pidx] < 0:
			continue
		var local_c := rotate_cell(Vector3i(int(row[0]), int(row[1]), int(row[2])), orig_size, rot_steps)
		var world_c := anchor + local_c - center_xz
		if world_c.y < grid.min_block_y or world_c.y > grid.max_block_y:
			continue
		if not overwrite and grid.has_block(world_c):
			continue
		var ori := VOXELIZER.rotate_orientation_y(int(row[4]), rot_steps)
		var color_idx := int(row[5])
		grid._track_cell_values(world_c, ids[pidx], ori, color_idx)
		placed.append(world_c)

	if placed.is_empty():
		return 0

	grid._mark_chunks_dirty(placed)
	var mesher := grid.get_mesher()
	if mesher != null:
		for c: Vector3i in placed:
			mesher.queue_cell(c)
	var affected: Array[Vector3i] = grid._refresh_nav_region(placed)
	grid.navigation_changed.emit(affected)
	return placed.size()


## Stamps `bp` as a movable SubLevel anchored at `anchor`.
static func stamp_to_sublevel(
	bp: Dictionary,
	grid: NavGridMap,
	manager: SubLevelManager,
	anchor: Vector3i,
	rot_steps: int = 0
) -> SubLevel:
	if grid == null or grid.mesh_library == null or manager == null or bp.is_empty():
		return null
	var cells_raw: Variant = bp.get("cells", [])
	if not (cells_raw is Array) or (cells_raw as Array).is_empty():
		return null

	var ids := _resolve_palette_ids(bp, grid.mesh_library)
	var orig_size := blueprint_size(bp)
	var rot_sz := rotated_size(orig_size, rot_steps)
	var center_xz := Vector3i(rot_sz.x / 2, 0, rot_sz.z / 2)

	var world_cells: Array = []
	var items: Dictionary = {}
	var orientations: Dictionary = {}
	var colors: Dictionary = {}

	for row_var: Variant in (cells_raw as Array):
		if not (row_var is Array) or (row_var as Array).size() < 6:
			continue
		var row: Array = row_var
		var pidx := int(row[3])
		if pidx < 0 or pidx >= ids.size() or ids[pidx] < 0:
			continue
		var local_c := rotate_cell(Vector3i(int(row[0]), int(row[1]), int(row[2])), orig_size, rot_steps)
		var world_c := anchor + local_c - center_xz
		world_cells.append(world_c)
		items[world_c] = ids[pidx]
		orientations[world_c] = VOXELIZER.rotate_orientation_y(int(row[4]), rot_steps)
		colors[world_c] = int(row[5])

	if world_cells.is_empty():
		return null
	return manager.spawn(world_cells, items, orientations, colors)


## Builds a merged ArrayMesh of the voxelized blueprint centered around (0, sy*0.5, 0)
## for the 3D orbit preview viewport.
static func build_preview_mesh(
	bp: Dictionary,
	mesh_library: MeshLibrary
) -> ArrayMesh:
	var result := ArrayMesh.new()
	if bp.is_empty() or mesh_library == null:
		return result
	var cells_raw: Variant = bp.get("cells", [])
	if not (cells_raw is Array) or (cells_raw as Array).is_empty():
		return result

	var ids := _resolve_palette_ids(bp, mesh_library)
	var sz := blueprint_size(bp)
	var center := Vector3(float(sz.x) * 0.5, float(sz.y) * 0.5, float(sz.z) * 0.5)

	var probe := GridMap.new()
	var basis_cache: Dictionary = {}
	var surface_tools: Dictionary = {}
	var surface_mats: Dictionary = {}

	for row_var: Variant in (cells_raw as Array):
		if not (row_var is Array) or (row_var as Array).size() < 6:
			continue
		var row: Array = row_var
		var pidx := int(row[3])
		if pidx < 0 or pidx >= ids.size() or ids[pidx] < 0:
			continue
		var item_id := ids[pidx]
		var item_mesh := mesh_library.get_item_mesh(item_id)
		if item_mesh == null:
			continue
		var ori := int(row[4])
		if not basis_cache.has(ori):
			basis_cache[ori] = probe.get_basis_with_orthogonal_index(ori)
		var b: Basis = basis_cache[ori]
		var color_idx := int(row[5])
		var pos := Vector3(float(int(row[0])) + 0.5, float(int(row[1])) + 0.5, float(int(row[2])) + 0.5) - center
		var xform := Transform3D(b, pos)

		for s_idx in item_mesh.get_surface_count():
			var base_mat := item_mesh.surface_get_material(s_idx)
			var mat_key := "%d_%d" % [base_mat.get_instance_id() if base_mat != null else 0, color_idx]
			if not surface_tools.has(mat_key):
				var st := SurfaceTool.new()
				st.begin(Mesh.PRIMITIVE_TRIANGLES)
				surface_tools[mat_key] = st
				if color_idx >= 0 and base_mat is BaseMaterial3D:
					var dup := (base_mat as BaseMaterial3D).duplicate() as BaseMaterial3D
					dup.albedo_color = COLOR_PALETTE.color_at(color_idx)
					surface_mats[mat_key] = dup
				else:
					surface_mats[mat_key] = base_mat
			(surface_tools[mat_key] as SurfaceTool).append_from(item_mesh, s_idx, xform)

	probe.free()

	for mat_key: Variant in surface_tools:
		var st: SurfaceTool = surface_tools[mat_key]
		st.commit(result)
		var mat: Material = surface_mats[mat_key]
		if mat != null:
			result.surface_set_material(result.get_surface_count() - 1, mat)

	return result

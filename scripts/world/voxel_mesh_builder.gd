class_name VoxelMeshBuilder
extends RefCounted

## Stateless, host-agnostic voxel mesh builder operating directly on a
## VoxelSectionStore.
##
## Shared between SubLevel (which meshes its entire bounded VoxelSectionStore
## into one RigidBody3D visual mesh) and ChunkMesher (which shares the CTM
## atlas/face-direction conventions). Handles:
##   - Full opaque cube face culling + 2D greedy merging with vertex-color tints
##   - Connected-texture (CTM) 16x16 atlas neighbor masks and quad emission
##   - Non-cube blocks (slabs, stairs, panels) with orientation basis & tinting
##   - Fallback box geometry for missing meshes

const COLOR_PALETTE = preload("res://scripts/color_palette_db.gd")
const CTM_ATLAS_GRID: int = 16
const FACE_NORMALS: Array[Vector3i] = [
	Vector3i(-1, 0, 0),
	Vector3i(1, 0, 0),
	Vector3i(0, -1, 0),
	Vector3i(0, 1, 0),
	Vector3i(0, 0, -1),
	Vector3i(0, 0, 1),
]


static func build_store_mesh(
	store: VoxelSectionStore,
	mesh_library: MeshLibrary,
	block_size: Vector3,
	orientation_provider: Callable = Callable(),
	ctm_grid: NavGridMap = null
) -> ArrayMesh:
	if store == null or mesh_library == null or store.cell_count() == 0:
		return null

	var all_cells: Array[Vector3i] = store.get_all_cells()
	if all_cells.is_empty():
		return null

	var groups: Dictionary = {}
	var greedy_groups: Dictionary = {}
	var full_opaque_cells: Dictionary = {}
	var full_cube_cache: Dictionary = {}
	var ctm_groups: Dictionary = {}
	var cbm_cells: Array[Vector3i] = []
	var missing: Array[Vector3i] = []

	for cell: Vector3i in all_cells:
		var packed: int = store.get_value(cell)
		var item: int = VoxelSectionStore.unpack_item(packed)

		if item >= 0 and ctm_grid != null and ctm_grid.is_cbm_item(item):
			cbm_cells.append(cell)
			continue

		# Full connected-texture blocks use the same per-face CTM atlas path
		# as the world mesher; the item mesh's authored UVs cannot connect.
		if (
			item >= 0
			and ctm_grid != null
			and ctm_grid.is_ctm_item(item)
			and is_full_block_item(mesh_library, item)
		):
			var ctm_material: Material = ctm_grid.get_ctm_material(item)
			var ctm_key := str(ctm_material.get_instance_id())
			if not ctm_groups.has(ctm_key):
				ctm_groups[ctm_key] = {
					"item": item,
					"material": ctm_material,
					"cells": [],
				}
			ctm_groups[ctm_key]["cells"].append(cell)
			if ctm_material is BaseMaterial3D and (ctm_material as BaseMaterial3D).transparency == BaseMaterial3D.TRANSPARENCY_DISABLED:
				full_opaque_cells[cell] = item
			continue

		var source: Mesh = null
		if item >= 0:
			source = mesh_library.get_item_mesh(item)

		if source == null or source.get_surface_count() == 0:
			missing.append(cell)
			continue

		var orientation: int = VoxelSectionStore.unpack_orientation(packed)
		var color_index: int = VoxelSectionStore.unpack_color_index(packed)
		var is_greedy: bool = is_greedy_cube_item(
			mesh_library,
			item,
			source,
			block_size,
			full_cube_cache
		)
		if is_greedy:
			full_opaque_cells[cell] = item
		if orientation == 0 and is_greedy:
			if not greedy_groups.has(item):
				greedy_groups[item] = {
					"item": item,
					"material": source.surface_get_material(0),
					"cells": [],
					"has_color": false,
				}
			if color_index >= 0:
				greedy_groups[item]["has_color"] = true
			greedy_groups[item]["cells"].append(cell)
			continue

		for surface in source.get_surface_count():
			var key := "%d:%d:%d" % [item, surface, color_index]
			if not groups.has(key):
				groups[key] = {
					"item": item,
					"surface": surface,
					"color": color_index,
					"cells": [],
				}
			groups[key]["cells"].append(cell)

	if (
		groups.is_empty()
		and greedy_groups.is_empty()
		and ctm_groups.is_empty()
		and cbm_cells.is_empty()
		and missing.is_empty()
	):
		return null

	var result := ArrayMesh.new()
	var fallback := StandardMaterial3D.new()
	fallback.albedo_color = Color(0.5, 0.46, 0.42)
	fallback.roughness = 1.0

	if not greedy_groups.is_empty():
		_append_greedy_cube_groups(
			result,
			store,
			block_size,
			greedy_groups,
			full_opaque_cells,
			fallback
		)

	for key: Variant in groups:
		var group: Dictionary = groups[key]
		var item: int = int(group["item"])
		var surface: int = int(group["surface"])
		var source: Mesh = mesh_library.get_item_mesh(item)
		var builder := SurfaceTool.new()
		builder.begin(Mesh.PRIMITIVE_TRIANGLES)

		var mesh_xform: Transform3D = mesh_library.get_item_mesh_transform(item)
		for cell: Vector3i in group["cells"]:
			var orientation: int = store.get_cell_orientation(cell)
			builder.append_from(
				source,
				surface,
				Transform3D(
					_basis_for(orientation, orientation_provider),
					Vector3(cell) * block_size
				) * mesh_xform
			)

		builder.commit(result)
		var material: Material = source.surface_get_material(surface)
		var group_color: int = int(group.get("color", -1))
		var no_tint: bool = material != null and bool(material.get_meta("no_cell_tint", false))
		if group_color >= 0 and not no_tint and material is BaseMaterial3D:
			var tinted := (material as BaseMaterial3D).duplicate() as BaseMaterial3D
			tinted.albedo_color = tinted.albedo_color * COLOR_PALETTE.color_at(group_color)
			material = tinted
		result.surface_set_material(
			result.get_surface_count() - 1,
			material if material != null else fallback
		)

	for key: Variant in ctm_groups:
		var ctm_group: Dictionary = ctm_groups[key]
		var item: int = int(ctm_group["item"])
		var builder := SurfaceTool.new()
		builder.begin(Mesh.PRIMITIVE_TRIANGLES)
		var face_count := 0

		for cell: Vector3i in ctm_group["cells"]:
			face_count += _append_ctm_block(
				builder,
				store,
				mesh_library,
				ctm_grid,
				block_size,
				cell,
				item
			)

		if face_count <= 0:
			continue

		builder.commit(result)
		var material: Material = ctm_group["material"]
		result.surface_set_material(
			result.get_surface_count() - 1,
			material if material != null else fallback
		)

	if not cbm_cells.is_empty() and ctm_grid != null:
		_append_cbm_cells(
			result,
			store,
			mesh_library,
			ctm_grid,
			block_size,
			orientation_provider,
			full_opaque_cells,
			cbm_cells
		)

	if not missing.is_empty():
		var box := BoxMesh.new()
		box.size = block_size * 0.92
		var builder := SurfaceTool.new()
		builder.begin(Mesh.PRIMITIVE_TRIANGLES)

		for cell: Vector3i in missing:
			builder.append_from(
				box,
				0,
				Transform3D(Basis.IDENTITY, Vector3(cell) * block_size)
			)

		builder.commit(result)
		result.surface_set_material(result.get_surface_count() - 1, fallback)

	return result


static func _basis_for(
	orientation: int,
	orientation_provider: Callable
) -> Basis:
	if orientation_provider.is_valid():
		var value: Variant = orientation_provider.call(orientation)
		if value is Basis:
			return value
	return Basis.IDENTITY


static func is_full_block_item(
	mesh_library: MeshLibrary,
	item: int
) -> bool:
	if item < 0 or mesh_library == null:
		return false
	var lower := String(mesh_library.get_item_name(item)).to_lower()
	return not (
		"slab" in lower
		or "stair" in lower
		or "panel" in lower
		or "overlay" in lower
		or "_bar_" in lower
		or lower.begins_with("bar_")
		or lower.begins_with("water")
		or lower.begins_with("navmarker")
	)


static func _append_cbm_cells(
	result: ArrayMesh,
	store: VoxelSectionStore,
	mesh_library: MeshLibrary,
	grid: NavGridMap,
	block_size: Vector3,
	orientation_provider: Callable,
	full_opaque_cells: Dictionary,
	cbm_cells: Array[Vector3i]
) -> void:
	var surface_builders: Dictionary = {}
	var surface_mats: Dictionary = {}

	for cell: Vector3i in cbm_cells:
		var packed: int = store.get_value(cell)
		var item: int = VoxelSectionStore.unpack_item(packed)
		var orientation: int = VoxelSectionStore.unpack_orientation(packed)
		var color_index: int = VoxelSectionStore.unpack_color_index(packed)
		var spec: Dictionary = grid.get_cbm_spec(item)
		var parts_map: Variant = spec.get("parts", {})
		if spec.is_empty() or not (parts_map is Dictionary):
			continue

		var kind := String(spec.get("kind", "none"))
		var selected_meshes: Array[Dictionary] = []

		match kind:
			"fence", "wall", "bar_connect":
				var px := _store_cbm_connects(store, mesh_library, grid, full_opaque_cells, cell + Vector3i(1, 0, 0), spec)
				var nx := _store_cbm_connects(store, mesh_library, grid, full_opaque_cells, cell + Vector3i(-1, 0, 0), spec)
				var pz := _store_cbm_connects(store, mesh_library, grid, full_opaque_cells, cell + Vector3i(0, 0, 1), spec)
				var nz := _store_cbm_connects(store, mesh_library, grid, full_opaque_cells, cell + Vector3i(0, 0, -1), spec)
				var mask := (1 if px else 0) | (2 if nx else 0) | (4 if pz else 0) | (8 if nz else 0)

				var is_straight := (mask == 3 or mask == 12)
				var post_spacing := maxi(0, int(spec.get("post_spacing", 0)))
				var cond_post := false
				if kind == "fence" or kind == "wall":
					if bool(spec.get("post_on_above", false)) and _store_cbm_has_non_same_group_block(store, grid, cell + Vector3i(0, 1, 0), spec):
						cond_post = true
					elif bool(spec.get("post_on_below", false)) and _store_cbm_has_non_same_group_block(store, grid, cell + Vector3i(0, -1, 0), spec):
						cond_post = true
					elif bool(spec.get("post_on_neighbor", false)) and (
						_store_cbm_has_non_same_group_block(store, grid, cell + Vector3i(1, 0, 0), spec)
						or _store_cbm_has_non_same_group_block(store, grid, cell + Vector3i(-1, 0, 0), spec)
						or _store_cbm_has_non_same_group_block(store, grid, cell + Vector3i(0, 0, 1), spec)
						or _store_cbm_has_non_same_group_block(store, grid, cell + Vector3i(0, 0, -1), spec)
					):
						cond_post = true

				var fence_no_post := false
				if kind == "fence":
					var has_post := true
					if post_spacing > 0 and is_straight and not cond_post:
						var axis_coord := cell.x if mask == 3 else cell.z
						has_post = (posmod(axis_coord, post_spacing + 1) == 0)
					fence_no_post = not has_post
					if has_post:
						var p := (parts_map as Dictionary).get("post") as Mesh
						if p != null:
							selected_meshes.append({"mesh": p, "basis": Basis.IDENTITY})
				elif kind == "wall":
					var has_tall_post := (not is_straight) or cond_post
					if not has_tall_post and post_spacing > 0:
						var axis_coord := cell.x if mask == 3 else cell.z
						has_tall_post = (posmod(axis_coord, post_spacing + 1) == 0)
					var post_key := "post_tall" if has_tall_post else "post_low"
					var p := (parts_map as Dictionary).get(post_key) as Mesh
					if p != null:
						selected_meshes.append({"mesh": p, "basis": Basis.IDENTITY})
				elif kind == "bar_connect":
					if mask != 3 and mask != 12:
						var p := (parts_map as Dictionary).get("post") as Mesh
						if p != null:
							selected_meshes.append({"mesh": p, "basis": Basis.IDENTITY})

				var arm_prefix := "arm_no_post_" if (kind == "fence" and fence_no_post) else "arm_"
				for dir_pair: Array in [[px, "+x"], [nx, "-x"], [pz, "+z"], [nz, "-z"]]:
					if bool(dir_pair[0]):
						var dkey := String(dir_pair[1])
						var arm_mesh: Variant = (parts_map as Dictionary).get(arm_prefix + dkey, (parts_map as Dictionary).get("arm_" + dkey))
						if arm_mesh is Mesh:
							selected_meshes.append({"mesh": arm_mesh, "basis": Basis.IDENTITY})

			"stairs_connect":
				var basis := _basis_for(orientation, orientation_provider)
				var p := (parts_map as Dictionary).get("straight") as Mesh
				if p != null:
					selected_meshes.append({"mesh": p, "basis": basis})

		var cell_pos := Vector3(cell) * block_size
		for entry: Dictionary in selected_meshes:
			var pmesh := entry["mesh"] as Mesh
			var pbasis: Basis = entry["basis"]
			if pmesh == null:
				continue
			for s_idx in pmesh.get_surface_count():
				var mat: Material = pmesh.surface_get_material(s_idx)
				var no_tint: bool = mat != null and bool(mat.get_meta("no_cell_tint", false))
				var eff_color: int = -1 if no_tint else color_index
				var mat_key := "%s:%d" % [str(mat.get_instance_id()) if mat != null else "null", eff_color]
				if not surface_builders.has(mat_key):
					var st := SurfaceTool.new()
					st.begin(Mesh.PRIMITIVE_TRIANGLES)
					surface_builders[mat_key] = st
					var out_mat: Material = mat
					if eff_color >= 0 and mat is BaseMaterial3D:
						var tinted := (mat as BaseMaterial3D).duplicate() as BaseMaterial3D
						tinted.albedo_color = tinted.albedo_color * COLOR_PALETTE.color_at(eff_color)
						out_mat = tinted
					surface_mats[mat_key] = out_mat
				var builder: SurfaceTool = surface_builders[mat_key]
				builder.append_from(pmesh, s_idx, Transform3D(pbasis, cell_pos))

	for mat_key: Variant in surface_builders:
		var builder: SurfaceTool = surface_builders[mat_key]
		builder.commit(result)
		var mat: Material = surface_mats[mat_key]
		if mat != null:
			result.surface_set_material(result.get_surface_count() - 1, mat)


static func _store_cbm_connects(
	store: VoxelSectionStore,
	mesh_library: MeshLibrary,
	grid: NavGridMap,
	full_opaque_cells: Dictionary,
	nb_cell: Vector3i,
	self_spec: Dictionary
) -> bool:
	var connect_non_group := bool(self_spec.get("connect_non_group", false))
	if connect_non_group and full_opaque_cells.has(nb_cell):
		return true
	var packed := store.get_value(nb_cell)
	if packed < 0:
		return false
	var nb_item := VoxelSectionStore.unpack_item(packed)
	if grid.is_cbm_item(nb_item):
		var nb_spec := grid.get_cbm_spec(nb_item)
		var g1 := String(self_spec.get("group", ""))
		var g2 := String(nb_spec.get("group", ""))
		if not g1.is_empty() or not g2.is_empty():
			return g1 == g2
		return String(self_spec.get("kind", "")) == String(nb_spec.get("kind", ""))
	return connect_non_group and is_full_block_item(mesh_library, nb_item)


static func _store_cbm_has_non_same_group_block(
	store: VoxelSectionStore,
	grid: NavGridMap,
	nb_cell: Vector3i,
	self_spec: Dictionary
) -> bool:
	var packed := store.get_value(nb_cell)
	if packed < 0:
		return false
	var nb_item := VoxelSectionStore.unpack_item(packed)
	if grid.is_cbm_item(nb_item):
		var nb_spec := grid.get_cbm_spec(nb_item)
		var g1 := String(self_spec.get("group", ""))
		var g2 := String(nb_spec.get("group", ""))
		if not g1.is_empty() and g1 == g2:
			return false
		if g1.is_empty() and String(self_spec.get("kind", "")) == String(nb_spec.get("kind", "")):
			return false
	return true


static func is_greedy_cube_item(
	mesh_library: MeshLibrary,
	item: int,
	source: Mesh,
	block_size: Vector3,
	cache: Dictionary
) -> bool:
	if cache.has(item):
		return bool(cache[item])

	var ok := false
	if (
		is_full_block_item(mesh_library, item)
		and source.get_surface_count() == 1
		and mesh_library.get_item_mesh_transform(item) == Transform3D.IDENTITY
		and source.get_aabb().size.is_equal_approx(block_size)
		and (source is BoxMesh or source.get_faces().size() == 36)
	):
		var mat: Material = source.surface_get_material(0)
		ok = true
		if mat is BaseMaterial3D:
			ok = (mat as BaseMaterial3D).transparency == BaseMaterial3D.TRANSPARENCY_DISABLED
	cache[item] = ok
	return ok


static func _append_greedy_cube_groups(
	result: ArrayMesh,
	store: VoxelSectionStore,
	block_size: Vector3,
	greedy_groups: Dictionary,
	full_opaque_cells: Dictionary,
	fallback: Material
) -> void:
	for item: Variant in greedy_groups:
		var group: Dictionary = greedy_groups[item]
		var item_cells: Array = group["cells"]
		if item_cells.is_empty():
			continue

		var min_c: Vector3i = item_cells[0]
		var max_c: Vector3i = item_cells[0]
		for cell: Vector3i in item_cells:
			min_c = min_c.min(cell)
			max_c = max_c.max(cell)
		var dims: Vector3i = max_c - min_c + Vector3i.ONE

		var masks: Dictionary = {}
		for cell: Vector3i in item_cells:
			var local: Vector3i = cell - min_c
			for direction_id: int in 6:
				if full_opaque_cells.has(cell + FACE_NORMALS[direction_id]):
					continue
				var axis: int = direction_id >> 1
				var u_axis: int = (axis + 1) % 3
				var v_axis: int = (axis + 2) % 3
				var key := Vector2i(direction_id, local[axis])
				var mask: PackedByteArray = masks.get(key, PackedByteArray())
				if mask.is_empty():
					mask.resize(dims[u_axis] * dims[v_axis])
					mask.fill(0)
					masks[key] = mask
				var cell_color: int = store.get_cell_color(cell)
				var mask_code: int = 1 if cell_color < 0 else (2 + clampi(cell_color, 0, 126))
				mask[local[u_axis] + local[v_axis] * dims[u_axis]] = mask_code

		if masks.is_empty():
			continue

		var has_color: bool = bool(group.get("has_color", false))
		var builder := SurfaceTool.new()
		builder.begin(Mesh.PRIMITIVE_TRIANGLES)
		var quad_count := 0

		for key: Vector2i in masks:
			var direction_id: int = key.x
			var slice: int = key.y
			var mask: PackedByteArray = masks[key]
			var axis: int = direction_id >> 1
			var face_sign: int = 1 if (direction_id & 1) == 1 else -1
			var u_axis: int = (axis + 1) % 3
			var v_axis: int = (axis + 2) % 3
			var u_dim: int = dims[u_axis]
			var v_dim: int = dims[v_axis]

			for v in v_dim:
				var u := 0
				while u < u_dim:
					var code: int = mask[u + v * u_dim]
					if code == 0:
						u += 1
						continue
					var width := 1
					while u + width < u_dim and mask[u + width + v * u_dim] == code:
						width += 1
					var height := 1
					var can_grow := true
					while can_grow and v + height < v_dim:
						for k in width:
							if mask[u + k + (v + height) * u_dim] != code:
								can_grow = false
								break
						if can_grow:
							height += 1
					for dv in height:
						for du in width:
							mask[u + du + (v + dv) * u_dim] = 0

					var quad_tint := (
						Color.WHITE
						if code <= 1
						else COLOR_PALETTE.color_at(code - 2)
					)

					var cell_low: Vector3i = min_c
					cell_low[axis] += slice
					cell_low[u_axis] += u
					cell_low[v_axis] += v

					var base: Vector3 = Vector3(cell_low) * block_size - block_size * 0.5
					base[axis] += block_size[axis] if face_sign > 0 else 0.0
					var p00: Vector3 = base
					var p10: Vector3 = p00
					p10[u_axis] += float(width) * block_size[u_axis]
					var p11: Vector3 = p10
					p11[v_axis] += float(height) * block_size[v_axis]
					var p01: Vector3 = p00
					p01[v_axis] += float(height) * block_size[v_axis]

					var normal := Vector3.ZERO
					normal[axis] = float(face_sign)
					var corners: Array[Vector3] = [p00, p10, p11, p01]
					var winding: Array = (
						[0, 2, 1, 0, 3, 2]
						if face_sign > 0
						else [0, 1, 2, 0, 2, 3]
					)
					for ci: int in winding:
						var corner: Vector3 = corners[ci]
						# Shift by +0.5*block_size into [0, 1] chunk-grid space so UVs
						# align identically with ChunkMesher._face_uv_static().
						var uv_pos: Vector3 = corner + block_size * 0.5
						var uv: Vector2
						match axis:
							0:
								uv = Vector2(
									-face_sign * uv_pos.z / block_size.z,
									-uv_pos.y / block_size.y
								)
							1:
								uv = Vector2(
									uv_pos.x / block_size.x,
									face_sign * uv_pos.z / block_size.z
								)
							_:
								uv = Vector2(
									face_sign * uv_pos.x / block_size.x,
									-uv_pos.y / block_size.y
								)
						builder.set_normal(normal)
						if has_color:
							builder.set_color(quad_tint)
						builder.set_uv(uv)
						builder.add_vertex(corner)
					quad_count += 1
					u += width

		if quad_count <= 0:
			continue

		builder.commit(result)
		var material: Material = group["material"]
		if has_color and material is BaseMaterial3D:
			var vc_mat := (material as BaseMaterial3D).duplicate() as BaseMaterial3D
			vc_mat.vertex_color_use_as_albedo = true
			material = vc_mat
		result.surface_set_material(
			result.get_surface_count() - 1,
			material if material != null else fallback
		)


static func _append_ctm_block(
	builder: SurfaceTool,
	store: VoxelSectionStore,
	mesh_library: MeshLibrary,
	ctm_grid: NavGridMap,
	block_size: Vector3,
	cell: Vector3i,
	item: int
) -> int:
	var base := String(ctm_grid.get_ctm_base(item))
	if base.is_empty():
		return 0

	var cell_color: int = store.get_cell_color(cell)
	var tint := Color.WHITE if cell_color < 0 else COLOR_PALETTE.color_at(cell_color)
	var cell_min: Vector3 = Vector3(cell) * block_size - block_size * 0.5
	var emitted := 0

	for direction_id in 6:
		var neighbor: Vector3i = cell + FACE_NORMALS[direction_id]
		if store.has_cell(neighbor) and is_full_block_item(mesh_library, store.get_cell_item(neighbor)):
			continue

		var axis: int = direction_id >> 1
		var face_sign: int = 1 if (direction_id & 1) == 1 else -1
		var dirs: Array[Vector3i] = ctm_face_dirs(axis, face_sign)
		var mask: int = ctm_mask_from_store(
			store,
			ctm_grid,
			cell,
			base,
			cell_color,
			dirs[0],
			dirs[1]
		)
		append_ctm_quad(
			builder,
			axis,
			face_sign,
			dirs[0],
			dirs[1],
			cell_min,
			block_size,
			mask,
			tint
		)
		emitted += 1

	return emitted


static func ctm_face_dirs(axis: int, face_sign: int) -> Array[Vector3i]:
	var u_dir: Vector3i
	var v_dir: Vector3i
	match axis:
		0:
			u_dir = Vector3i(0, 0, -face_sign)
			v_dir = Vector3i(0, -1, 0)
		1:
			u_dir = Vector3i(1, 0, 0)
			v_dir = Vector3i(0, 0, face_sign)
		_:
			u_dir = Vector3i(face_sign, 0, 0)
			v_dir = Vector3i(0, -1, 0)
	return [u_dir, v_dir]


static func ctm_mask_from_store(
	store: VoxelSectionStore,
	ctm_grid: NavGridMap,
	cell: Vector3i,
	base: String,
	color_index: int,
	u_dir: Vector3i,
	v_dir: Vector3i
) -> int:
	if base.is_empty():
		return 0

	var mask := 0
	var checks: Array = [
		[1, -v_dir],
		[2, u_dir],
		[4, v_dir],
		[8, -u_dir],
		[16, u_dir - v_dir],
		[32, u_dir + v_dir],
		[64, -u_dir + v_dir],
		[128, -u_dir - v_dir],
	]
	for check: Array in checks:
		var neighbor: Vector3i = cell + check[1]
		if not store.has_cell(neighbor):
			continue
		var packed: int = store.get_value(neighbor)
		var item: int = VoxelSectionStore.unpack_item(packed)
		var n_color: int = VoxelSectionStore.unpack_color_index(packed)
		if item >= 0 and ctm_grid.get_ctm_base(item) == base and n_color == color_index:
			mask |= int(check[0])
	return mask


static func append_ctm_quad(
	builder: SurfaceTool,
	axis: int,
	face_sign: int,
	u_dir: Vector3i,
	v_dir: Vector3i,
	cell_min: Vector3,
	block_size: Vector3,
	mask: int,
	tint: Color = Color.WHITE
) -> void:
	var u_axis: int = (axis + 1) % 3
	var v_axis: int = (axis + 2) % 3

	var p00: Vector3 = cell_min
	p00[axis] += block_size[axis] if face_sign > 0 else 0.0
	var p10: Vector3 = p00
	p10[u_axis] += block_size[u_axis]
	var p11: Vector3 = p10
	p11[v_axis] += block_size[v_axis]
	var p01: Vector3 = p00
	p01[v_axis] += block_size[v_axis]

	var normal := Vector3.ZERO
	normal[axis] = float(face_sign)

	var tile := Vector2(
		float(mask % CTM_ATLAS_GRID),
		float(floori(float(mask) / float(CTM_ATLAS_GRID)))
	)
	var u_vec := Vector3(u_dir)
	var v_vec := Vector3(v_dir)
	var u_extent: float = absf(u_vec.dot(block_size))
	var v_extent: float = absf(v_vec.dot(block_size))
	var u_base: float = minf(0.0, u_vec.dot(block_size))
	var v_base: float = minf(0.0, v_vec.dot(block_size))

	var corners: Array[Vector3] = [p00, p10, p11, p01]
	var winding: Array = (
		[0, 2, 1, 0, 3, 2]
		if face_sign > 0
		else [0, 1, 2, 0, 2, 3]
	)

	for corner_index: int in winding:
		var corner: Vector3 = corners[corner_index]
		var local: Vector3 = corner - cell_min
		var uv := Vector2(
			(local.dot(u_vec) - u_base) / u_extent,
			(local.dot(v_vec) - v_base) / v_extent
		)
		builder.set_normal(normal)
		builder.set_color(tint)
		builder.set_uv((tile + uv) / float(CTM_ATLAS_GRID))
		builder.add_vertex(corner)

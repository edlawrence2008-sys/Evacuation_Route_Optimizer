class_name VoxelLodBuilder
extends RefCounted

## Builds Voxy-style 3D cubic voxel LOD super-chunk meshes:
##   - LOD1: 2x2x2 downsampled voxels grouped into 2x2-chunk regions (16xYx16 coarse).
##   - LOD2: 4x4x4 downsampled voxels grouped into 4x4-chunk regions (16xYx16 coarse).
## All faces inside a super-chunk are 3D greedy-meshed into a single vertex-colored
## surface (1 MeshInstance3D / 1 draw call per region) on WorkerThreadPool.

const VoxelSectionStoreScript = preload("res://scripts/world/VoxelSectionStore.gd")

const FACE_NORMALS: Array[Vector3i] = [
	Vector3i(-1, 0, 0),
	Vector3i(1, 0, 0),
	Vector3i(0, -1, 0),
	Vector3i(0, 1, 0),
	Vector3i(0, 0, -1),
	Vector3i(0, 0, 1),
]

## Subtle directional shading so 3D cubic silhouettes read cleanly without AO.
const FACE_SHADE: Array[float] = [
	0.88, # -X
	0.88, # +X
	0.70, # -Y
	1.00, # +Y
	0.82, # -Z
	0.82, # +Z
]


class LodRegionJob:
	var region_key: Vector3i = Vector3i.ZERO
	var lod: int = 1
	var step: int = 2
	var span_chunks: int = 2
	var generation: int = 0
	var cell_size: Vector3 = Vector3.ONE
	var origin: Vector3i = Vector3i.ZERO
	var dims: Vector3i = Vector3i.ZERO
	var snap_origin: Vector3i = Vector3i.ZERO
	var snap_dims: Vector3i = Vector3i.ZERO
	var snap_slice: int = 0
	var snap_items: PackedInt32Array = PackedInt32Array()
	var item_colors: Dictionary = {}
	var item_opaque: Dictionary = {}
	var item_colors_array: PackedColorArray = PackedColorArray()
	var item_opaque_array: PackedByteArray = PackedByteArray()
	var palette_colors: PackedColorArray = PackedColorArray()
	var native_mesher: RefCounted = null
	var ocean_sea_level: int = -1000000
	var water_lod_item: int = -1
	var direct_generator: Resource = null
	var region_origin_chunk: Vector2i = Vector2i.ZERO
	var active_mask: PackedByteArray = PackedByteArray()
	var lod_chunks: Array[Vector2i] = []
	var precomputed_mips: Dictionary = {}
	var raw_chunk_sections: Dictionary = {}
	var lod_cache: RefCounted = null
	var cached_lod_chunks: Dictionary = {}
	var out_computed_mips1: Dictionary = {}
	var out_computed_mips2: Dictionary = {}
	var out_vertices: PackedVector3Array = PackedVector3Array()
	var out_normals: PackedVector3Array = PackedVector3Array()
	var out_colors: PackedColorArray = PackedColorArray()
	var out_indices: PackedInt32Array = PackedInt32Array()


static func create_lod_material() -> Material:
	var shader: Shader = load("res://shaders/lod_terrain.gdshader") as Shader
	if shader != null:
		var smat := ShaderMaterial.new()
		smat.shader = shader
		return smat
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.roughness = 0.92
	mat.metallic = 0.0
	mat.cull_mode = BaseMaterial3D.CULL_BACK
	return mat


## Extracts one representative albedo Color and structural-opacity flag per item
## from the MeshLibrary. Safe in headless mode and with compressed textures.
static func build_item_lod_meta(
	library: MeshLibrary,
	item_info: Dictionary
) -> Dictionary:
	var colors: Dictionary = {}
	var opaque_map: Dictionary = {}
	var colors_array := PackedColorArray()
	var opaque_array := PackedByteArray()
	if library == null:
		return {
			"colors": colors,
			"opaque": opaque_map,
			"colors_array": colors_array,
			"opaque_array": opaque_array,
		}

	var max_id: int = -1
	for id: int in library.get_item_list():
		max_id = maxi(max_id, id)
		var info: Dictionary = item_info.get(id, {})
		var is_opaque: bool = bool(info.get("opaque", false))
		var color := Color(0.75, 0.75, 0.75, 1.0)

		var mesh: Mesh = library.get_item_mesh(id)
		if mesh != null and mesh.get_surface_count() > 0:
			var mat: Material = mesh.surface_get_material(0)
			if mat is BaseMaterial3D:
				var base := mat as BaseMaterial3D
				if (
					not is_opaque
					and bool(info.get("cube", false))
					and base.transparency == BaseMaterial3D.TRANSPARENCY_DISABLED
				):
					is_opaque = true

				var tint: Color = base.albedo_color
				var tex_color := _sample_texture_average(base.albedo_texture)
				color = Color(
					tint.r * tex_color.r,
					tint.g * tex_color.g,
					tint.b * tex_color.b,
					1.0
				)
			elif mat is ShaderMaterial:
				var shader_mat := mat as ShaderMaterial
				var param_tint: Variant = shader_mat.get_shader_parameter("albedo_color")
				if param_tint is Color:
					var tc: Color = param_tint as Color
					color = Color(tc.r, tc.g, tc.b, 1.0)

		colors[id] = color
		opaque_map[id] = is_opaque

	if max_id >= 0:
		colors_array.resize(max_id + 1)
		colors_array.fill(Color(0.75, 0.75, 0.75, 1.0))
		opaque_array.resize(max_id + 1)
		opaque_array.fill(0)
		for id: int in colors:
			if id >= 0 and id <= max_id:
				colors_array[id] = colors[id]
				opaque_array[id] = 1 if bool(opaque_map.get(id, false)) else 0

	return {
		"colors": colors,
		"opaque": opaque_map,
		"colors_array": colors_array,
		"opaque_array": opaque_array,
	}


static func _sample_texture_average(tex: Texture2D) -> Color:
	if tex == null:
		return Color.WHITE
	var img: Image = tex.get_image()
	if img == null or img.is_empty():
		return Color.WHITE
	if img.is_compressed():
		if img.decompress() != OK:
			return Color.WHITE

	var w: int = img.get_width()
	var h: int = img.get_height()
	if w <= 0 or h <= 0:
		return Color.WHITE

	var r_sum: float = 0.0
	var g_sum: float = 0.0
	var b_sum: float = 0.0
	var samples: int = 0

	for sy: int in 4:
		var py: int = clampi(int((float(sy) + 0.5) * float(h) * 0.25), 0, h - 1)
		for sx: int in 4:
			var px: int = clampi(int((float(sx) + 0.5) * float(w) * 0.25), 0, w - 1)
			var px_col: Color = img.get_pixel(px, py)
			if px_col.a > 0.1:
				r_sum += px_col.r
				g_sum += px_col.g
				b_sum += px_col.b
				samples += 1

	if samples <= 0:
		return Color.WHITE
	return Color(r_sum / float(samples), g_sum / float(samples), b_sum / float(samples), 1.0)


## Downsamples a chunk's LOD0 block arrays into world coarse LOD1 coordinates
## (2x2x2 clusters). Prefers any opaque structural block; requires >= 2 filled
## sub-voxels when only non-opaque blocks are present so walls/floors hold shape
## while stray sparse foliage disappears cleanly.
static func downsample_chunk_lod1(
	cells: Array,
	items: Array,
	item_opaque: Dictionary,
	color_codes: PackedByteArray = PackedByteArray(),
	ocean_sea_level: int = -1000000,
	water_lod_item: int = -1
) -> Dictionary:
	var buckets: Dictionary = {}
	var has_colors: bool = color_codes.size() == items.size()
	for i: int in cells.size():
		var item: int = int(items[i])
		if item < 0:
			continue
		var color_code: int = int(color_codes[i]) if has_colors else 0
		var packed_item: int = ((color_code << 16) | (item & 0xFFFF)) if color_code > 0 else item
		var c: Vector3i = cells[i]
		var coarse := Vector3i(
			floori(float(c.x) * 0.5),
			floori(float(c.y) * 0.5),
			floori(float(c.z) * 0.5)
		)
		var list: Array = buckets.get(coarse, [])
		if list.is_empty():
			buckets[coarse] = list
		list.append(packed_item)

	var out: Dictionary = _resolve_buckets(buckets, item_opaque)
	if water_lod_item >= 0 and ocean_sea_level > -999999 and not out.is_empty():
		var sea_cy: int = floori(float(ocean_sea_level) * 0.5)
		var top_by_xz: Dictionary = {}
		for cpos: Vector3i in out:
			var xz := Vector2i(cpos.x, cpos.z)
			var prev: int = int(top_by_xz.get(xz, -1000000))
			if cpos.y > prev:
				top_by_xz[xz] = cpos.y
		for xz: Vector2i in top_by_xz:
			var top_cy: int = int(top_by_xz[xz])
			if top_cy < sea_cy:
				for cy: int in range(top_cy + 1, sea_cy + 1):
					out[Vector3i(xz.x, cy, xz.y)] = water_lod_item
	return out


## Hierarchically downsamples a chunk's LOD1 map into world coarse LOD2
## coordinates (2x2x2 of LOD1 = 4x4x4 of LOD0).
static func downsample_lod1_to_lod2(
	lod1_map: Dictionary,
	item_opaque: Dictionary
) -> Dictionary:
	var buckets: Dictionary = {}
	for coarse1: Vector3i in lod1_map:
		var item: int = int(lod1_map[coarse1])
		if item < 0:
			continue
		var coarse2 := Vector3i(
			floori(float(coarse1.x) * 0.5),
			floori(float(coarse1.y) * 0.5),
			floori(float(coarse1.z) * 0.5)
		)
		var list: Array = buckets.get(coarse2, [])
		if list.is_empty():
			buckets[coarse2] = list
		list.append(item)

	return _resolve_buckets(buckets, item_opaque)


static func _resolve_buckets(buckets: Dictionary, item_opaque: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for coarse: Vector3i in buckets:
		var list: Array = buckets[coarse]
		var winner: int = _pick_bucket_winner(list, item_opaque)
		if winner >= 0:
			out[coarse] = winner
	return out


static func _pick_bucket_winner(items: Array, item_opaque: Dictionary) -> int:
	var opaque_counts: Dictionary = {}
	var non_opaque_counts: Dictionary = {}
	var non_opaque_total: int = 0

	for raw_item: Variant in items:
		var packed: int = int(raw_item)
		var base_item: int = packed & 0xFFFF
		if bool(item_opaque.get(base_item, false)):
			opaque_counts[packed] = int(opaque_counts.get(packed, 0)) + 1
		else:
			non_opaque_counts[packed] = int(non_opaque_counts.get(packed, 0)) + 1
			non_opaque_total += 1

	if not opaque_counts.is_empty():
		return _most_frequent_id(opaque_counts)
	if non_opaque_total >= 2:
		return _most_frequent_id(non_opaque_counts)
	return -1


static func _most_frequent_id(counts: Dictionary) -> int:
	var best_id: int = -1
	var best_count: int = -1
	for raw_id: Variant in counts:
		var id: int = int(raw_id)
		var count: int = int(counts[raw_id])
		if count > best_count or (count == best_count and (best_id < 0 or id < best_id)):
			best_count = count
			best_id = id
	return best_id


static func _resolve_job_chunk_mip(
	job: LodRegionJob,
	chunk: Vector2i,
	local_cache: Dictionary
) -> Dictionary:
	if local_cache.has(chunk):
		return local_cache[chunk] as Dictionary

	if job.precomputed_mips.has(chunk):
		var pre: Dictionary = job.precomputed_mips[chunk]
		local_cache[chunk] = pre
		return pre

	var mip1: Dictionary = {}
	var mip2: Dictionary = {}
	var have_mip1: bool = false
	var have_mip2: bool = false

	if job.raw_chunk_sections.has(chunk):
		var sections: Dictionary = job.raw_chunk_sections[chunk]
		var cells: Array = []
		var values: Array = []
		var base_x: int = chunk.x * VoxelSectionStoreScript.SIZE
		var base_z: int = chunk.y * VoxelSectionStoreScript.SIZE
		for sy: int in sections:
			sections[sy].append_cells_and_values(cells, values, base_x, sy * VoxelSectionStoreScript.SIZE, base_z)
		if not cells.is_empty():
			var items: Array = []
			items.resize(cells.size())
			var color_codes := PackedByteArray()
			color_codes.resize(cells.size())
			for i in cells.size():
				var packed: int = int(values[i])
				items[i] = VoxelSectionStoreScript.unpack_item(packed)
				color_codes[i] = VoxelSectionStoreScript.unpack_color_code(packed)
			mip1 = downsample_chunk_lod1(
				cells,
				items,
				job.item_opaque,
				color_codes,
				job.ocean_sea_level,
				job.water_lod_item
			)
			have_mip1 = true
			job.out_computed_mips1[chunk] = mip1
			if job.lod == 2:
				mip2 = downsample_lod1_to_lod2(mip1, job.item_opaque)
				have_mip2 = true
				job.out_computed_mips2[chunk] = mip2
	elif job.lod_cache != null and job.cached_lod_chunks.has(chunk):
		var loaded: Dictionary = job.lod_cache.load_chunk_mips(chunk)
		mip1 = loaded.get("mip1", {})
		mip2 = loaded.get("mip2", {})
		have_mip1 = true
		have_mip2 = true
		job.out_computed_mips1[chunk] = mip1
		job.out_computed_mips2[chunk] = mip2

	var out: Dictionary = mip1 if job.lod == 1 else (mip2 if have_mip2 else (downsample_lod1_to_lod2(mip1, job.item_opaque) if have_mip1 else {}))
	local_cache[chunk] = out
	return out


static func _assemble_lod_region_snapshot(job: LodRegionJob) -> void:
	var step: int = job.step
	var span: int = job.span_chunks
	var coarse_per_chunk: int = int(VoxelSectionStoreScript.SIZE / float(step))
	var interior_xz: int = span * coarse_per_chunk

	var local_cache: Dictionary = {}
	var active_mips: Array[Dictionary] = []
	var y_min: int = 1 << 30
	var y_max: int = -(1 << 30)

	for chunk: Vector2i in job.lod_chunks:
		var mip: Dictionary = _resolve_job_chunk_mip(job, chunk, local_cache)
		if mip.is_empty():
			continue
		active_mips.append(mip)
		for cpos: Vector3i in mip:
			y_min = mini(y_min, cpos.y)
			y_max = maxi(y_max, cpos.y)

	if active_mips.is_empty() or y_min > y_max:
		return

	var origin := Vector3i(
		job.region_key.y * interior_xz,
		y_min,
		job.region_key.z * interior_xz
	)
	var dims := Vector3i(interior_xz, y_max - y_min + 1, interior_xz)
	var snap_origin: Vector3i = origin - Vector3i.ONE
	var snap_dims: Vector3i = dims + Vector3i(2, 2, 2)
	var snap_slice: int = snap_dims.x * snap_dims.z
	var total: int = snap_dims.x * snap_dims.y * snap_dims.z

	var snap_items := PackedInt32Array()
	snap_items.resize(total)
	snap_items.fill(-1)

	for mip: Dictionary in active_mips:
		for cpos: Vector3i in mip:
			var lx: int = cpos.x - snap_origin.x
			var ly: int = cpos.y - snap_origin.y
			var lz: int = cpos.z - snap_origin.z
			snap_items[lx + lz * snap_dims.x + ly * snap_slice] = int(mip[cpos])

	var end_x: int = origin.x + dims.x
	var end_z: int = origin.z + dims.z
	var x_borders: Array = [
		[origin.x - 1, 0],
		[end_x, snap_dims.x - 1],
	]
	for xb: Array in x_borders:
		var bx: int = int(xb[0])
		var slx: int = int(xb[1])
		var ncx: int = floori(float(bx) / float(coarse_per_chunk))
		for cz_off: int in span:
			var ncz: int = job.region_key.z * span + cz_off
			var n_mip: Dictionary = _resolve_job_chunk_mip(job, Vector2i(ncx, ncz), local_cache)
			for cpos: Vector3i in n_mip:
				if cpos.x != bx:
					continue
				var ly: int = cpos.y - snap_origin.y
				var lz: int = cpos.z - snap_origin.z
				if ly > 0 and ly < snap_dims.y - 1 and lz > 0 and lz < snap_dims.z - 1:
					snap_items[slx + lz * snap_dims.x + ly * snap_slice] = int(n_mip[cpos])

	var z_borders: Array = [
		[origin.z - 1, 0],
		[end_z, snap_dims.z - 1],
	]
	for zb: Array in z_borders:
		var bz: int = int(zb[0])
		var slz: int = int(zb[1])
		var ncz: int = floori(float(bz) / float(coarse_per_chunk))
		for cx_off: int in span:
			var ncx: int = job.region_key.y * span + cx_off
			var n_mip: Dictionary = _resolve_job_chunk_mip(job, Vector2i(ncx, ncz), local_cache)
			for cpos: Vector3i in n_mip:
				if cpos.z != bz:
					continue
				var ly: int = cpos.y - snap_origin.y
				var lx: int = cpos.x - snap_origin.x
				if ly > 0 and ly < snap_dims.y - 1 and lx > 0 and lx < snap_dims.x - 1:
					snap_items[lx + slz * snap_dims.x + ly * snap_slice] = int(n_mip[cpos])

	job.origin = origin
	job.dims = dims
	job.snap_origin = snap_origin
	job.snap_dims = snap_dims
	job.snap_slice = snap_slice
	job.snap_items = snap_items


static func _ensure_job_flat_meta(job: LodRegionJob) -> void:
	if not job.item_colors_array.is_empty() or job.item_colors.is_empty():
		return
	var max_id: int = -1
	for k: int in job.item_colors:
		max_id = maxi(max_id, k)
	for k: int in job.item_opaque:
		max_id = maxi(max_id, k)
	if max_id < 0:
		return
	var ca := PackedColorArray()
	ca.resize(max_id + 1)
	ca.fill(Color(0.75, 0.75, 0.75, 1.0))
	var oa := PackedByteArray()
	oa.resize(max_id + 1)
	oa.fill(0)
	for k: int in job.item_colors:
		if k >= 0 and k <= max_id:
			ca[k] = job.item_colors[k]
	for k: int in job.item_opaque:
		if k >= 0 and k <= max_id:
			oa[k] = 1 if bool(job.item_opaque[k]) else 0
	job.item_colors_array = ca
	job.item_opaque_array = oa


static func execute_region_job(job: LodRegionJob) -> void:
	if job == null:
		return

	if job.direct_generator != null and job.snap_items.is_empty():
		if (
			job.native_mesher != null
			and job.native_mesher.has_method("mesh_lod_columns")
			and job.direct_generator.has_method("sample_lod_region_columns")
		):
			var native_cols: Dictionary = job.direct_generator.sample_lod_region_columns(
				job.region_origin_chunk,
				job.span_chunks,
				job.step,
				job.active_mask
			)
			if native_cols.is_empty():
				return
			if String(native_cols.get("mode", "")) == "columns":
				_ensure_job_flat_meta(job)
				var mesh_res: Dictionary = job.native_mesher.call(
					"mesh_lod_columns",
					native_cols["col_top"],
					native_cols["col_bot"],
					native_cols["surf_items"],
					native_cols["sub_items"],
					int(native_cols["grid_span"]),
					native_cols["origin_xz"],
					job.step,
					job.cell_size,
					job.item_colors_array,
					job.item_opaque_array,
					job.palette_colors
				)
				if not mesh_res.is_empty():
					job.out_vertices = mesh_res["vertices"]
					job.out_normals = mesh_res["normals"]
					job.out_colors = mesh_res["colors"]
					job.out_indices = mesh_res["indices"]
				return

		var sampled: Dictionary = job.direct_generator.sample_lod_region_mip(
			job.region_origin_chunk,
			job.span_chunks,
			job.step,
			job.active_mask
		)
		if sampled.is_empty():
			return
		job.origin = sampled["origin"]
		job.dims = sampled["dims"]
		job.snap_origin = sampled["snap_origin"]
		job.snap_dims = sampled["snap_dims"]
		job.snap_slice = int(sampled["snap_slice"])
		job.snap_items = sampled["snap_items"]
	elif job.snap_items.is_empty() and not job.lod_chunks.is_empty():
		_assemble_lod_region_snapshot(job)

	if job.dims.x <= 0 or job.dims.y <= 0 or job.dims.z <= 0:
		return

	if job.native_mesher != null and job.native_mesher.has_method("mesh_lod_snapshot"):
		_ensure_job_flat_meta(job)
		var mesh_res: Dictionary = job.native_mesher.call(
			"mesh_lod_snapshot",
			job.snap_items,
			job.origin,
			job.dims,
			job.snap_dims,
			job.cell_size,
			job.step,
			job.item_colors_array,
			job.item_opaque_array,
			job.palette_colors
		)
		if not mesh_res.is_empty():
			job.out_vertices = mesh_res["vertices"]
			job.out_normals = mesh_res["normals"]
			job.out_colors = mesh_res["colors"]
			job.out_indices = mesh_res["indices"]
		return

	var snap_dx: int = job.snap_dims.x
	var snap_slice: int = job.snap_slice
	var snap_items: PackedInt32Array = job.snap_items
	var dims: Vector3i = job.dims
	var coarse_size: Vector3 = job.cell_size * float(job.step)
	var base_origin: Vector3 = Vector3(job.origin) * coarse_size

	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var cols := PackedColorArray()
	var inds := PackedInt32Array()

	for direction_id: int in 6:
		var axis: int = direction_id >> 1
		var face_sign: int = 1 if (direction_id & 1) == 1 else -1
		var u_axis: int = (axis + 1) % 3
		var v_axis: int = (axis + 2) % 3
		var slice_dim: int = dims[axis]
		var u_dim: int = dims[u_axis]
		var v_dim: int = dims[v_axis]
		var normal_step: Vector3i = FACE_NORMALS[direction_id]
		var shade: float = FACE_SHADE[direction_id]

		var normal := Vector3.ZERO
		normal[axis] = float(face_sign)

		var mask := PackedInt32Array()
		mask.resize(u_dim * v_dim)

		for slice: int in slice_dim:
			mask.fill(-1)
			var any_face: bool = false

			for v: int in v_dim:
				var row_offset: int = v * u_dim
				for u: int in u_dim:
					var lx: int = 0
					var ly: int = 0
					var lz: int = 0
					match axis:
						0:
							lx = slice
							ly = u
							lz = v
						1:
							ly = slice
							lz = u
							lx = v
						_:
							lz = slice
							lx = u
							ly = v

					# +1 converts interior local coords into 1-cell padded snapshot coords.
					var sidx: int = (lx + 1) + (lz + 1) * snap_dx + (ly + 1) * snap_slice
					var item: int = snap_items[sidx]
					if item < 0:
						continue

					var nidx: int = (
						(lx + 1 + normal_step.x)
						+ (lz + 1 + normal_step.z) * snap_dx
						+ (ly + 1 + normal_step.y) * snap_slice
					)
					var neighbor: int = snap_items[nidx]
					if not _lod_face_visible(job.item_opaque, item, neighbor):
						continue

					mask[row_offset + u] = item
					any_face = true

			if not any_face:
				continue

			for v: int in v_dim:
				var u: int = 0
				while u < u_dim:
					var item: int = mask[u + v * u_dim]
					if item < 0:
						u += 1
						continue

					var width: int = 1
					while u + width < u_dim and mask[u + width + v * u_dim] == item:
						width += 1

					var height: int = 1
					var can_grow: bool = true
					while can_grow and v + height < v_dim:
						var next_row: int = (v + height) * u_dim
						for k: int in width:
							if mask[u + k + next_row] != item:
								can_grow = false
								break
						if can_grow:
							height += 1

					for dv: int in height:
						var clear_row: int = (v + dv) * u_dim
						for du: int in width:
							mask[u + du + clear_row] = -1

					var base := base_origin
					base[axis] += (float(slice) + (1.0 if face_sign > 0 else 0.0)) * coarse_size[axis]
					base[u_axis] += float(u) * coarse_size[u_axis]
					base[v_axis] += float(v) * coarse_size[v_axis]

					var span_u: float = float(width) * coarse_size[u_axis]
					var span_v: float = float(height) * coarse_size[v_axis]

					var p00: Vector3 = base
					var p10: Vector3 = p00
					p10[u_axis] += span_u
					var p11: Vector3 = p10
					p11[v_axis] += span_v
					var p01: Vector3 = p00
					p01[v_axis] += span_v

					var base_item: int = item & 0xFFFF
					var color_code: int = (item >> 16) & 0x7F
					var raw_col: Color = job.item_colors.get(
						base_item, Color(0.75, 0.75, 0.75, 1.0)
					)
					if color_code > 0 and color_code - 1 < job.palette_colors.size():
						var tc: Color = job.palette_colors[color_code - 1]
						raw_col = Color(
							raw_col.r * tc.r,
							raw_col.g * tc.g,
							raw_col.b * tc.b,
							1.0
						)
					var shaded := Color(
						raw_col.r * shade,
						raw_col.g * shade,
						raw_col.b * shade,
						1.0
					)

					var first_idx: int = verts.size()
					verts.append(p00)
					verts.append(p10)
					verts.append(p11)
					verts.append(p01)
					norms.append(normal)
					norms.append(normal)
					norms.append(normal)
					norms.append(normal)
					cols.append(shaded)
					cols.append(shaded)
					cols.append(shaded)
					cols.append(shaded)

					if face_sign > 0:
						inds.append_array(PackedInt32Array([
							first_idx, first_idx + 2, first_idx + 1,
							first_idx, first_idx + 3, first_idx + 2,
						]))
					else:
						inds.append_array(PackedInt32Array([
							first_idx, first_idx + 1, first_idx + 2,
							first_idx, first_idx + 2, first_idx + 3,
						]))

					u += width

	job.out_vertices = verts
	job.out_normals = norms
	job.out_colors = cols
	job.out_indices = inds


static func _lod_face_visible(
	item_opaque: Dictionary,
	item: int,
	neighbor_item: int
) -> bool:
	if neighbor_item < 0:
		return true
	if bool(item_opaque.get(neighbor_item & 0xFFFF, false)):
		return false
	return neighbor_item != item

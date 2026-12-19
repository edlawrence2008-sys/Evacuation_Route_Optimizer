class_name VoxelHorizonRing
extends RefCounted

## Phase 4: Voxel Space 2-texture GPU far-horizon terrain ring.
##
## Bakes a rolling 256x256 2D Heightmap (R32F) + Color Map (RGBA8) off-thread
## via TerrainNative / HeightmapTerrainGenerator and renders kilometers of far
## horizon beyond LOD2/LOD3/LOD4 in 1 single draw call.

const HORIZON_SHADER := preload("res://shaders/voxel_space_horizon.gdshader")

const MAP_RES: int = 256
const TEXEL_BLOCKS: int = 16
const RECENTER_THRESHOLD_BLOCKS: float = 256.0
const RING_ANGULAR_SEGMENTS: int = 128
const RING_RADIAL_RINGS: int = 64

var _root: Node3D = null
var _mesh_instance: MeshInstance3D = null
var _material: ShaderMaterial = null
var _height_tex: ImageTexture = null
var _color_tex: ImageTexture = null

var _generator: Resource = null
var _native_gen: RefCounted = null
var _item_colors: Dictionary = {}
var _ocean_sea_level: int = -1000000
var _water_color: Color = Color(0.18, 0.42, 0.68, 1.0)
var _cell_size: Vector3 = Vector3.ONE

var _inner_radius: float = 256.0
var _outer_radius: float = 2400.0
var _bake_center_xz: Vector2 = Vector2(1e12, 1e12)
var _has_baked: bool = false
var _in_flight_task: int = -1
var _in_flight_job: HorizonBakeJob = null
var _generation: int = 0


class HorizonBakeJob:
	var generation: int = 0
	var origin_block_x: int = 0
	var origin_block_z: int = 0
	var step_blocks: int = TEXEL_BLOCKS
	var res: int = MAP_RES
	var cell_size: Vector3 = Vector3.ONE
	var generator: Resource = null
	var native_gen: RefCounted = null
	var item_colors: Dictionary = {}
	var ocean_sea_level: int = -1000000
	var water_color: Color = Color(0.18, 0.42, 0.68, 1.0)
	var out_height_img: Image = null
	var out_color_img: Image = null


func setup(
	parent: Node3D,
	generator: Resource,
	native_gen: RefCounted,
	item_colors: Dictionary,
	cell_size: Vector3,
	ocean_sea_level: int,
	water_color: Color,
	inner_radius: float,
	outer_radius: float
) -> void:
	_root = parent
	_generator = generator
	_native_gen = native_gen
	_item_colors = item_colors
	_cell_size = cell_size
	_ocean_sea_level = ocean_sea_level
	_water_color = water_color
	_inner_radius = maxf(inner_radius, 16.0)
	_outer_radius = maxf(outer_radius, _inner_radius + 256.0)

	if _material == null:
		_material = ShaderMaterial.new()
		_material.shader = HORIZON_SHADER

	if _mesh_instance == null or not is_instance_valid(_mesh_instance):
		_mesh_instance = MeshInstance3D.new()
		_mesh_instance.name = "VoxelHorizonRing"
		_mesh_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_mesh_instance.mesh = build_ring_mesh(_inner_radius, _outer_radius)
		_mesh_instance.material_override = _material
		_mesh_instance.custom_aabb = AABB(
			Vector3(-_outer_radius, -512.0, -_outer_radius),
			Vector3(_outer_radius * 2.0, 1024.0, _outer_radius * 2.0)
		)
		_mesh_instance.extra_cull_margin = 512.0
		_mesh_instance.visible = false
		if _root != null and is_instance_valid(_root):
			_root.add_child(_mesh_instance)

	_update_radii_uniforms()


func update_radii(inner_radius: float, outer_radius: float) -> void:
	var next_inner: float = maxf(inner_radius, 16.0)
	var next_outer: float = maxf(outer_radius, next_inner + 256.0)
	if absf(next_inner - _inner_radius) > 4.0 or absf(next_outer - _outer_radius) > 16.0:
		_inner_radius = next_inner
		_outer_radius = next_outer
		if _mesh_instance != null and is_instance_valid(_mesh_instance):
			_mesh_instance.mesh = build_ring_mesh(_inner_radius, _outer_radius)
			_mesh_instance.custom_aabb = AABB(
				Vector3(-_outer_radius, -512.0, -_outer_radius),
				Vector3(_outer_radius * 2.0, 1024.0, _outer_radius * 2.0)
			)
	_update_radii_uniforms()


func _update_radii_uniforms() -> void:
	if _material == null:
		return
	# Disable inner distance-discard fade: the horizon ring sits behind LOD1..LOD4
	# via depth_bias/height_bias so it acts as a seamless backdrop behind any
	# still-streaming outer LOD chunks instead of revealing sky.
	_material.set_shader_parameter(&"inner_fade_start", 0.0)
	_material.set_shader_parameter(&"inner_fade_end", 0.0)
	_material.set_shader_parameter(&"outer_fade_start", _outer_radius * 0.85)
	_material.set_shader_parameter(&"outer_fade_end", _outer_radius)
	_material.set_shader_parameter(&"texel_world_size", float(TEXEL_BLOCKS) * _cell_size.x)
	_material.set_shader_parameter(&"map_world_size", float(MAP_RES * TEXEL_BLOCKS) * _cell_size.x)


func set_atmosphere(
	sun_dir: Vector3,
	sky_col: Color,
	sun_col: Color,
	fog_start: float,
	fog_end: float,
	fog_strength: float
) -> void:
	if _material == null:
		return
	_material.set_shader_parameter(&"sun_direction", sun_dir)
	_material.set_shader_parameter(&"sky_fog_color", sky_col)
	_material.set_shader_parameter(&"sun_fog_color", sun_col)
	_material.set_shader_parameter(&"fog_start", fog_start)
	_material.set_shader_parameter(&"fog_end", maxf(fog_start + 1.0, fog_end))
	# Horizon shader uses fog_disabled (to avoid compressed-DEPTH fog issues),
	# so map any active WorldEnvironment fog to full 1.0 opacity at fog_end.
	_material.set_shader_parameter(&"fog_strength", 1.0 if fog_strength > 0.001 else 0.0)


func set_near_drop(drop_meters: float, drop_radius: float) -> void:
	if _material == null:
		return
	_material.set_shader_parameter(&"near_drop_meters", maxf(0.0, drop_meters))
	_material.set_shader_parameter(&"near_drop_radius", maxf(16.0, drop_radius))


func update_center(view_chunk: Vector2i, threaded: bool = true) -> void:
	if _generator == null or _mesh_instance == null or not is_instance_valid(_mesh_instance):
		return
	var center_block_x: float = float(view_chunk.x * 16 + 8)
	var center_block_z: float = float(view_chunk.y * 16 + 8)
	var center_world_x: float = center_block_x * _cell_size.x
	var center_world_z: float = center_block_z * _cell_size.z
	# Snap ring translation to TEXEL_BLOCKS so vertices never shimmer across texels.
	var snap_world: float = float(TEXEL_BLOCKS) * _cell_size.x
	_mesh_instance.position = Vector3(
		floorf(center_world_x / snap_world) * snap_world,
		0.0,
		floorf(center_world_z / snap_world) * snap_world
	)

	var dist_blocks: float = Vector2(center_block_x, center_block_z).distance_to(_bake_center_xz)
	if not _has_baked or dist_blocks >= RECENTER_THRESHOLD_BLOCKS:
		_request_bake(int(floorf(center_block_x)), int(floorf(center_block_z)), threaded)


func poll() -> void:
	if _in_flight_task < 0:
		return
	if not WorkerThreadPool.is_task_completed(_in_flight_task):
		return
	WorkerThreadPool.wait_for_task_completion(_in_flight_task)
	_in_flight_task = -1
	var job := _in_flight_job
	_in_flight_job = null
	if job != null and job.generation == _generation:
		_commit_bake(job)


func _request_bake(center_block_x: int, center_block_z: int, threaded: bool) -> void:
	if _in_flight_task >= 0:
		return
	_generation += 1
	var half_blocks: int = (MAP_RES * TEXEL_BLOCKS) >> 1
	var origin_x: int = int(floori(float(center_block_x - half_blocks) / float(TEXEL_BLOCKS))) * TEXEL_BLOCKS
	var origin_z: int = int(floori(float(center_block_z - half_blocks) / float(TEXEL_BLOCKS))) * TEXEL_BLOCKS

	var job := HorizonBakeJob.new()
	job.generation = _generation
	job.origin_block_x = origin_x
	job.origin_block_z = origin_z
	job.step_blocks = TEXEL_BLOCKS
	job.res = MAP_RES
	job.cell_size = _cell_size
	job.generator = _generator
	job.native_gen = _native_gen
	job.item_colors = _item_colors
	job.ocean_sea_level = _ocean_sea_level
	job.water_color = _water_color

	_bake_center_xz = Vector2(float(center_block_x), float(center_block_z))
	if threaded:
		_in_flight_job = job
		_in_flight_task = WorkerThreadPool.add_task(_execute_bake.bind(job))
	else:
		_execute_bake(job)
		_commit_bake(job)


static func _execute_bake(job: HorizonBakeJob) -> void:
	var gen: Object = job.generator
	if gen == null:
		return
	# Unwrap WorldRecipe if passed a recipe wrapper
	if gen.get("generator") is Object and gen.get("generator") != null:
		gen = gen.get("generator") as Object

	var res: int = job.res
	var step: int = job.step_blocks
	var heights := PackedInt32Array()
	var surf_items := PackedInt32Array()

	# Prefer the generator's own LOD column sampler (works for both Tectonic and
	# Heightmap generators and returns exact biome/elevation surface item IDs).
	if gen.has_method(&"sample_lod_region_columns"):
		var origin_chunk := Vector2i(
			int(floori(float(job.origin_block_x) / 16.0)),
			int(floori(float(job.origin_block_z) / 16.0))
		)
		var cols: Dictionary = gen.call(
			&"sample_lod_region_columns",
			origin_chunk,
			res,
			step,
			PackedByteArray()
		)
		if not cols.is_empty() and String(cols.get("mode", "")) == "columns":
			var padded_span: int = int(cols.get("grid_span", 0))
			var col_top: PackedInt32Array = cols.get("col_top", PackedInt32Array())
			var world_h: PackedInt32Array = cols.get("world_heights", PackedInt32Array())
			var col_surf: PackedInt32Array = cols.get("surf_items", PackedInt32Array())
			var use_world_h: bool = world_h.size() >= padded_span * padded_span
			if padded_span >= res + 2 and (use_world_h or col_top.size() >= padded_span * padded_span):
				heights.resize(res * res)
				surf_items.resize(res * res)
				var has_surf: bool = col_surf.size() >= padded_span * padded_span
				for iz in res:
					var src_row: int = (iz + 1) * padded_span + 1
					var dst_row: int = iz * res
					for ix in res:
						# col_top is quantized in coarse `step` units; prefer exact
						# world-block `world_heights` so mountains are never squashed 16x.
						heights[dst_row + ix] = (
							world_h[src_row + ix]
							if use_world_h
							else col_top[src_row + ix] * step
						)
						surf_items[dst_row + ix] = col_surf[src_row + ix] if has_surf else -1

	if heights.is_empty() and (
		job.native_gen != null
		and job.native_gen.has_method(&"generate_stepped_heights")
		and gen.get("noise_seed") != null
		and gen.get("amplitude") != null
		and gen.get("scale") != null
	):
		heights = job.native_gen.generate_stepped_heights(
			job.origin_block_x,
			job.origin_block_z,
			res,
			step,
			int(gen.get("noise_seed")),
			int(gen.get("base_height")),
			float(gen.get("amplitude")),
			float(gen.get("scale")),
			int(gen.get("octaves")),
			float(gen.get("persistence")),
			float(gen.get("lacunarity")),
			float(gen.get("ridge_amount")),
			float(gen.get("warp_strength")),
			float(gen.get("mountain_boost")),
			int(gen.get("terrace_steps")),
			bool(gen.get("enforce_walkable_slope"))
		)
	elif heights.is_empty() and gen.has_method(&"sample_column_height"):
		heights.resize(res * res)
		for iz in res:
			var wz: int = job.origin_block_z + iz * step
			var row: int = iz * res
			for ix in res:
				var wx: int = job.origin_block_x + ix * step
				heights[row + ix] = int(gen.call(&"sample_column_height", wx, wz))
	elif heights.is_empty():
		return

	if heights.size() < res * res:
		return

	var base_item: int = int(gen.get("surface_item")) if gen.get("surface_item") != null else 44
	var base_col: Color = job.item_colors.get(base_item, Color(0.42, 0.56, 0.34, 1.0))
	var base_h: float = float(gen.get("base_height")) if gen.get("base_height") != null else 0.0
	var amp: float = maxf(float(gen.get("amplitude")) if gen.get("amplitude") != null else 12.0, 1.0)
	var low_col := Color(base_col.r * 0.85, base_col.g * 0.88, base_col.b * 0.78, 1.0)
	var rock_col := Color(0.46, 0.45, 0.43, 1.0)
	var peak_col := Color(0.62, 0.64, 0.60, 1.0)

	var h_bytes := PackedByteArray()
	h_bytes.resize(res * res * 4)
	var c_bytes := PackedByteArray()
	c_bytes.resize(res * res * 4)

	var sea: int = job.ocean_sea_level
	var water_r: int = clampi(int(roundf(job.water_color.r * 255.0)), 0, 255)
	var water_g: int = clampi(int(roundf(job.water_color.g * 255.0)), 0, 255)
	var water_b: int = clampi(int(roundf(job.water_color.b * 255.0)), 0, 255)
	var cy_scale: float = job.cell_size.y
	var has_surf_items: bool = surf_items.size() == res * res

	for idx in (res * res):
		var h_i: int = heights[idx]
		var out_h: float
		var col: Color
		if sea > -999999 and h_i < sea:
			out_h = float(sea) * cy_scale
			h_bytes.encode_float(idx * 4, out_h)
			var c_off: int = idx * 4
			c_bytes[c_off + 0] = water_r
			c_bytes[c_off + 1] = water_g
			c_bytes[c_off + 2] = water_b
			c_bytes[c_off + 3] = 255
		else:
			out_h = float(h_i) * cy_scale
			h_bytes.encode_float(idx * 4, out_h)
			var s_item: int = surf_items[idx] if has_surf_items else -1
			if s_item >= 0 and job.item_colors.has(s_item):
				col = job.item_colors[s_item]
			else:
				var norm_h: float = clampf((float(h_i) - base_h) / amp, -0.5, 1.5)
				if norm_h < 0.0:
					col = low_col
				elif norm_h < 0.55:
					col = base_col
				elif norm_h < 0.95:
					col = base_col.lerp(rock_col, (norm_h - 0.55) / 0.40)
				else:
					col = rock_col.lerp(peak_col, clampf((norm_h - 0.95) / 0.55, 0.0, 1.0))
			var c_off: int = idx * 4
			c_bytes[c_off + 0] = clampi(int(roundf(col.r * 255.0)), 0, 255)
			c_bytes[c_off + 1] = clampi(int(roundf(col.g * 255.0)), 0, 255)
			c_bytes[c_off + 2] = clampi(int(roundf(col.b * 255.0)), 0, 255)
			c_bytes[c_off + 3] = 255

	job.out_height_img = Image.create_from_data(res, res, false, Image.FORMAT_RF, h_bytes)
	job.out_color_img = Image.create_from_data(res, res, false, Image.FORMAT_RGBA8, c_bytes)


func _commit_bake(job: HorizonBakeJob) -> void:
	if job.out_height_img == null or job.out_color_img == null or _material == null:
		return
	if _height_tex == null:
		_height_tex = ImageTexture.create_from_image(job.out_height_img)
		_color_tex = ImageTexture.create_from_image(job.out_color_img)
	else:
		_height_tex.update(job.out_height_img)
		_color_tex.update(job.out_color_img)

	_material.set_shader_parameter(&"height_tex", _height_tex)
	_material.set_shader_parameter(&"color_tex", _color_tex)
	_material.set_shader_parameter(
		&"map_origin_xz",
		Vector2(float(job.origin_block_x) * _cell_size.x, float(job.origin_block_z) * _cell_size.z)
	)
	_has_baked = true
	if _mesh_instance != null and is_instance_valid(_mesh_instance):
		_mesh_instance.visible = true


static func build_ring_mesh(inner_radius: float, outer_radius: float) -> ArrayMesh:
	var segs: int = RING_ANGULAR_SEGMENTS
	var rings: int = RING_RADIAL_RINGS
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var inds := PackedInt32Array()

	var ring_vert_count: int = (rings + 1) * segs
	var center_idx: int = ring_vert_count
	verts.resize(ring_vert_count + 1)
	norms.resize(ring_vert_count + 1)

	var ratio: float = outer_radius / maxf(inner_radius, 1.0)
	for r_i in range(rings + 1):
		var t: float = float(r_i) / float(rings)
		var rad: float = inner_radius * pow(ratio, t)
		var row: int = r_i * segs
		for s_i in segs:
			var angle: float = (TAU * float(s_i)) / float(segs)
			verts[row + s_i] = Vector3(cos(angle) * rad, 0.0, sin(angle) * rad)
			norms[row + s_i] = Vector3.UP

	# Cap the center (0..inner_radius) so the horizon mesh forms a continuous
	# full disc under all real chunks and LODs with zero central sky hole.
	verts[center_idx] = Vector3.ZERO
	norms[center_idx] = Vector3.UP

	inds.resize(rings * segs * 6 + segs * 3)
	var write_i: int = 0
	for s_i in segs:
		var s_next: int = (s_i + 1) % segs
		inds[write_i + 0] = center_idx
		inds[write_i + 1] = s_i
		inds[write_i + 2] = s_next
		write_i += 3
	for r_i in rings:
		var r0: int = r_i * segs
		var r1: int = (r_i + 1) * segs
		for s_i in segs:
			var s_next: int = (s_i + 1) % segs
			var a: int = r0 + s_i
			var b: int = r1 + s_i
			var c: int = r1 + s_next
			var d: int = r0 + s_next
			# Godot front faces are clockwise when viewed from +Y:
			# a=(r0,ang) -> b=(r1,ang) -> c=(r1,ang+da) faces +Y upward.
			inds[write_i + 0] = a
			inds[write_i + 1] = b
			inds[write_i + 2] = c
			inds[write_i + 3] = a
			inds[write_i + 4] = c
			inds[write_i + 5] = d
			write_i += 6

	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = norms
	arrays[Mesh.ARRAY_INDEX] = inds

	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


func cleanup() -> void:
	_generation += 1
	if _in_flight_task >= 0:
		WorkerThreadPool.wait_for_task_completion(_in_flight_task)
		_in_flight_task = -1
	_in_flight_job = null
	if _mesh_instance != null and is_instance_valid(_mesh_instance):
		_mesh_instance.queue_free()
	_mesh_instance = null
	_height_tex = null
	_color_tex = null
	_has_baked = false

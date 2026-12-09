class_name BlockBreakParticles
extends Node3D

## Spawns Minecraft-style block breaking debris: a 4x4x4 3D grid of 64
## billboarded particles forming a cube where the broken block was, where each
## particle samples a random 4x4 texel patch of the block's texture.
##
## Particles are batched per texture into MultiMeshInstance3Ds (one draw call
## per active texture) and collide directly against NavGridMap's voxel grid so
## collision stays exact and instant even when ChunkMesher uses greedy meshing.

const PARTICLE_SHADER := preload("res://shaders/block_break_particles.gdshader")
const COLOR_PALETTE := preload("res://scripts/color_palette_db.gd")

## 4x4x4 grid = 64 particles forming a cube in the broken block's cell.
const GRID_DIM: int = 4
const PARTICLES_PER_BLOCK: int = GRID_DIM * GRID_DIM * GRID_DIM
## Patch size in texels sampled from the block's face texture.
const PATCH_TEXELS: int = 4
## Connected-texture atlases are 16x16 tiles (see ConnectedTextureBuilder).
const CTM_ATLAS_GRID: int = 16

## Caps to keep mass-clear brushes and explosions smooth.
const MAX_TOTAL_PARTICLES: int = 1536
const MAX_BLOCKS_PER_BURST: int = 16
const INITIAL_BUCKET_CAPACITY: int = 128

## Physics tuning (in NavGridMap local units, typically metres).
const GRAVITY: float = 16.0
const BOUNCE: float = 0.25
const REST_SPEED_Y: float = 0.35
const GROUND_FRICTION: float = 0.65
const AIR_DRAG_60HZ: float = 0.985
const MIN_LIFETIME: float = 0.55
const MAX_LIFETIME: float = 0.95
const SHRINK_START_FRAC: float = 0.72
const MIN_PARTICLE_SCALE: float = 0.14
const MAX_PARTICLE_SCALE: float = 0.21

## Optional per-item vertical solid bounds (0 = full cube, 1 = bottom half, 2 = top half).
const SHAPE_FULL: int = 0
const SHAPE_SLAB_BOTTOM: int = 1
const SHAPE_SLAB_TOP: int = 2

var _grid: NavGridMap = null
var _quad_mesh: QuadMesh = null
var _fallback_texture: ImageTexture = null
var _rng := RandomNumberGenerator.new()

## Texture instance_id -> TextureBucket
var _buckets: Dictionary = {}
## Item id -> cached visual info { texture, albedo_color, uv_region, face_size }
var _item_visual_cache: Dictionary = {}
## Item id -> SHAPE_* for lightweight slab collision.
var _item_shape_cache: Dictionary = {}
var _total_active: int = 0


class TextureBucket:
	var node: MultiMeshInstance3D
	var mm: MultiMesh
	var capacity: int = 0
	var count: int = 0
	var pos: PackedVector3Array = PackedVector3Array()
	var vel: PackedVector3Array = PackedVector3Array()
	var age: PackedFloat32Array = PackedFloat32Array()
	var life: PackedFloat32Array = PackedFloat32Array()
	var size: PackedFloat32Array = PackedFloat32Array()
	var uv_rect: PackedColorArray = PackedColorArray()
	var tint: PackedColorArray = PackedColorArray()


func setup(grid: NavGridMap) -> void:
	_grid = grid
	transform = grid.transform
	_rng.randomize()

	_quad_mesh = QuadMesh.new()
	_quad_mesh.size = Vector2.ONE

	var img := Image.create(16, 16, false, Image.FORMAT_RGBA8)
	img.fill(Color.WHITE)
	_fallback_texture = ImageTexture.create_from_image(img)

	set_process(false)


## Spawns a 4x4x4 cube of break particles for a single broken block cell.
func spawn_block(cell: Vector3i, item: int, color_index: int = -1) -> void:
	if _grid == null or item == GridMap.INVALID_CELL_ITEM:
		return
	if _grid.is_nav_marker_item(item):
		return
	if _total_active + PARTICLES_PER_BLOCK > MAX_TOTAL_PARTICLES:
		return

	var visual := _get_item_visual(item)
	var tex: Texture2D = visual["texture"]
	var uv_region: Rect2 = visual["uv_region"]
	var face_size: Vector2i = visual["face_size"]
	var tint_color: Color = visual["albedo_color"]
	if color_index >= 0:
		tint_color = tint_color * COLOR_PALETTE.color_at(color_index)

	var bucket := _get_or_create_bucket(tex)
	_ensure_bucket_capacity(bucket, bucket.count + PARTICLES_PER_BLOCK)

	var cs: Vector3 = _grid.cell_size
	var cell_center: Vector3 = _grid.map_to_local(cell)
	var base_scale: float = minf(cs.x, minf(cs.y, cs.z))

	var fw: int = maxi(face_size.x, 1)
	var fh: int = maxi(face_size.y, 1)
	var pw: int = mini(PATCH_TEXELS, fw)
	var ph: int = mini(PATCH_TEXELS, fh)
	var max_px: int = maxi(0, fw - pw)
	var max_py: int = maxi(0, fh - ph)
	var patch_u: float = (float(pw) / float(fw)) * uv_region.size.x
	var patch_v: float = (float(ph) / float(fh)) * uv_region.size.y

	var inv_dim: float = 1.0 / float(GRID_DIM)

	for ix in GRID_DIM:
		for iy in GRID_DIM:
			for iz in GRID_DIM:
				var idx: int = bucket.count
				bucket.count += 1
				_total_active += 1

				var grid_frac := Vector3(
					(float(ix) + 0.5) * inv_dim - 0.5,
					(float(iy) + 0.5) * inv_dim - 0.5,
					(float(iz) + 0.5) * inv_dim - 0.5
				)
				var local_offset: Vector3 = grid_frac * cs
				var spawn_pos: Vector3 = cell_center + local_offset

				var outward: Vector3 = (
					local_offset.normalized()
					if local_offset.length_squared() > 0.0001
					else Vector3.UP
				)
				var speed: float = _rng.randf_range(0.8, 2.2)
				var v := Vector3(
					outward.x * speed + _rng.randf_range(-0.55, 0.55),
					outward.y * speed * 0.7 + _rng.randf_range(0.9, 2.5),
					outward.z * speed + _rng.randf_range(-0.55, 0.55)
				)

				var px: int = _rng.randi_range(0, max_px) if max_px > 0 else 0
				var py: int = _rng.randi_range(0, max_py) if max_py > 0 else 0
				var u0: float = uv_region.position.x + (float(px) / float(fw)) * uv_region.size.x
				var v0: float = uv_region.position.y + (float(py) / float(fh)) * uv_region.size.y

				var p_size: float = base_scale * _rng.randf_range(MIN_PARTICLE_SCALE, MAX_PARTICLE_SCALE)
				var p_life: float = _rng.randf_range(MIN_LIFETIME, MAX_LIFETIME)

				bucket.pos[idx] = spawn_pos
				bucket.vel[idx] = v
				bucket.age[idx] = 0.0
				bucket.life[idx] = p_life
				bucket.size[idx] = p_size
				bucket.uv_rect[idx] = Color(u0, v0, patch_u, patch_v)
				bucket.tint[idx] = tint_color

				# Populate initial GPU instance data immediately so the burst is
				# visible on the very first frame.
				bucket.mm.set_instance_transform(
					idx,
					Transform3D(Basis.IDENTITY.scaled(Vector3.ONE * p_size), spawn_pos)
				)
				bucket.mm.set_instance_custom_data(idx, bucket.uv_rect[idx])
				bucket.mm.set_instance_color(idx, tint_color)

	bucket.mm.visible_instance_count = bucket.count
	bucket.node.visible = true
	set_process(true)


## Spawns particles for a batch of removed cells (`{cell, item, color}`).
## Caps the number of blocks spawned in one burst so large clears/explosions
## stay responsive.
func spawn_blocks(entries: Array[Dictionary]) -> void:
	if entries.is_empty() or _grid == null:
		return

	var count: int = entries.size()
	if count <= MAX_BLOCKS_PER_BURST:
		for entry: Dictionary in entries:
			spawn_block(
				entry["cell"] as Vector3i,
				int(entry["item"]),
				int(entry.get("color", -1))
			)
		return

	# Uniformly stride across the batch so large clears still show debris across
	# the whole affected volume without exceeding the per-burst budget.
	var stride: float = float(count) / float(MAX_BLOCKS_PER_BURST)
	for i in MAX_BLOCKS_PER_BURST:
		var idx: int = mini(int(floor(float(i) * stride)), count - 1)
		var entry: Dictionary = entries[idx]
		spawn_block(
			entry["cell"] as Vector3i,
			int(entry["item"]),
			int(entry.get("color", -1))
		)


func get_active_particle_count() -> int:
	return _total_active


## Read-only snapshot of active particles for headless tests and debugging
## (Godot's headless DummyRenderer does not retain MultiMesh readback buffers).
func get_active_particles_snapshot() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for tex_id: Variant in _buckets:
		var bucket: TextureBucket = _buckets[tex_id]
		for i in bucket.count:
			result.append({
				"pos": bucket.pos[i],
				"vel": bucket.vel[i],
				"uv_rect": bucket.uv_rect[i],
				"tint": bucket.tint[i],
				"size": bucket.size[i],
			})
	return result


func clear_cache() -> void:
	_item_visual_cache.clear()
	_item_shape_cache.clear()


func _process(delta: float) -> void:
	step(delta)


## Advances all active particles by `delta` seconds and resolves voxel collision.
## Public so headless tests can step the simulation deterministically.
func step(delta: float) -> void:
	if _total_active <= 0 or _grid == null:
		set_process(false)
		return

	var dt: float = clampf(delta, 0.0, 0.05)
	if dt <= 0.0:
		return

	var cs: Vector3 = _grid.cell_size
	var air_drag: float = pow(AIR_DRAG_60HZ, dt * 60.0)

	for tex_id: Variant in _buckets:
		var bucket: TextureBucket = _buckets[tex_id]
		if bucket.count <= 0:
			continue

		var i: int = 0
		while i < bucket.count:
			var a: float = bucket.age[i] + dt
			var l: float = bucket.life[i]
			if a >= l:
				# Swap-and-pop removal keeps arrays packed in O(1).
				var last: int = bucket.count - 1
				bucket.count = last
				_total_active -= 1
				if i < last:
					bucket.pos[i] = bucket.pos[last]
					bucket.vel[i] = bucket.vel[last]
					bucket.age[i] = bucket.age[last]
					bucket.life[i] = bucket.life[last]
					bucket.size[i] = bucket.size[last]
					bucket.uv_rect[i] = bucket.uv_rect[last]
					bucket.tint[i] = bucket.tint[last]
				continue

			bucket.age[i] = a

			var p: Vector3 = bucket.pos[i]
			var v: Vector3 = bucket.vel[i]
			var s: float = bucket.size[i]
			var r: float = s * 0.5

			# Gravity and air drag.
			v.y -= GRAVITY * dt
			v *= air_drag

			# Axis-separated collision against NavGridMap's voxel grid.
			# X axis
			var nx: float = p.x + v.x * dt
			if absf(v.x) > 0.0001:
				var probe_x: float = nx + (r if v.x > 0.0 else -r)
				if _is_solid_at(Vector3(probe_x, p.y, p.z), cs):
					var hit_cell := _grid.local_to_map(Vector3(probe_x, p.y, p.z))
					var c_center := _grid.map_to_local(hit_cell)
					if v.x > 0.0:
						nx = c_center.x - cs.x * 0.5 - r - 0.001
					else:
						nx = c_center.x + cs.x * 0.5 + r + 0.001
					v.x = -v.x * BOUNCE
			p.x = nx

			# Y axis
			var ny: float = p.y + v.y * dt
			if absf(v.y) > 0.0001:
				var probe_y: float = ny + (r if v.y > 0.0 else -r)
				if _is_solid_at(Vector3(p.x, probe_y, p.z), cs):
					var hit_cell := _grid.local_to_map(Vector3(p.x, probe_y, p.z))
					var bounds: Vector2 = _cell_y_bounds(hit_cell, cs)
					if v.y < 0.0:
						ny = bounds.y + r + 0.001
						if -v.y * BOUNCE < REST_SPEED_Y:
							v.y = 0.0
						else:
							v.y = -v.y * BOUNCE
						v.x *= GROUND_FRICTION
						v.z *= GROUND_FRICTION
					else:
						ny = bounds.x - r - 0.001
						v.y = -v.y * BOUNCE
			p.y = ny

			# Z axis
			var nz: float = p.z + v.z * dt
			if absf(v.z) > 0.0001:
				var probe_z: float = nz + (r if v.z > 0.0 else -r)
				if _is_solid_at(Vector3(p.x, p.y, probe_z), cs):
					var hit_cell := _grid.local_to_map(Vector3(p.x, p.y, probe_z))
					var c_center := _grid.map_to_local(hit_cell)
					if v.z > 0.0:
						nz = c_center.z - cs.z * 0.5 - r - 0.001
					else:
						nz = c_center.z + cs.z * 0.5 + r + 0.001
					v.z = -v.z * BOUNCE
			p.z = nz

			bucket.pos[i] = p
			bucket.vel[i] = v

			# Shrink smoothly near the end of lifetime.
			var life_frac: float = a / l
			var cur_scale: float = s
			if life_frac > SHRINK_START_FRAC:
				var shrink_t: float = (life_frac - SHRINK_START_FRAC) / (1.0 - SHRINK_START_FRAC)
				cur_scale = s * maxf(0.01, 1.0 - shrink_t)

			bucket.mm.set_instance_transform(
				i,
				Transform3D(Basis.IDENTITY.scaled(Vector3.ONE * cur_scale), p)
			)
			bucket.mm.set_instance_custom_data(i, bucket.uv_rect[i])
			bucket.mm.set_instance_color(i, bucket.tint[i])

			i += 1

		bucket.mm.visible_instance_count = bucket.count
		bucket.node.visible = bucket.count > 0

	if _total_active <= 0:
		_total_active = 0
		set_process(false)


func _is_solid_at(local_pos: Vector3, cs: Vector3) -> bool:
	var cell: Vector3i = _grid.local_to_map(local_pos)
	var item: int = _grid.get_block_item(cell)
	if item == GridMap.INVALID_CELL_ITEM:
		return false
	if _grid.is_nav_marker_item(item):
		return false

	var shape: int = _get_item_shape(item)
	if shape == SHAPE_FULL:
		return true

	var bounds: Vector2 = _cell_y_bounds(cell, cs)
	return local_pos.y >= bounds.x and local_pos.y <= bounds.y


func _cell_y_bounds(cell: Vector3i, cs: Vector3) -> Vector2:
	var center_y: float = _grid.map_to_local(cell).y
	var half_y: float = cs.y * 0.5
	var item: int = _grid.get_block_item(cell)
	var shape: int = _get_item_shape(item) if item != GridMap.INVALID_CELL_ITEM else SHAPE_FULL
	if shape == SHAPE_SLAB_BOTTOM:
		return Vector2(center_y - half_y, center_y)
	if shape == SHAPE_SLAB_TOP:
		return Vector2(center_y, center_y + half_y)
	return Vector2(center_y - half_y, center_y + half_y)


func _get_item_shape(item: int) -> int:
	if _item_shape_cache.has(item):
		return int(_item_shape_cache[item])

	var shape: int = SHAPE_FULL
	if _grid != null and _grid.mesh_library != null:
		var lower: String = String(_grid.mesh_library.get_item_name(item)).to_lower()
		if lower.contains("slab_bottom_") or lower.contains("panel_bottom_"):
			shape = SHAPE_SLAB_BOTTOM
		elif lower.contains("slab_top_") or lower.contains("panel_top_"):
			shape = SHAPE_SLAB_TOP

	_item_shape_cache[item] = shape
	return shape


func _get_item_visual(item: int) -> Dictionary:
	if _item_visual_cache.has(item):
		return _item_visual_cache[item] as Dictionary

	var tex: Texture2D = null
	var albedo_color: Color = Color.WHITE
	var uv_region := Rect2(0.0, 0.0, 1.0, 1.0)
	var face_size := Vector2i(16, 16)

	if _grid.is_ctm_item(item):
		var ctm_mat: Material = _grid.get_ctm_material(item)
		if ctm_mat is BaseMaterial3D:
			var base := ctm_mat as BaseMaterial3D
			tex = base.albedo_texture
			albedo_color = base.albedo_color
		if tex != null:
			var tile_uv: float = 1.0 / float(CTM_ATLAS_GRID)
			uv_region = Rect2(0.0, 0.0, tile_uv, tile_uv)
			face_size = Vector2i(
				maxi(PATCH_TEXELS, int(tex.get_width() / float(CTM_ATLAS_GRID))),
				maxi(PATCH_TEXELS, int(tex.get_height() / float(CTM_ATLAS_GRID)))
			)
	elif _grid.mesh_library != null:
		var mesh: Mesh = _grid.mesh_library.get_item_mesh(item)
		if mesh != null and mesh.get_surface_count() > 0:
			var mat: Material = mesh.surface_get_material(0)
			if mat is BaseMaterial3D:
				var base := mat as BaseMaterial3D
				tex = base.albedo_texture
				albedo_color = base.albedo_color
			elif mat is ShaderMaterial:
				var sm := mat as ShaderMaterial
				var param: Variant = sm.get_shader_parameter("albedo_tex")
				if param is Texture2D:
					tex = param as Texture2D
				else:
					param = sm.get_shader_parameter("albedo_texture")
					if param is Texture2D:
						tex = param as Texture2D
		if tex != null:
			face_size = Vector2i(
				maxi(PATCH_TEXELS, tex.get_width()),
				maxi(PATCH_TEXELS, tex.get_height())
			)

	if tex == null:
		tex = _fallback_texture
		face_size = Vector2i(16, 16)

	var info := {
		"texture": tex,
		"albedo_color": albedo_color,
		"uv_region": uv_region,
		"face_size": face_size,
	}
	_item_visual_cache[item] = info
	return info


func _get_or_create_bucket(tex: Texture2D) -> TextureBucket:
	var key: int = tex.get_instance_id()
	if _buckets.has(key):
		return _buckets[key] as TextureBucket

	var bucket := TextureBucket.new()

	var mat := ShaderMaterial.new()
	mat.shader = PARTICLE_SHADER
	mat.set_shader_parameter("albedo_tex", tex)

	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.use_custom_data = true
	mm.mesh = _quad_mesh
	mm.instance_count = INITIAL_BUCKET_CAPACITY
	mm.visible_instance_count = 0

	var node := MultiMeshInstance3D.new()
	node.name = "BreakParticles_%d" % key
	node.multimesh = mm
	node.material_override = mat
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# Keep active particle bursts visible anywhere in the world (node is hidden
	# when count == 0 so idle buckets cost zero draw calls).
	node.custom_aabb = AABB(
		Vector3(-100000.0, -100000.0, -100000.0),
		Vector3(200000.0, 200000.0, 200000.0)
	)
	node.ignore_occlusion_culling = true
	node.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	node.visible = false
	add_child(node)

	bucket.node = node
	bucket.mm = mm
	_resize_bucket_arrays(bucket, INITIAL_BUCKET_CAPACITY)

	_buckets[key] = bucket
	return bucket


func _ensure_bucket_capacity(bucket: TextureBucket, needed: int) -> void:
	if needed <= bucket.capacity:
		return

	var new_cap: int = maxi(bucket.capacity * 2, needed)
	new_cap = mini(new_cap, MAX_TOTAL_PARTICLES)
	if new_cap <= bucket.capacity:
		new_cap = needed

	# MultiMesh.instance_count resets existing instance buffers, so re-upload
	# active instances right after resizing.
	bucket.mm.instance_count = new_cap
	_resize_bucket_arrays(bucket, new_cap)

	for i in bucket.count:
		bucket.mm.set_instance_transform(
			i,
			Transform3D(Basis.IDENTITY.scaled(Vector3.ONE * bucket.size[i]), bucket.pos[i])
		)
		bucket.mm.set_instance_custom_data(i, bucket.uv_rect[i])
		bucket.mm.set_instance_color(i, bucket.tint[i])

	bucket.mm.visible_instance_count = bucket.count


func _resize_bucket_arrays(bucket: TextureBucket, new_cap: int) -> void:
	bucket.capacity = new_cap
	bucket.pos.resize(new_cap)
	bucket.vel.resize(new_cap)
	bucket.age.resize(new_cap)
	bucket.life.resize(new_cap)
	bucket.size.resize(new_cap)
	bucket.uv_rect.resize(new_cap)
	bucket.tint.resize(new_cap)

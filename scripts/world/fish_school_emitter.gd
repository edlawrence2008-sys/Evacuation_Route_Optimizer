class_name FishSchoolEmitter
extends Node3D

## Placeable GPU particle school of fish using procedural vertex-shader swim
## animation, velocity-aligned 3D transforms, path-following steering, player
## parting, and optional WaterWorld surface/floor bounds detection.

const FEESH_TEXTURE := preload("res://textures/particles/feesh_clowny.png")
const PARTICLE_SHADER := preload("res://shaders/fish_school_particles.gdshader")
const DRAW_SHADER := preload("res://shaders/fish_school_draw.gdshader")
const HEIGHTMAP_SCRIPT := preload("res://scripts/world/voxel_heightmap_texture.gd")

@export_group("School")
@export_range(0, 2000, 1) var fish_count: int = 80
@export var fish_length: float = 0.55
@export var fish_texture: Texture2D = FEESH_TEXTURE
@export var school_radius: float = 6.0
@export var school_depth: float = 2.0
@export var lane_spread: float = 1.8
@export_enum("Figure 8", "Oval Orbit", "Wandering Loop") var path_shape: int = 0

@export_group("Swimming")
@export var swim_speed_min: float = 1.6
@export var swim_speed_max: float = 3.2
@export var steer_strength: float = 2.2
@export var flee_radius: float = 3.5
@export var flee_strength: float = 9.0
@export var scale_min: float = 0.7
@export var scale_max: float = 1.35

@export_group("Water Bounds")
@export var auto_detect_water: bool = true
@export var fallback_surface_offset: float = 1.5
@export var fallback_floor_offset: float = -1.5

@export_group("Block Avoidance")
@export var avoid_blocks: bool = true
@export_range(32, 256, 16) var heightmap_size: int = 96
@export var obstacle_clearance: float = 0.35

var _particles: GPUParticles3D = null
var _process_mat: ShaderMaterial = null
var _draw_mat: ShaderMaterial = null
var _water_surface_y: float = 1.5
var _water_floor_y: float = -1.5
var _water_refresh_timer: float = 0.0
var _cached_water_world: Node = null
var _heightmap: RefCounted = null
var _heightmap_ready: bool = false


func _ready() -> void:
	add_to_group(&"fish_school_emitters")
	_build_particles()
	_refresh_water_bounds()
	_sync_uniforms()


func _process(delta: float) -> void:
	_water_refresh_timer -= delta
	if _water_refresh_timer <= 0.0:
		_water_refresh_timer = 1.0
		_refresh_water_bounds()
	if avoid_blocks:
		if _heightmap == null:
			_heightmap = HEIGHTMAP_SCRIPT.new()
		if bool(_heightmap.call("tick", self, global_position, heightmap_size, delta)):
			_heightmap_ready = true
			_sync_heightmap_uniforms()
	elif _heightmap_ready:
		_heightmap_ready = false
		_sync_heightmap_uniforms()
	_sync_uniforms()


func _sync_heightmap_uniforms() -> void:
	if _process_mat == null:
		return
	var enabled := avoid_blocks and _heightmap_ready and _heightmap != null and _heightmap.get("texture") != null
	_process_mat.set_shader_parameter("heightmap_enabled", enabled)
	if enabled:
		_process_mat.set_shader_parameter("heightmap_tex", _heightmap.get("texture"))
		_process_mat.set_shader_parameter("heightmap_origin", _heightmap.get("origin_xz"))
		_process_mat.set_shader_parameter("heightmap_extent", float(_heightmap.get("extent")))
	_process_mat.set_shader_parameter("obstacle_clearance", obstacle_clearance)


func _build_particles() -> void:
	if fish_count <= 0:
		return

	_particles = GPUParticles3D.new()
	_particles.name = "Particles"
	_particles.emitting = false
	add_child(_particles)
	call_deferred("_start_emitting")

	_particles.local_coords = false
	_particles.amount = fish_count
	_particles.lifetime = 120.0
	_particles.preprocess = 4.0
	_particles.fixed_fps = 60
	_particles.explosiveness = 1.0
	_particles.visibility_aabb = AABB(
		Vector3(-200.0, -100.0, -200.0),
		Vector3(400.0, 200.0, 400.0)
	)

	_process_mat = ShaderMaterial.new()
	_process_mat.shader = PARTICLE_SHADER
	_particles.process_material = _process_mat

	var texture: Texture2D = fish_texture if fish_texture != null else FEESH_TEXTURE
	_draw_mat = ShaderMaterial.new()
	_draw_mat.shader = DRAW_SHADER
	_draw_mat.set_shader_parameter("albedo_tex", texture)
	_particles.draw_pass_1 = _build_fish_mesh(fish_length, texture, _draw_mat)


func _start_emitting() -> void:
	if _particles != null and is_instance_valid(_particles):
		_particles.emitting = true


func _build_fish_mesh(length: float, texture: Texture2D, material: Material) -> ArrayMesh:
	const SEGMENTS: int = 6
	var safe_length: float = maxf(length, 0.05)
	var aspect: float = 10.0 / 18.0
	if texture != null:
		var tex_size := texture.get_size()
		if tex_size.x > 0.0 and tex_size.y > 0.0:
			aspect = tex_size.y / tex_size.x

	var half_len: float = safe_length * 0.5
	var half_h: float = safe_length * aspect * 0.5

	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var indices := PackedInt32Array()

	for i: int in range(SEGMENTS + 1):
		var t: float = float(i) / float(SEGMENTS)
		var z: float = lerpf(-half_len, half_len, t)
		vertices.append(Vector3(0.0, half_h, z))
		normals.append(Vector3.RIGHT)
		uvs.append(Vector2(t, 0.0))

		vertices.append(Vector3(0.0, -half_h, z))
		normals.append(Vector3.RIGHT)
		uvs.append(Vector2(t, 1.0))

	for i: int in range(SEGMENTS):
		var base: int = i * 2
		indices.append(base)
		indices.append(base + 2)
		indices.append(base + 3)
		indices.append(base)
		indices.append(base + 3)
		indices.append(base + 1)

	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_INDEX] = indices

	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, material)
	return mesh


func _refresh_water_bounds() -> void:
	var surface_y: float = global_position.y + fallback_surface_offset
	var floor_y: float = global_position.y + fallback_floor_offset

	if auto_detect_water:
		var water_world := _find_water_world()
		if water_world != null and water_world.has_method("sample_water"):
			var sample: Variant = water_world.call("sample_water", global_position)
			if sample is Dictionary and not sample.is_empty() and bool(sample.get("in_water", false)):
				surface_y = float(sample.get("surface_y", surface_y))
				floor_y = float(sample.get("floor_y", floor_y))
			elif bool(water_world.get("ocean_enabled")):
				var ocean_y: float = float(water_world.get("ocean_level"))
				if global_position.y <= ocean_y + 2.0:
					surface_y = ocean_y
					floor_y = minf(
						ocean_y - maxf(school_depth + 1.0, 2.0),
						global_position.y + fallback_floor_offset
					)

	if surface_y <= floor_y + 0.5:
		surface_y = floor_y + 0.5

	_water_surface_y = surface_y
	_water_floor_y = floor_y


func _find_water_world() -> Node:
	if _cached_water_world != null and is_instance_valid(_cached_water_world):
		return _cached_water_world

	var tree := get_tree()
	if tree == null or tree.current_scene == null:
		return null

	_cached_water_world = _search_water_world(tree.current_scene)
	return _cached_water_world


func _search_water_world(root: Node) -> Node:
	if root is WaterWorld:
		return root
	for child: Node in root.get_children():
		var found := _search_water_world(child)
		if found != null:
			return found
	return null


func _sync_uniforms() -> void:
	if _process_mat == null:
		return

	var player_pos := Vector3(1e5, 1e5, 1e5)
	var tree := get_tree()
	if tree != null:
		var player := tree.get_first_node_in_group(&"Player") as Node3D
		if player != null and is_instance_valid(player):
			player_pos = player.global_position

	_process_mat.set_shader_parameter("school_center", global_position)
	_process_mat.set_shader_parameter("school_radius", school_radius)
	_process_mat.set_shader_parameter("school_depth", school_depth)
	_process_mat.set_shader_parameter("water_surface_y", _water_surface_y)
	_process_mat.set_shader_parameter("water_floor_y", _water_floor_y)
	_process_mat.set_shader_parameter("swim_speed_min", swim_speed_min)
	_process_mat.set_shader_parameter("swim_speed_max", swim_speed_max)
	_process_mat.set_shader_parameter("steer_strength", steer_strength)
	_process_mat.set_shader_parameter("lane_spread", lane_spread)
	_process_mat.set_shader_parameter("scale_min", scale_min)
	_process_mat.set_shader_parameter("scale_max", scale_max)
	_process_mat.set_shader_parameter("player_pos", player_pos)
	_process_mat.set_shader_parameter("flee_radius", flee_radius)
	_process_mat.set_shader_parameter("flee_strength", flee_strength)
	_process_mat.set_shader_parameter("path_shape", path_shape)
	_process_mat.set_shader_parameter("obstacle_clearance", obstacle_clearance)


func get_emitter_state() -> Dictionary:
	return {
		"particles": _particles.amount if _particles != null else 0,
		"fish_length": fish_length,
		"local_coords": _particles.local_coords if _particles != null else true,
		"water_surface_y": _water_surface_y,
		"water_floor_y": _water_floor_y,
		"path_shape": path_shape,
		"school_radius": school_radius,
		"position": global_position,
		"process_shader_bound": _process_mat != null and _process_mat.shader != null,
		"draw_shader_bound": _draw_mat != null and _draw_mat.shader != null,
	}

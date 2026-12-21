class_name FalseBoidEmitter
extends Node3D

## A placeable particle source for the false-boid flock. Unlike the earlier
## version, the particles are emitted in world space and are NOT parented to
## the moving flock leader. Place several of these around the map: each emits
## birds at its own location, and the shared FalseBoidFlock attractor pulls
## them across the map.

const BOID_TEXTURE := preload("res://textures/particles/Boid.png")
const PARTICLE_SHADER := preload("res://shaders/false_boid_particles.gdshader")
const DRAW_SHADER := preload("res://shaders/false_boid_draw.gdshader")
const HEIGHTMAP_SCRIPT := preload("res://scripts/world/voxel_heightmap_texture.gd")
const DIRECTOR_GROUP := &"false_boid_director"

@export_group("Particle Source")
@export_range(0, 2000, 1) var particle_count: int = 30
@export var particle_size: float = 1.0
@export var particle_texture: Texture2D = BOID_TEXTURE
@export var particle_lifetime: float = 90.0
## Height above the feeder that the cloud is emitted from. Keeps birds clear of
## the ground now that the player-following particle collision box is gone.
@export var emission_height: float = 4.0
@export var emission_radius: float = 6.0
@export var velocity_min: float = 3.0
@export var velocity_max: float = 6.0
@export var turbulence: float = 6.0
## Constant swirl acceleration around the emitter. This is what keeps the cloud
## moving like the older implementation instead of drifting to a stop.
@export var radial_accel_min: float = 0.5
@export var radial_accel_max: float = 3.0
@export var tangential_accel_min: float = 2.0
@export var tangential_accel_max: float = 6.0

@export_group("Flock")
## Emitters sharing a flock group share one leader and one particle layer, so
## their birds move together. Use different names to create separate flocks.
@export var flock_group: StringName = &"default"
@export var flock_attractor_radius: float = 65.0
@export var flock_attractor_strength: float = 8.0
@export var flock_attractor_attenuation: float = 1.2
@export var flock_flight_altitude: float = 9.0
@export var flock_flight_speed: float = 7.5
@export var flock_min_flight_speed: float = 5.0
@export var flock_max_flight_speed: float = 14.0
@export var flock_steer_strength: float = 15.0
@export var flock_separation_radius: float = 9.0
@export_range(0.0, 4.0, 0.01) var flock_separation_weight: float = 1.5
@export var flock_alignment_radius: float = 20.0
@export_range(0.0, 4.0, 0.01) var flock_alignment_weight: float = 0.25
@export var flock_cohesion_radius: float = 24.0
@export_range(0.0, 4.0, 0.01) var flock_cohesion_weight: float = 0.12
@export var flock_loiter_radius_min: float = 7.0
@export var flock_loiter_radius_max: float = 16.0
@export var inter_flock_separation_radius: float = 32.0
@export_range(0.0, 4.0, 0.01) var inter_flock_separation_weight: float = 2.5
@export var inter_flock_spook_radius: float = 18.0
@export var inter_flock_spook_duration: float = 2.0

@export_group("Block Avoidance")
@export var avoid_blocks: bool = true
@export_range(32, 256, 16) var heightmap_size: int = 128
@export var ground_clearance: float = 1.6

var _particles: GPUParticles3D = null
var _flock_layer: int = 1
var _process_mat: ShaderMaterial = null
var _draw_mat: ShaderMaterial = null
var _heightmap: RefCounted = null
var _heightmap_ready: bool = false
static var _director_pending: bool = false
var _director_check_timer: float = 1.0


func _ready() -> void:
	add_to_group(&"false_boid_emitters")
	_build_particles()
	call_deferred("_ensure_director")


func _process(delta: float) -> void:
	_director_check_timer -= delta

	if _director_check_timer <= 0.0:
		_director_check_timer = 1.0
		call_deferred("_ensure_director")

	if avoid_blocks:
		if _heightmap == null:
			_heightmap = HEIGHTMAP_SCRIPT.new()
		if bool(_heightmap.call("tick", self, global_position, heightmap_size, delta)):
			_heightmap_ready = true
			_sync_heightmap_uniforms()
	elif _heightmap_ready:
		_heightmap_ready = false
		_sync_heightmap_uniforms()

	_sync_shader_uniforms()


func _sync_heightmap_uniforms() -> void:
	if _process_mat == null:
		return
	var enabled := avoid_blocks and _heightmap_ready and _heightmap != null and _heightmap.get("texture") != null
	_process_mat.set_shader_parameter("heightmap_enabled", enabled)
	if enabled:
		_process_mat.set_shader_parameter("heightmap_tex", _heightmap.get("texture"))
		_process_mat.set_shader_parameter("heightmap_origin", _heightmap.get("origin_xz"))
		_process_mat.set_shader_parameter("heightmap_extent", float(_heightmap.get("extent")))
	_process_mat.set_shader_parameter("ground_clearance", ground_clearance)


func _build_particles() -> void:
	if particle_count <= 0:
		return

	_particles = GPUParticles3D.new()
	_particles.name = "Particles"
	_particles.emitting = false
	_particles.position.y = emission_height
	_particles.layers = _flock_layer
	add_child(_particles)
	call_deferred("_start_emitting")

	# World-space particles are the key difference from a leader-parented
	# cloud: the emitter can sit anywhere on the map and the flock can still
	# pull its birds across the whole level.
	_particles.local_coords = false
	_particles.amount = particle_count
	_particles.lifetime = maxf(0.5, particle_lifetime)
	_particles.preprocess = 4.0
	_particles.fixed_fps = 60
	_particles.explosiveness = 0.5
	_particles.randomness = 0.15
	_particles.visibility_aabb = AABB(
		Vector3(-800.0, -200.0, -800.0),
		Vector3(1600.0, 500.0, 1600.0)
	)

	_process_mat = ShaderMaterial.new()
	_process_mat.shader = PARTICLE_SHADER
	_sync_shader_uniforms()
	_particles.process_material = _process_mat

	var texture: Texture2D = particle_texture

	if texture == null:
		texture = BOID_TEXTURE

	_draw_mat = ShaderMaterial.new()
	_draw_mat.shader = DRAW_SHADER
	_draw_mat.set_shader_parameter("albedo_tex", texture)
	_draw_mat.set_shader_parameter("h_frames", 3)
	_particles.draw_pass_1 = _build_quad(particle_size, _draw_mat)


func _sync_shader_uniforms() -> void:
	if _process_mat == null:
		return

	_process_mat.set_shader_parameter("emission_radius", emission_radius)
	_process_mat.set_shader_parameter("emission_ring_height", 1.0)
	_process_mat.set_shader_parameter("velocity_min", velocity_min)
	_process_mat.set_shader_parameter("velocity_max", velocity_max)
	_process_mat.set_shader_parameter("gravity", Vector3(0.0, 0.15, 0.0))
	_process_mat.set_shader_parameter("radial_accel_min", radial_accel_min)
	_process_mat.set_shader_parameter("radial_accel_max", radial_accel_max)
	_process_mat.set_shader_parameter("tangential_accel_min", tangential_accel_min)
	_process_mat.set_shader_parameter("tangential_accel_max", tangential_accel_max)
	_process_mat.set_shader_parameter("damping_min", 0.0)
	_process_mat.set_shader_parameter("damping_max", 0.05)
	_process_mat.set_shader_parameter("scale_min", 0.5)
	_process_mat.set_shader_parameter("scale_max", 1.5)
	_process_mat.set_shader_parameter("turbulence_strength", turbulence)
	_process_mat.set_shader_parameter("turbulence_scale", 6.0)
	_process_mat.set_shader_parameter("turbulence_influence_min", 0.08)
	_process_mat.set_shader_parameter("turbulence_influence_max", 0.25)
	_process_mat.set_shader_parameter("min_flap_fps", 9.0)
	_process_mat.set_shader_parameter("max_flap_fps", 16.0)
	_process_mat.set_shader_parameter("ground_clearance", ground_clearance)


func _build_quad(size: float, material: Material) -> ArrayMesh:
	var half: float = maxf(size, 0.01) * 0.5
	var vertices := PackedVector3Array([
		Vector3(-half, -half, 0.0),
		Vector3(half, -half, 0.0),
		Vector3(half, half, 0.0),
		Vector3(-half, half, 0.0),
	])
	var normals := PackedVector3Array([
		Vector3.BACK, Vector3.BACK, Vector3.BACK, Vector3.BACK,
	])
	var uvs := PackedVector2Array([
		Vector2(0.0, 1.0), Vector2(1.0, 1.0),
		Vector2(1.0, 0.0), Vector2(0.0, 0.0),
	])
	var indices := PackedInt32Array([0, 1, 2, 0, 2, 3])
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


func _start_emitting() -> void:
	if _particles != null and is_instance_valid(_particles):
		_particles.emitting = true


func _ensure_director() -> void:
	if _director_pending:
		return

	var tree := get_tree()

	if tree == null:
		return

	var existing_director := tree.get_first_node_in_group(DIRECTOR_GROUP)
	if existing_director != null:
		if existing_director.has_method("_sync_leaders"):
			existing_director.call_deferred("_sync_leaders")
		return

	var scene := tree.current_scene

	if scene == null:
		return

	_director_pending = true
	var director_script := preload("res://scripts/world/false_boid_director.gd")
	var director: Node = director_script.new()
	director.name = "FalseBoidDirector"
	director.ready.connect(_on_director_ready)
	scene.add_child(director)


func _on_director_ready() -> void:
	_director_pending = false


## Flock values applied to this group's leader. Exported on the placeable so
## each emitter can be tuned in the Property tab and saved with the world.
func get_flock_settings() -> Dictionary:
	return {
		"attractor_radius": flock_attractor_radius,
		"attractor_strength": flock_attractor_strength,
		"attractor_attenuation": flock_attractor_attenuation,
		"flight_altitude": flock_flight_altitude,
		"flight_speed": flock_flight_speed,
		"min_flight_speed": flock_min_flight_speed,
		"max_flight_speed": flock_max_flight_speed,
		"steer_strength": flock_steer_strength,
		"separation_radius": flock_separation_radius,
		"separation_weight": flock_separation_weight,
		"alignment_radius": flock_alignment_radius,
		"alignment_weight": flock_alignment_weight,
		"cohesion_radius": flock_cohesion_radius,
		"cohesion_weight": flock_cohesion_weight,
		"loiter_radius_min": flock_loiter_radius_min,
		"loiter_radius_max": flock_loiter_radius_max,
		"inter_flock_separation_radius": inter_flock_separation_radius,
		"inter_flock_separation_weight": inter_flock_separation_weight,
		"inter_flock_spook_radius": inter_flock_spook_radius,
		"inter_flock_spook_duration": inter_flock_spook_duration,
	}


## Assigned by the director so this emitter's particles only react to its own
## flock's attractor (GPUParticlesAttractor3D.cull_mask).
func set_flock_layer(layer: int) -> void:
	_flock_layer = maxi(layer, 1)

	if _particles != null and is_instance_valid(_particles):
		_particles.layers = _flock_layer


func get_flock_layer() -> int:
	return _flock_layer


func get_flock_group() -> StringName:
	return flock_group


func get_emitter_state() -> Dictionary:
	return {
		"particles": _particles.amount if _particles != null else 0,
		"particle_size": particle_size,
		"local_coords": _particles.local_coords if _particles != null else true,
		"lifetime": _particles.lifetime if _particles != null else 0.0,
		"position": global_position,
		"flock_group": String(flock_group),
		"flock_layer": _flock_layer,
	}

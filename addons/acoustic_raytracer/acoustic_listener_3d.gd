class_name AcousticListener3D
extends AudioListener3D

const BusPool = preload("res://addons/acoustic_raytracer/acoustic_bus_pool.gd")
const PathTracer = preload("res://addons/acoustic_raytracer/acoustic_path_tracer.gd")
const VoxelSampler = preload("res://addons/acoustic_raytracer/acoustic_voxel_sampler.gd")

## Ray-traced 3D audio listener inspired by Raytraced Audio (Godot Asset 4202),
## extended with shared acoustic path-tracing and live debug visualization.
##
## Attach as a child of the active Camera3D. Each physics tick it casts a
## time-sliced subset of Fibonacci-sphere rays (with multi-bounce reflections)
## to estimate room size, enclosure, reverb, early reflections, and outdoor sky
## openness — dynamically driving AcousticBusPool without manual reverb zones.

@export_group("Ray Tracing")
@export var enabled: bool = true
@export var auto_make_current: bool = true
## Total directions in the Fibonacci sphere sampled across ticks.
@export_range(16, 128, 4) var total_ray_directions: int = 48
## Number of primary rays traced per physics tick (time-sliced for low CPU cost).
@export_range(2, 32, 1) var rays_per_tick: int = 8
## Reflection bounces per primary ray.
@export_range(1, 4, 1) var max_bounces: int = 2
## Maximum distance per ray segment in metres.
@export_range(8.0, 128.0, 1.0) var max_ray_distance: float = 48.0
## Physics collision mask for world geometry (layer 1 = static blocks/world).
@export_flags_3d_physics var collision_mask: int = 1

@export_group("Reverb & Reflections")
## Maximum wet reverb mix in fully enclosed large spaces.
@export_range(0.0, 0.8, 0.01) var max_reverb_wet: float = 0.42
## Room size normalization distance (metres at which room_size reaches 1.0).
@export_range(4.0, 60.0, 1.0) var room_size_reference_distance: float = 22.0
## Smoothing speed for reverb/enclosure transitions.
@export_range(0.5, 20.0, 0.1) var smoothing_speed: float = 4.5
## Strength of early-reflection echo taps in enclosed rooms.
@export_range(0.0, 1.0, 0.05) var early_reflection_strength: float = 0.45

@export_group("Path Tracing")
@export var path_max_expansions: int = 256
@export var path_max_distance: float = 48.0

@export_group("Debug Visualization")
## Draws live bounce rays (cyan), occlusion rays (yellow/red), and traced sound
## paths (magenta) in 3D space.
@export var debug_draw: bool = false

## Live acoustic environment metrics (read-only telemetry).
var current_room_size: float = 0.15
var current_enclosure: float = 0.0
var current_openness: float = 1.0
var current_reverb_wet: float = 0.0
var current_echo_delay_ms: float = 45.0
var current_mean_absorption: float = 0.25
var ambient_escape_direction: Vector3 = Vector3.UP

## Shared path tracer and voxel material sampler used by all AcousticAudioPlayer3D nodes.
var path_tracer: PathTracer = PathTracer.new()
var voxel_sampler: VoxelSampler = VoxelSampler.new()

var _directions: PackedVector3Array = PackedVector3Array()
var _ray_cursor: int = 0
var _sample_distances: PackedFloat32Array = PackedFloat32Array()
var _sample_enclosed: PackedFloat32Array = PackedFloat32Array()
var _sample_absorption: PackedFloat32Array = PackedFloat32Array()
var _sample_energy: PackedFloat32Array = PackedFloat32Array()
var _sample_escape_dirs: PackedVector3Array = PackedVector3Array()
var _exclude_rids: Array[RID] = []

# Debug drawing state
var _debug_mesh_instance: MeshInstance3D = null
var _debug_mesh: ImmediateMesh = null
var _debug_ray_segments: Array = [] # Array of [Vector3, Vector3, Color]
var _debug_source_segments: Array = [] # Populated by AcousticAudioPlayer3D


func _ready() -> void:
	if Engine.is_editor_hint():
		return

	add_to_group("acoustic_listener")
	BusPool.ensure_buses()

	if auto_make_current:
		make_current()

	_rebuild_sphere_samples()
	_collect_parent_rids()

	path_tracer.max_expansions = path_max_expansions
	path_tracer.max_path_distance = path_max_distance
	path_tracer.auto_bind_from_tree(get_tree())
	voxel_sampler.auto_bind_from_tree(get_tree())


func set_quality_preset(quality_index: int) -> void:
	# 0 = Off, 1 = Low, 2 = High
	if quality_index <= 0:
		enabled = false
		BusPool.set_acoustics_enabled(false)
		return
	enabled = true
	BusPool.set_acoustics_enabled(true)
	if quality_index == 1:
		total_ray_directions = 24
		rays_per_tick = 4
		max_bounces = 2
	else:
		total_ray_directions = 48
		rays_per_tick = 8
		max_bounces = 2
	_ray_cursor = 0
	_rebuild_sphere_samples()


func _exit_tree() -> void:
	if _debug_mesh_instance != null and is_instance_valid(_debug_mesh_instance):
		_debug_mesh_instance.queue_free()
		_debug_mesh_instance = null


func _physics_process(delta: float) -> void:
	if Engine.is_editor_hint() or not enabled:
		return

	path_tracer.auto_bind_from_tree(get_tree())
	voxel_sampler.auto_bind_from_tree(get_tree())
	_trace_environment_slice()
	_update_acoustic_metrics(delta)

	if debug_draw:
		_render_debug_lines()
	elif _debug_mesh_instance != null:
		_debug_mesh_instance.visible = false
	_debug_source_segments.clear()


## Registers a debug line segment from an AcousticAudioPlayer3D for this tick.
func submit_debug_segment(a: Vector3, b: Vector3, color: Color) -> void:
	if not debug_draw:
		return
	_debug_source_segments.append([a, b, color])


func get_exclude_rids() -> Array[RID]:
	return _exclude_rids


func _rebuild_sphere_samples() -> void:
	_directions.resize(total_ray_directions)
	_sample_distances.resize(total_ray_directions)
	_sample_enclosed.resize(total_ray_directions)
	_sample_absorption.resize(total_ray_directions)
	_sample_energy.resize(total_ray_directions)
	_sample_escape_dirs.resize(total_ray_directions)

	var golden_angle: float = PI * (3.0 - sqrt(5.0))
	for i in range(total_ray_directions):
		var y: float = 1.0 - (float(i) / float(maxi(total_ray_directions - 1, 1))) * 2.0
		var r: float = sqrt(maxf(0.0, 1.0 - y * y))
		var theta: float = golden_angle * float(i)
		_directions[i] = Vector3(cos(theta) * r, y, sin(theta) * r).normalized()
		_sample_distances[i] = max_ray_distance
		_sample_enclosed[i] = 0.0
		_sample_absorption[i] = 0.25
		_sample_energy[i] = 0.0
		_sample_escape_dirs[i] = _directions[i]


func _collect_parent_rids() -> void:
	_exclude_rids.clear()
	var node: Node = get_parent()
	while node != null:
		if node is CollisionObject3D:
			_exclude_rids.append((node as CollisionObject3D).get_rid())
		node = node.get_parent()


func _trace_environment_slice() -> void:
	var world: World3D = get_world_3d()
	if world == null:
		return
	var space_state: PhysicsDirectSpaceState3D = world.direct_space_state
	if space_state == null:
		return

	var origin: Vector3 = global_position
	var count: int = mini(rays_per_tick, total_ray_directions)

	if debug_draw:
		_debug_ray_segments.clear()

	for _k in range(count):
		var idx: int = _ray_cursor
		_ray_cursor = (_ray_cursor + 1) % total_ray_directions

		var ray_origin: Vector3 = origin
		var ray_dir: Vector3 = _directions[idx]
		var hit_count: int = 0
		var total_hit_dist: float = 0.0
		var abs_sum: float = 0.0
		var ray_energy: float = 1.0
		var escaped: bool = false

		for bounce in range(max_bounces):
			var ray_end: Vector3 = ray_origin + ray_dir * max_ray_distance
			var query := PhysicsRayQueryParameters3D.create(ray_origin, ray_end, collision_mask, _exclude_rids)
			query.hit_from_inside = false
			var hit: Dictionary = space_state.intersect_ray(query)

			if hit.is_empty():
				escaped = true
				if debug_draw and bounce == 0:
					_debug_ray_segments.append([ray_origin, ray_origin + ray_dir * minf(max_ray_distance, 12.0), Color(0.2, 0.7, 1.0, 0.35)])
				break

			var hit_pos: Vector3 = hit["position"]
			var hit_normal: Vector3 = hit["normal"]
			var seg_dist: float = ray_origin.distance_to(hit_pos)
			total_hit_dist += seg_dist
			hit_count += 1

			# Query voxel surface absorption to weight reflection energy and damping.
			var mat_rec: Dictionary = voxel_sampler.sample_hit_acoustic(hit_pos, hit_normal)
			var surf_abs: float = clampf(float(mat_rec.get("absorption", 0.25)), 0.02, 0.98)
			abs_sum += surf_abs
			ray_energy *= (1.0 - surf_abs)

			if debug_draw:
				# Cyan/bright = reflective (concrete/metal), warm orange = absorptive (grass/carpet)
				var col: Color = Color(0.15, 0.95, 0.75, 0.7).lerp(Color(0.95, 0.55, 0.15, 0.6), surf_abs)
				_debug_ray_segments.append([ray_origin, hit_pos, col])

			if ray_energy < 0.05:
				break

			ray_origin = hit_pos + hit_normal * 0.04
			ray_dir = ray_dir.bounce(hit_normal).normalized()

		if hit_count > 0:
			_sample_distances[idx] = total_hit_dist / float(hit_count)
			_sample_enclosed[idx] = 1.0 if not escaped else 0.55
			_sample_absorption[idx] = abs_sum / float(hit_count)
			_sample_energy[idx] = ray_energy
			_sample_escape_dirs[idx] = Vector3.ZERO
		else:
			_sample_distances[idx] = max_ray_distance
			_sample_enclosed[idx] = 0.0
			_sample_absorption[idx] = 0.25
			_sample_energy[idx] = 0.0
			_sample_escape_dirs[idx] = _directions[idx]


func _update_acoustic_metrics(delta: float) -> void:
	var sum_dist: float = 0.0
	var sum_abs: float = 0.0
	var sum_energy: float = 0.0
	var hit_samples: int = 0
	var sum_enclosed: float = 0.0
	var escape_vec := Vector3.ZERO

	for i in range(total_ray_directions):
		var enc: float = _sample_enclosed[i]
		sum_enclosed += enc
		if enc > 0.0:
			sum_dist += _sample_distances[i]
			sum_abs += _sample_absorption[i]
			sum_energy += _sample_energy[i]
			hit_samples += 1
		else:
			escape_vec += _sample_escape_dirs[i]

	var target_enclosure: float = sum_enclosed / float(maxi(total_ray_directions, 1))
	var avg_hit_dist: float = (sum_dist / float(hit_samples)) if hit_samples > 0 else 4.0
	var avg_absorption: float = (sum_abs / float(hit_samples)) if hit_samples > 0 else 0.25
	var avg_reflectivity: float = clampf(1.0 - avg_absorption, 0.15, 1.0)
	var avg_energy: float = (sum_energy / float(hit_samples)) if hit_samples > 0 else 0.5
	var target_room_size: float = clampf(avg_hit_dist / maxf(room_size_reference_distance, 1.0), 0.08, 1.0)
	var material_scale: float = lerpf(0.35, 1.15, clampf(avg_reflectivity * 0.65 + avg_energy * 0.35, 0.0, 1.0))
	var target_wet: float = clampf(
		target_enclosure * target_enclosure * max_reverb_wet * lerpf(0.45, 1.0, target_room_size) * material_scale,
		0.0,
		max_reverb_wet
	)
	# Speed of sound ~343 m/s -> round-trip early reflection time in ms.
	var target_echo_ms: float = clampf((avg_hit_dist * 2.0 / 343.0) * 1000.0, 28.0, 260.0)

	var t: float = clampf(delta * smoothing_speed, 0.0, 1.0)
	current_enclosure = lerpf(current_enclosure, target_enclosure, t)
	current_openness = 1.0 - current_enclosure
	current_room_size = lerpf(current_room_size, target_room_size, t)
	current_reverb_wet = lerpf(current_reverb_wet, target_wet, t)
	current_echo_delay_ms = lerpf(current_echo_delay_ms, target_echo_ms, t)
	current_mean_absorption = lerpf(current_mean_absorption, avg_absorption, t)

	if escape_vec.length_squared() > 0.001:
		ambient_escape_direction = ambient_escape_direction.lerp(escape_vec.normalized(), t).normalized()

	# Material absorption drives reverb high-frequency damping:
	# Concrete/metal (0.05..0.08) -> low damping (~0.18, bright tail)
	# Grass/dirt/carpet (0.55..0.75) -> high damping (~0.78, dead/soft tail)
	var geom_damping: float = lerpf(0.45, 0.15, current_room_size)
	var damping: float = clampf(lerpf(geom_damping, 0.92, current_mean_absorption), 0.10, 0.95)
	var spread: float = lerpf(0.4, 1.0, current_enclosure)
	var predelay: float = clampf(current_echo_delay_ms * 0.5, 20.0, 120.0)
	var echo_strength: float = current_enclosure * current_room_size * early_reflection_strength * avg_reflectivity

	BusPool.update_reverb(
		current_room_size,
		damping,
		current_reverb_wet,
		spread,
		predelay,
		echo_strength,
		current_echo_delay_ms
	)
	BusPool.update_ambient(current_openness)


func _ensure_debug_mesh() -> void:
	if _debug_mesh_instance != null and is_instance_valid(_debug_mesh_instance):
		return
	_debug_mesh = ImmediateMesh.new()
	_debug_mesh_instance = MeshInstance3D.new()
	_debug_mesh_instance.name = "AcousticDebugLines"
	_debug_mesh_instance.mesh = _debug_mesh
	_debug_mesh_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_debug_mesh_instance.top_level = true

	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.vertex_color_use_as_albedo = true
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.no_depth_test = false
	_debug_mesh_instance.material_override = mat

	get_tree().root.add_child(_debug_mesh_instance)


func _render_debug_lines() -> void:
	_ensure_debug_mesh()
	_debug_mesh_instance.visible = true
	_debug_mesh.clear_surfaces()

	if _debug_ray_segments.is_empty() and _debug_source_segments.is_empty():
		return

	_debug_mesh.surface_begin(Mesh.PRIMITIVE_LINES)
	for seg in _debug_ray_segments:
		_debug_mesh.surface_set_color(seg[2])
		_debug_mesh.surface_add_vertex(seg[0])
		_debug_mesh.surface_add_vertex(seg[1])
	for seg in _debug_source_segments:
		_debug_mesh.surface_set_color(seg[2])
		_debug_mesh.surface_add_vertex(seg[0])
		_debug_mesh.surface_add_vertex(seg[1])
	_debug_mesh.surface_end()

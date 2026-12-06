extends SceneTree

## Headless verification for custom GPU particle + spatial shaders on
## FalseBoidEmitter and the placeable FishSchoolEmitter ("feesh").
##
##   godot --headless --path . --script res://tests/boids_and_feesh_test.gd

const FALSE_BOID_PARTICLE_SHADER_PATH := "res://shaders/false_boid_particles.gdshader"
const FALSE_BOID_DRAW_SHADER_PATH := "res://shaders/false_boid_draw.gdshader"
const FISH_PARTICLE_SHADER_PATH := "res://shaders/fish_school_particles.gdshader"
const FISH_DRAW_SHADER_PATH := "res://shaders/fish_school_draw.gdshader"

const FALSE_BOID_EMITTER_SCRIPT := preload("res://scripts/world/false_boid_emitter.gd")
const FALSE_BOID_DIRECTOR_SCRIPT := preload("res://scripts/world/false_boid_director.gd")
const FALSE_BOID_FLOCK_SCRIPT := preload("res://scripts/world/false_boid_flock.gd")
const FISH_SCHOOL_SCENE := preload("res://scenes/placeables/env/env_fish_school_emitter.tscn")

var _checks: int = 0
var _failures: int = 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	print("=== boids and feesh ===")

	var container := Node3D.new()
	container.name = "BoidsAndFeeshTestRoot"
	root.add_child(container)

	# 1. All 4 shaders load cleanly as Shader resources.
	var fb_part_shader := load(FALSE_BOID_PARTICLE_SHADER_PATH) as Shader
	var fb_draw_shader := load(FALSE_BOID_DRAW_SHADER_PATH) as Shader
	var fish_part_shader := load(FISH_PARTICLE_SHADER_PATH) as Shader
	var fish_draw_shader := load(FISH_DRAW_SHADER_PATH) as Shader

	_expect("false_boid_particles shader loads", fb_part_shader != null)
	_expect("false_boid_draw shader loads", fb_draw_shader != null)
	_expect("fish_school_particles shader loads", fish_part_shader != null)
	_expect("fish_school_draw shader loads", fish_draw_shader != null)

	if fb_part_shader != null:
		_expect("false_boid_particles is particle mode", fb_part_shader.get_mode() == Shader.MODE_PARTICLES)
	if fb_draw_shader != null:
		_expect("false_boid_draw is spatial mode", fb_draw_shader.get_mode() == Shader.MODE_SPATIAL)
	if fish_part_shader != null:
		_expect("fish_school_particles is particle mode", fish_part_shader.get_mode() == Shader.MODE_PARTICLES)
	if fish_draw_shader != null:
		_expect("fish_school_draw is spatial mode", fish_draw_shader.get_mode() == Shader.MODE_SPATIAL)

	# 2. FalseBoidEmitter custom shader setup & API.
	var boid_emitter: Node3D = FALSE_BOID_EMITTER_SCRIPT.new()
	boid_emitter.position = Vector3(4.0, 2.5, -3.0)
	container.add_child(boid_emitter)

	# 3. Placeable FishSchoolEmitter setup, mesh geometry, and water bounds.
	var fish_emitter := FISH_SCHOOL_SCENE.instantiate() as Node3D
	fish_emitter.position = Vector3(-5.0, -1.0, 6.0)
	container.add_child(fish_emitter)

	await process_frame
	await process_frame

	var boid_particles := boid_emitter.get_node_or_null("Particles") as GPUParticles3D
	_expect("FalseBoidEmitter creates GPUParticles3D", boid_particles != null)
	if boid_particles != null:
		var boid_proc := boid_particles.process_material as ShaderMaterial
		_expect("FalseBoidEmitter process_material is ShaderMaterial", boid_proc != null)
		if boid_proc != null:
			_expect(
				"FalseBoidEmitter emission_radius uniform matches",
				is_equal_approx(float(boid_proc.get_shader_parameter("emission_radius")), boid_emitter.emission_radius)
			)
			_expect(
				"FalseBoidEmitter radial_accel_min uniform matches",
				is_equal_approx(float(boid_proc.get_shader_parameter("radial_accel_min")), boid_emitter.radial_accel_min)
			)
			_expect(
				"FalseBoidEmitter turbulence_strength uniform matches",
				is_equal_approx(float(boid_proc.get_shader_parameter("turbulence_strength")), boid_emitter.turbulence)
			)
			_expect(
				"FalseBoidEmitter max_flap_fps > min_flap_fps",
				float(boid_proc.get_shader_parameter("max_flap_fps")) > float(boid_proc.get_shader_parameter("min_flap_fps"))
			)

		var boid_mesh := boid_particles.draw_pass_1 as ArrayMesh
		_expect("FalseBoidEmitter draw_pass_1 is ArrayMesh", boid_mesh != null)
		if boid_mesh != null:
			var boid_draw := boid_mesh.surface_get_material(0) as ShaderMaterial
			_expect("FalseBoidEmitter draw material is ShaderMaterial", boid_draw != null)
			if boid_draw != null:
				_expect("FalseBoidEmitter draw albedo_tex bound", boid_draw.get_shader_parameter("albedo_tex") != null)
				_expect("FalseBoidEmitter draw h_frames == 3", int(boid_draw.get_shader_parameter("h_frames")) == 3)

	var flock_settings: Dictionary = boid_emitter.get_flock_settings()
	_expect("FalseBoidEmitter get_flock_settings non-empty", flock_settings.has("flight_speed"))
	boid_emitter.set_flock_layer(4)
	_expect("FalseBoidEmitter set_flock_layer updates layer", boid_emitter.get_flock_layer() == 4)
	if boid_particles != null:
		_expect("FalseBoidEmitter GPUParticles3D layers updated to 4", boid_particles.layers == 4)
	var boid_state: Dictionary = boid_emitter.get_emitter_state()
	_expect("FalseBoidEmitter get_emitter_state reports flock_layer 4", int(boid_state.get("flock_layer", 0)) == 4)

	# 2b. FalseBoidDirector spawns 1 leader per emitter and prunes cleanly when freed.
	var director: Node3D = FALSE_BOID_DIRECTOR_SCRIPT.new()
	director.name = "FalseBoidDirector"
	container.add_child(director)
	director._sync_leaders()
	await process_frame

	_expect("FalseBoidDirector spawns 1 leader for 1 emitter", director.get_leader_count() == 1, "got %d" % director.get_leader_count())
	if director.get_leader_count() == 1:
		var leader: Node = director.get_leaders()[0]
		var repulsor := leader.get_node_or_null("Leader/InnerRepulsor") as GPUParticlesAttractorSphere3D
		_expect("Leader has InnerRepulsor child", repulsor != null)
		if repulsor != null:
			_expect("InnerRepulsor has negative strength", repulsor.strength < 0.0)
			_expect("InnerRepulsor shares flock cull_mask", repulsor.cull_mask == boid_emitter.get_flock_layer())

	boid_emitter.free()
	director._sync_leaders()
	_expect(
		"Director prunes leader cleanly after emitter is freed",
		director.get_leader_count() == 0,
		"got %d" % director.get_leader_count()
	)

	_expect("FishSchoolEmitter is in env group", fish_emitter.is_in_group(&"env"))
	_expect("FishSchoolEmitter is in placeables group", fish_emitter.is_in_group(&"placeables"))
	_expect("FishSchoolEmitter is in fish_school_emitters group", fish_emitter.is_in_group(&"fish_school_emitters"))

	var fish_particles := fish_emitter.get_node_or_null("Particles") as GPUParticles3D
	_expect("FishSchoolEmitter creates GPUParticles3D", fish_particles != null)
	if fish_particles != null:
		var fish_proc := fish_particles.process_material as ShaderMaterial
		_expect("FishSchoolEmitter process_material is ShaderMaterial", fish_proc != null)
		if fish_proc != null:
			var surf_y := float(fish_proc.get_shader_parameter("water_surface_y"))
			var floor_y := float(fish_proc.get_shader_parameter("water_floor_y"))
			_expect("FishSchoolEmitter water_surface_y > water_floor_y", surf_y > floor_y)

		var fish_mesh := fish_particles.draw_pass_1 as ArrayMesh
		_expect("FishSchoolEmitter draw_pass_1 is ArrayMesh", fish_mesh != null)
		if fish_mesh != null:
			var fish_draw := fish_mesh.surface_get_material(0) as ShaderMaterial
			_expect("FishSchoolEmitter draw material is ShaderMaterial", fish_draw != null)
			if fish_draw != null:
				_expect("FishSchoolEmitter draw albedo_tex bound", fish_draw.get_shader_parameter("albedo_tex") != null)

			var arrays := fish_mesh.surface_get_arrays(0)
			var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
			var idx: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
			_expect("FishSchool mesh has 14 vertices (6 segments)", verts.size() == 14, "got %d" % verts.size())
			_expect("FishSchool mesh has 36 indices (6 quads)", idx.size() == 36, "got %d" % idx.size())

			var min_y: float = INF
			var max_y: float = -INF
			var min_z: float = INF
			var max_z: float = -INF
			for v: Vector3 in verts:
				min_y = minf(min_y, v.y)
				max_y = maxf(max_y, v.y)
				min_z = minf(min_z, v.z)
				max_z = maxf(max_z, v.z)
			var mesh_len := max_z - min_z
			var mesh_h := max_y - min_y
			var ratio := mesh_h / maxf(mesh_len, 0.0001)
			_expect(
				"FishSchool mesh aspect matches 18:10 texture",
				absf(ratio - (10.0 / 18.0)) < 0.02,
				"ratio=%.4f" % ratio
			)

	var fish_state: Dictionary = fish_emitter.get_emitter_state()
	_expect("FishSchoolEmitter state reports process shader bound", bool(fish_state.get("process_shader_bound", false)))
	_expect("FishSchoolEmitter state reports draw shader bound", bool(fish_state.get("draw_shader_bound", false)))
	_expect(
		"FishSchoolEmitter state water_surface_y > water_floor_y",
		float(fish_state.get("water_surface_y", 0.0)) > float(fish_state.get("water_floor_y", 0.0))
	)

	print("checks=%d failures=%d" % [_checks, _failures])
	for dir_node: Node in get_nodes_in_group(&"false_boid_director"):
		dir_node.queue_free()
	container.queue_free()
	await process_frame
	quit(1 if _failures > 0 else 0)


func _expect(label: String, condition: bool, detail: String = "") -> void:
	_checks += 1
	if not condition:
		_failures += 1
		if detail.is_empty():
			push_error("FAIL: %s" % label)
		else:
			push_error("FAIL: %s (%s)" % [label, detail])
	else:
		print("PASS: %s" % label)

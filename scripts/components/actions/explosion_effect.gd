class_name ExplosionEffect
extends Node3D

## MMod-inspired 1/16 m pixelated explosion (surface-normal-aware):
##   1. Central `Fireball_Core` (4 large stationary expanding burst puffs) +
##      instant `Glow_Fast` flash halo + warm OmniLight3D flash.
##   2. `4-5` high-speed ballistic spike tracers (`FlameTrailsNew`): each flies
##      outward in a crisp parabolic arc, painting a dense continuous ribbon
##      (~42 puffs/sec) of tiny-to-medium 1/16 m puffs that start fiery orange
##      behind the glowing spark head and expand/cool into dark grey smoke.
##   3. Three smooth-fading 1/16 m smoke layers (zero Bayer checkerboard, smooth
##      alpha fade all the way to 0.0):
##        - Surface-aligned ground `SmokeRing` (fast radial dust/smoke skirt)
##        - Central buoyant `SmokePush` mushroom plume
##        - Delayed wispy dark `AfterSmoke` column smoldering from the crater
##   4. Brief intense `SparkShower` (1-2 px radial sparks) + dark 1/16 m pebbles
##      + surface-aligned expanding shockwave ring.

const FIREBALL_SHADER = preload("res://shaders/explosion_fireball.gdshader")
const EMBER_SHADER = preload("res://shaders/fire_procedural.gdshader")
const GLOW_SHADER = preload("res://shaders/fire_glow.gdshader")
const SHOCKWAVE_SHADER = preload("res://shaders/explosion_shockwave.gdshader")
const SMOKE_SHADER = preload("res://shaders/explosion_smoke.gdshader")

const MAX_DURATION: float = 9.0
const FLASH_DURATION: float = 0.22
const SHOCKWAVE_DURATION: float = 0.44
const CORE_FIREBALL_COUNT: int = 4
const SPIKE_TRACER_COUNT: int = 5
const SPARK_SHOWER_COUNT: int = 20
const PEBBLE_COUNT: int = 12
const SMOKE_RING_COUNT: int = 18
const SMOKE_PLUME_COUNT: int = 8
const MAX_SMOKE_PUFFS: int = 320
const AFTER_SMOKE_DELAY: float = 1.15
const AFTER_SMOKE_DURATION: float = 2.8
const AFTER_SMOKE_RATE: float = 4.5

static var _boom_stream: AudioStreamWAV = null
static var _fuse_stream: AudioStreamWAV = null
static var _shared_quad: QuadMesh = null
static var _shared_debris_box: BoxMesh = null

var blast_radius: float = 4.0
var _explicit_normal: Vector3 = Vector3.ZERO
var _surface_normal: Vector3 = Vector3.UP
var _has_surface: bool = false

var _elapsed: float = 0.0
var _scale_factor: float = 1.0
var _embers_enabled: bool = true
var _glow_enabled: bool = true
var _lights_enabled: bool = true
var _after_smoke_accum: float = 0.0
var _rng: RandomNumberGenerator = RandomNumberGenerator.new()

var _fireball_mm_node: MultiMeshInstance3D = null
var _fireball_mm: MultiMesh = null
var _ember_mm_node: MultiMeshInstance3D = null
var _ember_mm: MultiMesh = null
var _debris_mm_node: MultiMeshInstance3D = null
var _debris_mm: MultiMesh = null
var _smoke_mm_node: MultiMeshInstance3D = null
var _smoke_mm: MultiMesh = null
var _smoke_mat: ShaderMaterial = null
var _vlight_accum: float = 0.0
var _glow_mm_node: MultiMeshInstance3D = null
var _glow_mm: MultiMesh = null
var _shockwave_node: MeshInstance3D = null
var _shockwave_mat: ShaderMaterial = null
var _light: OmniLight3D = null
var _base_light_energy: float = 11.0

# 1. Stationary central Fireball_Core SoA (4 large puffs)
var _b_pos: PackedVector3Array = PackedVector3Array()
var _b_vel: PackedVector3Array = PackedVector3Array()
var _b_age: PackedFloat32Array = PackedFloat32Array()
var _b_life: PackedFloat32Array = PackedFloat32Array()
var _b_size_start: PackedFloat32Array = PackedFloat32Array()
var _b_size_end: PackedFloat32Array = PackedFloat32Array()
var _b_heat: PackedFloat32Array = PackedFloat32Array()
var _b_roll: PackedFloat32Array = PackedFloat32Array()
var _b_roll_vel: PackedFloat32Array = PackedFloat32Array()
var _b_seed: PackedFloat32Array = PackedFloat32Array()
var _b_count: int = 0

# 2. Ballistic Spike Tracers (FlameTrailsNew) — invisible arcs painting dense orange->grey smoke ribbons
var _t_pos: PackedVector3Array = PackedVector3Array()
var _t_vel: PackedVector3Array = PackedVector3Array()
var _t_age: PackedFloat32Array = PackedFloat32Array()
var _t_life: PackedFloat32Array = PackedFloat32Array()
var _t_emit_accum: PackedFloat32Array = PackedFloat32Array()
var _t_count: int = 0

# 3. Unified Smoke Pool (SmokeRing + SmokePush + Spike Ribbons + AfterSmoke)
var _s_pos: PackedVector3Array = PackedVector3Array()
var _s_vel: PackedVector3Array = PackedVector3Array()
var _s_age: PackedFloat32Array = PackedFloat32Array()
var _s_life: PackedFloat32Array = PackedFloat32Array()
var _s_size_start: PackedFloat32Array = PackedFloat32Array()
var _s_size_end: PackedFloat32Array = PackedFloat32Array()
var _s_buoy: PackedFloat32Array = PackedFloat32Array()
var _s_drag: PackedFloat32Array = PackedFloat32Array()
var _s_warm: PackedFloat32Array = PackedFloat32Array()
var _s_alpha: PackedFloat32Array = PackedFloat32Array()
var _s_roll: PackedFloat32Array = PackedFloat32Array()
var _s_roll_vel: PackedFloat32Array = PackedFloat32Array()
var _s_seed: PackedFloat32Array = PackedFloat32Array()
var _s_count: int = 0

# 4. SparkShower + Spike Leading Spark Heads (1-2 px)
var _e_pos: PackedVector3Array = PackedVector3Array()
var _e_vel: PackedVector3Array = PackedVector3Array()
var _e_age: PackedFloat32Array = PackedFloat32Array()
var _e_life: PackedFloat32Array = PackedFloat32Array()
var _e_h: PackedFloat32Array = PackedFloat32Array()
var _e_seed: PackedFloat32Array = PackedFloat32Array()
var _e_count: int = 0

# 5. Dark 1/16 m Pebbles (Shit)
var _d_pos: PackedVector3Array = PackedVector3Array()
var _d_vel: PackedVector3Array = PackedVector3Array()
var _d_rot: PackedVector3Array = PackedVector3Array()
var _d_rot_vel: PackedVector3Array = PackedVector3Array()
var _d_age: PackedFloat32Array = PackedFloat32Array()
var _d_life: PackedFloat32Array = PackedFloat32Array()
var _d_size: PackedFloat32Array = PackedFloat32Array()
var _d_count: int = 0


func setup(radius: float, surface_normal: Vector3 = Vector3.ZERO) -> void:
	blast_radius = maxf(radius, 0.5)
	if surface_normal.length_squared() > 0.01:
		_explicit_normal = surface_normal.normalized()
		_surface_normal = _explicit_normal
		_has_surface = true


static func _get_shared_quad() -> QuadMesh:
	if _shared_quad == null:
		_shared_quad = QuadMesh.new()
		_shared_quad.size = Vector2.ONE
	return _shared_quad


static func _get_shared_debris_box() -> BoxMesh:
	if _shared_debris_box == null:
		_shared_debris_box = BoxMesh.new()
		_shared_debris_box.size = Vector3.ONE
	return _shared_debris_box


func _sync_fire_settings() -> void:
	if not is_inside_tree():
		return
	var ps := get_node_or_null("/root/PerformanceSettings")
	if ps == null:
		return
	if "fire_embers_enabled" in ps:
		_embers_enabled = bool(ps.get("fire_embers_enabled"))
	if "fire_glow_enabled" in ps:
		_glow_enabled = bool(ps.get("fire_glow_enabled"))
	if "fire_lights_enabled" in ps:
		_lights_enabled = bool(ps.get("fire_lights_enabled"))


func _detect_surface_normal() -> void:
	if _has_surface or not is_inside_tree():
		return
	var world := get_world_3d()
	if world == null:
		return
	var space := world.direct_space_state
	var origin := global_position
	var probe_dist := clampf(blast_radius * 0.45, 0.9, 1.8)
	var dirs: Array[Vector3] = [
		Vector3.DOWN,
		Vector3.UP,
		Vector3.LEFT,
		Vector3.RIGHT,
		Vector3.FORWARD,
		Vector3.BACK,
	]
	var best_dist := INF
	var best_normal := Vector3.UP
	var found := false
	for dir: Vector3 in dirs:
		var q := PhysicsRayQueryParameters3D.create(origin, origin + dir * probe_dist)
		q.collide_with_areas = false
		q.collide_with_bodies = true
		# Static terrain chunks only (layer 1) so we don't self-hit the TNT/explosive body
		q.collision_mask = 1
		var hit := space.intersect_ray(q)
		if not hit.is_empty():
			var hp: Vector3 = hit.get("position", origin)
			var d := origin.distance_squared_to(hp)
			if d < best_dist:
				best_dist = d
				best_normal = (hit.get("normal", -dir) as Vector3).normalized()
				found = true
	# Fallback to checking adjacent voxel cells directly if physics collider wasn't ready
	if not found:
		var grid := get_tree().get_first_node_in_group("grid_map") if get_tree() != null else null
		if grid != null and grid.has_method("world_to_cell") and grid.has_method("has_block"):
			var center_cell: Vector3i = grid.call("world_to_cell", origin)
			var cell_dirs: Array[Vector3i] = [
				Vector3i(0, -1, 0), Vector3i(0, 1, 0),
				Vector3i(-1, 0, 0), Vector3i(1, 0, 0),
				Vector3i(0, 0, -1), Vector3i(0, 0, 1),
			]
			for cd: Vector3i in cell_dirs:
				if bool(grid.call("has_block", center_cell + cd)):
					best_normal = Vector3(-cd).normalized()
					found = true
					break
	if found:
		_surface_normal = best_normal
		_has_surface = true


func _update_smoke_voxel_light() -> void:
	if _smoke_mat == null or not is_inside_tree():
		return
	var tree := get_tree()
	if tree == null:
		return
	var grid := tree.get_first_node_in_group("grid_map")
	if grid == null or not grid.has_method("get_light_engine") or not grid.has_method("world_to_cell"):
		return
	var light_engine: Variant = grid.call("get_light_engine")
	if light_engine == null or not light_engine.has_method("get_light_rgba"):
		return
	var sample_pos := global_position + _surface_normal * 0.4
	var cell: Vector3i = grid.call("world_to_cell", sample_pos)
	var raw_light: Variant = light_engine.call("get_light_rgba", cell)
	var vlight := Vector4(0.0, 0.0, 0.0, 1.0)
	if raw_light is Vector4i:
		var lv: Vector4i = raw_light
		vlight = Vector4(
			clampf(float(lv.x) / 15.0, 0.0, 1.0),
			clampf(float(lv.y) / 15.0, 0.0, 1.0),
			clampf(float(lv.z) / 15.0, 0.0, 1.0),
			clampf(float(lv.w) / 15.0, 0.0, 1.0)
		)
	elif raw_light is Color:
		var lc: Color = raw_light
		vlight = Vector4(lc.r, lc.g, lc.b, lc.a)
	var sky_e := 1.0
	var ps := get_node_or_null("/root/PerformanceSettings")
	if ps != null and "sky_time_of_day" in ps:
		var tod := float(ps.get("sky_time_of_day"))
		if tod >= 0.0:
			sky_e = clampf(0.10 + maxf(0.0, sin(tod * TAU)) * 0.90, 0.10, 1.0)
	_smoke_mat.set_shader_parameter("u_voxel_light", vlight)
	_smoke_mat.set_shader_parameter("u_sky_light_energy", sky_e)


func _tangent_basis(normal: Vector3) -> Basis:
	var n := normal.normalized()
	if n.length_squared() < 0.01:
		n = Vector3.UP
	var ref := Vector3.FORWARD if absf(n.y) > 0.85 else Vector3.UP
	var right := ref.cross(n).normalized()
	var fwd := n.cross(right).normalized()
	return Basis(right, n, fwd)


func _random_blast_dir(rng: RandomNumberGenerator, cone_spread: float) -> Vector3:
	if not _has_surface:
		return Vector3(
			rng.randf_range(-1.0, 1.0),
			rng.randf_range(-0.35, 1.15),
			rng.randf_range(-1.0, 1.0)
		).normalized()
	var n := _surface_normal.normalized()
	var rand_dir := Vector3(
		rng.randf_range(-1.0, 1.0),
		rng.randf_range(-1.0, 1.0),
		rng.randf_range(-1.0, 1.0)
	).normalized()
	if rand_dir.dot(n) < 0.0:
		rand_dir = rand_dir - 2.0 * rand_dir.dot(n) * n
	return rand_dir.lerp(n, clampf(1.0 - cone_spread, 0.0, 0.85)).normalized()


func _ready() -> void:
	physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	_sync_fire_settings()
	_detect_surface_normal()
	_scale_factor = clampf(blast_radius / 4.0, 0.45, 3.0)
	_rng.randomize()

	var noise_tex := WorldFire._get_or_create_fire_noise()
	var quad := _get_shared_quad()

	# Preallocate fixed-size smoke pool
	_s_pos.resize(MAX_SMOKE_PUFFS)
	_s_vel.resize(MAX_SMOKE_PUFFS)
	_s_age.resize(MAX_SMOKE_PUFFS)
	_s_life.resize(MAX_SMOKE_PUFFS)
	_s_size_start.resize(MAX_SMOKE_PUFFS)
	_s_size_end.resize(MAX_SMOKE_PUFFS)
	_s_buoy.resize(MAX_SMOKE_PUFFS)
	_s_drag.resize(MAX_SMOKE_PUFFS)
	_s_warm.resize(MAX_SMOKE_PUFFS)
	_s_alpha.resize(MAX_SMOKE_PUFFS)
	_s_roll.resize(MAX_SMOKE_PUFFS)
	_s_roll_vel.resize(MAX_SMOKE_PUFFS)
	_s_seed.resize(MAX_SMOKE_PUFFS)

	# 1. Central Fireball_Core MultiMesh
	var fb_mat := ShaderMaterial.new()
	fb_mat.shader = FIREBALL_SHADER
	fb_mat.render_priority = RenderOrder.WORLD_TRANSPARENT
	fb_mat.set_shader_parameter("noise_texture", noise_tex)

	_fireball_mm = MultiMesh.new()
	_fireball_mm.transform_format = MultiMesh.TRANSFORM_3D
	_fireball_mm.use_custom_data = true
	_fireball_mm.mesh = quad
	_fireball_mm.instance_count = CORE_FIREBALL_COUNT
	_fireball_mm.visible_instance_count = 0

	_fireball_mm_node = MultiMeshInstance3D.new()
	_fireball_mm_node.name = "BlastFireballCore"
	_fireball_mm_node.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	_fireball_mm_node.sorting_offset = 0.20
	_fireball_mm_node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_fireball_mm_node.multimesh = _fireball_mm
	_fireball_mm_node.material_override = fb_mat
	add_child(_fireball_mm_node)

	# 2. Unified Smoke MultiMesh (SmokeRing + SmokePush + Spike Ribbons + AfterSmoke)
	_smoke_mat = ShaderMaterial.new()
	_smoke_mat.shader = SMOKE_SHADER
	_smoke_mat.render_priority = RenderOrder.WORLD_TRANSPARENT
	_smoke_mat.set_shader_parameter("noise_texture", noise_tex)

	_smoke_mm = MultiMesh.new()
	_smoke_mm.transform_format = MultiMesh.TRANSFORM_3D
	_smoke_mm.use_custom_data = true
	_smoke_mm.mesh = quad
	_smoke_mm.instance_count = MAX_SMOKE_PUFFS
	_smoke_mm.visible_instance_count = 0

	_smoke_mm_node = MultiMeshInstance3D.new()
	_smoke_mm_node.name = "BlastSmoke"
	_smoke_mm_node.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	_smoke_mm_node.sorting_offset = -0.15
	_smoke_mm_node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_smoke_mm_node.multimesh = _smoke_mm
	_smoke_mm_node.material_override = _smoke_mat
	add_child(_smoke_mm_node)
	_update_smoke_voxel_light()

	# 3. SparkShower + Spike Leading Spark Heads MultiMesh
	if _embers_enabled:
		var ember_mat := ShaderMaterial.new()
		ember_mat.shader = EMBER_SHADER
		ember_mat.render_priority = RenderOrder.WORLD_TRANSPARENT
		ember_mat.set_shader_parameter("noise_texture", noise_tex)

		_ember_mm = MultiMesh.new()
		_ember_mm.transform_format = MultiMesh.TRANSFORM_3D
		_ember_mm.use_custom_data = true
		_ember_mm.mesh = quad
		_ember_mm.instance_count = SPARK_SHOWER_COUNT + SPIKE_TRACER_COUNT
		_ember_mm.visible_instance_count = 0

		_ember_mm_node = MultiMeshInstance3D.new()
		_ember_mm_node.name = "BlastSparks"
		_ember_mm_node.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
		_ember_mm_node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_ember_mm_node.multimesh = _ember_mm
		_ember_mm_node.material_override = ember_mat
		add_child(_ember_mm_node)

	# 4. Dark 1/16 m Pebbles MultiMesh
	var debris_mat := StandardMaterial3D.new()
	debris_mat.albedo_color = Color(0.14, 0.12, 0.11, 1.0)
	debris_mat.roughness = 0.95
	_debris_mm = MultiMesh.new()
	_debris_mm.transform_format = MultiMesh.TRANSFORM_3D
	_debris_mm.mesh = _get_shared_debris_box()
	_debris_mm.instance_count = PEBBLE_COUNT
	_debris_mm.visible_instance_count = 0

	_debris_mm_node = MultiMeshInstance3D.new()
	_debris_mm_node.name = "BlastPebbles"
	_debris_mm_node.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	_debris_mm_node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_debris_mm_node.multimesh = _debris_mm
	_debris_mm_node.material_override = debris_mat
	add_child(_debris_mm_node)

	# 5. Instant Glow_Fast Flash Halo
	if _glow_enabled:
		var glow_mat := ShaderMaterial.new()
		glow_mat.shader = GLOW_SHADER
		glow_mat.render_priority = RenderOrder.WORLD_TRANSPARENT

		_glow_mm = MultiMesh.new()
		_glow_mm.transform_format = MultiMesh.TRANSFORM_3D
		_glow_mm.use_custom_data = true
		_glow_mm.mesh = quad
		_glow_mm.instance_count = 1
		_glow_mm.visible_instance_count = 1
		_glow_mm.set_instance_transform(0, Transform3D(Basis.IDENTITY, _surface_normal * 0.25))
		_glow_mm.set_instance_custom_data(0, Color(_rng.randf(), 1.0, blast_radius * 1.15, 0.0))

		_glow_mm_node = MultiMeshInstance3D.new()
		_glow_mm_node.name = "BlastGlow"
		_glow_mm_node.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
		_glow_mm_node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_glow_mm_node.multimesh = _glow_mm
		_glow_mm_node.material_override = glow_mat
		add_child(_glow_mm_node)

	# 6. Surface-aligned Expanding Shockwave Ring
	var ring_mesh := PlaneMesh.new()
	ring_mesh.size = Vector2.ONE
	_shockwave_mat = ShaderMaterial.new()
	_shockwave_mat.shader = SHOCKWAVE_SHADER
	_shockwave_mat.render_priority = RenderOrder.WORLD_TRANSPARENT
	var ring_diam := maxf(blast_radius * 2.6, 3.2)
	_shockwave_mat.set_shader_parameter("diameter", ring_diam)
	_shockwave_mat.set_shader_parameter("progress", 0.0)

	_shockwave_node = MeshInstance3D.new()
	_shockwave_node.name = "BlastShockwave"
	_shockwave_node.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	_shockwave_node.mesh = ring_mesh
	_shockwave_node.material_override = _shockwave_mat
	_shockwave_node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var ring_basis := _tangent_basis(_surface_normal)
	_shockwave_node.basis = ring_basis.scaled_local(Vector3(ring_diam, 1.0, ring_diam))
	_shockwave_node.position = _surface_normal * 0.08
	add_child(_shockwave_node)

	# 7. Flash OmniLight3D
	if _lights_enabled:
		_base_light_energy = 11.0 * _scale_factor
		_light = OmniLight3D.new()
		_light.light_color = Color(1.0, 0.56, 0.16)
		_light.light_energy = _base_light_energy
		_light.omni_range = maxf(blast_radius * 3.5, 10.0)
		_light.shadow_enabled = false
		add_child(_light)

	_seed_explosion()
	_upload_all()

	# 8. 3D explosion boom audio
	var audio := AudioStreamPlayer3D.new()
	audio.stream = get_boom_stream()
	audio.max_distance = maxf(blast_radius * 16.0, 48.0)
	audio.unit_size = maxf(blast_radius * 2.0, 6.0)
	audio.volume_db = -2.0
	audio.pitch_scale = _rng.randf_range(0.88, 1.12)
	add_child(audio)
	audio.play()


func _seed_explosion() -> void:
	var n := _surface_normal.normalized()
	var basis := _tangent_basis(n)
	var right := basis.x
	var fwd := basis.z

	# 1. MMod Fireball_Core: 4 large, nearly stationary expanding puffs at center
	for i in CORE_FIREBALL_COUNT:
		var jitter := Vector3(
			_rng.randf_range(-0.28, 0.28),
			_rng.randf_range(-0.12, 0.32),
			_rng.randf_range(-0.28, 0.28)
		) * _scale_factor
		_b_pos.append(n * (0.28 * _scale_factor) + jitter)
		_b_vel.append(n * _rng.randf_range(0.4, 1.2) * _scale_factor + jitter * 0.8)
		_b_age.append(0.0)
		_b_life.append(_rng.randf_range(0.42, 0.72))
		_b_size_start.append(_rng.randf_range(0.75, 1.15) * _scale_factor)
		_b_size_end.append(_rng.randf_range(2.6, 3.8) * _scale_factor)
		_b_heat.append(1.0 if i == 0 else _rng.randf_range(0.72, 0.96))
		_b_roll.append(_rng.randf_range(-PI, PI))
		_b_roll_vel.append(_rng.randf_range(-0.6, 0.6))
		_b_seed.append(_rng.randf_range(0.01, 0.99))
		_b_count += 1

	# 2. MMod FlameTrailsNew: 5 high-speed ballistic spike tracers evenly fanned in the hemisphere
	for i in SPIKE_TRACER_COUNT:
		var az := (float(i) / float(SPIKE_TRACER_COUNT)) * TAU + _rng.randf_range(-0.35, 0.35)
		var elev := _rng.randf_range(0.32, 0.92) # angled outward & upward away from surface
		var lat := (right * cos(az) + fwd * sin(az)) * cos(elev)
		var dir := (lat + n * sin(elev)).normalized()
		var spd := _rng.randf_range(11.0, 19.5) * _scale_factor
		_t_pos.append(n * 0.12)
		_t_vel.append(dir * spd)
		_t_age.append(0.0)
		_t_life.append(_rng.randf_range(0.75, 1.25))
		_t_emit_accum.append(1.0) # emit immediately on frame 0
		_t_count += 1

	# 3a. MMod SmokeRing: 18 ground/surface-hugging puffs blasting radially along tangent plane
	for i in SMOKE_RING_COUNT:
		var az := (float(i) / float(SMOKE_RING_COUNT)) * TAU + _rng.randf_range(-0.18, 0.18)
		var dir := (right * cos(az) + fwd * sin(az)).normalized()
		var spd := _rng.randf_range(5.5, 9.5) * _scale_factor
		_spawn_smoke(
			n * (0.15 * _scale_factor) + dir * (0.20 * _scale_factor),
			dir * spd + n * _rng.randf_range(0.15, 0.55) * _scale_factor,
			_rng.randf_range(1.8, 3.2),
			_rng.randf_range(0.45, 0.72) * _scale_factor,
			_rng.randf_range(1.9, 3.1) * _scale_factor,
			0.18,
			2.6,
			0.35,
			_rng.randf_range(0.42, 0.62),
			_rng.randf_range(-PI, PI),
			_rng.randf_range(-0.35, 0.35),
			_rng.randf_range(0.01, 0.99)
		)

	# 3b. MMod SmokePush: 8 large buoyant central plume puffs surging upward
	for _i in SMOKE_PLUME_COUNT:
		var dir := _random_blast_dir(_rng, 0.55)
		var spd := _rng.randf_range(2.2, 5.2) * _scale_factor
		_spawn_smoke(
			n * (0.22 * _scale_factor) + dir * (0.18 * _scale_factor),
			dir * spd + Vector3.UP * (_rng.randf_range(1.5, 3.2) * _scale_factor),
			_rng.randf_range(2.6, 4.2),
			_rng.randf_range(0.65, 1.05) * _scale_factor,
			_rng.randf_range(2.6, 4.2) * _scale_factor,
			1.55,
			1.9,
			0.75,
			_rng.randf_range(0.48, 0.70),
			_rng.randf_range(-PI, PI),
			_rng.randf_range(-0.28, 0.28),
			_rng.randf_range(0.01, 0.99)
		)

	# 4. MMod SparkShower: brief, punchy 0.25-0.55s radial spark burst
	if _embers_enabled:
		for _i in SPARK_SHOWER_COUNT:
			var dir := _random_blast_dir(_rng, 0.75)
			var spd := _rng.randf_range(8.5, 18.0) * _scale_factor
			_e_pos.append(dir * (0.12 * _scale_factor))
			_e_vel.append(dir * spd)
			_e_age.append(0.0)
			_e_life.append(_rng.randf_range(0.25, 0.55))
			_e_h.append(0.125 if _rng.randf() < 0.45 else 0.0625)
			_e_seed.append(_rng.randf_range(0.01, 0.99))
			_e_count += 1

	# 5. MMod Shit: small dark 1/16 m pebbles flying out under heavy gravity
	for _i in PEBBLE_COUNT:
		var dir := _random_blast_dir(_rng, 0.65)
		var spd := _rng.randf_range(5.5, 12.5) * _scale_factor
		_d_pos.append(dir * (0.15 * _scale_factor))
		_d_vel.append(dir * spd)
		_d_rot.append(Vector3(_rng.randf() * TAU, _rng.randf() * TAU, _rng.randf() * TAU))
		_d_rot_vel.append(Vector3(_rng.randf_range(-10.0, 10.0), _rng.randf_range(-10.0, 10.0), _rng.randf_range(-10.0, 10.0)))
		_d_age.append(0.0)
		_d_life.append(_rng.randf_range(0.95, 1.85))
		_d_size.append(_rng.randf_range(0.0625, 0.125) * clampf(_scale_factor, 0.85, 1.5))
		_d_count += 1


func _spawn_smoke(
	p: Vector3,
	v: Vector3,
	life_s: float,
	s_start: float,
	s_end: float,
	buoy: float,
	drag_k: float,
	warm_tint: float,
	base_alpha: float,
	roll: float,
	roll_v: float,
	seed_v: float
) -> void:
	if _s_count >= MAX_SMOKE_PUFFS:
		return
	var idx := _s_count
	_s_pos[idx] = p
	_s_vel[idx] = v
	_s_age[idx] = 0.0
	_s_life[idx] = maxf(life_s, 0.1)
	_s_size_start[idx] = s_start
	_s_size_end[idx] = s_end
	_s_buoy[idx] = buoy
	_s_drag[idx] = drag_k
	_s_warm[idx] = warm_tint
	_s_alpha[idx] = base_alpha
	_s_roll[idx] = roll
	_s_roll_vel[idx] = roll_v
	_s_seed[idx] = seed_v
	_s_count = idx + 1


func _remove_smoke_at(idx: int) -> void:
	var last := _s_count - 1
	if idx != last:
		_s_pos[idx] = _s_pos[last]
		_s_vel[idx] = _s_vel[last]
		_s_age[idx] = _s_age[last]
		_s_life[idx] = _s_life[last]
		_s_size_start[idx] = _s_size_start[last]
		_s_size_end[idx] = _s_size_end[last]
		_s_buoy[idx] = _s_buoy[last]
		_s_drag[idx] = _s_drag[last]
		_s_warm[idx] = _s_warm[last]
		_s_alpha[idx] = _s_alpha[last]
		_s_roll[idx] = _s_roll[last]
		_s_roll_vel[idx] = _s_roll_vel[last]
		_s_seed[idx] = _s_seed[last]
	_s_count = last


func _process(delta: float) -> void:
	_elapsed += delta
	var clamped_dt := minf(delta, 0.05)
	_vlight_accum += clamped_dt
	if _vlight_accum >= 0.25:
		_vlight_accum = 0.0
		_update_smoke_voxel_light()

	# Shockwave ring
	if _shockwave_node != null and _shockwave_mat != null:
		var st := clampf(_elapsed / SHOCKWAVE_DURATION, 0.0, 1.0)
		_shockwave_mat.set_shader_parameter("progress", ease(st, 0.30))
		_shockwave_node.visible = st < 1.0

	# Glow_Fast flash
	if _glow_mm_node != null and _glow_mm != null:
		var gt := clampf(_elapsed / (FLASH_DURATION * 1.35), 0.0, 1.0)
		var mag := (1.0 - gt) * (1.0 - gt)
		_glow_mm.set_instance_custom_data(0, Color(0.37, mag, blast_radius * lerpf(0.95, 1.65, gt), 0.0))
		_glow_mm_node.visible = gt < 1.0

	# Flash OmniLight3D
	if _light != null:
		var lt := clampf(_elapsed / (FLASH_DURATION * 1.45), 0.0, 1.0)
		_light.light_energy = lerpf(_base_light_energy, 0.0, lt * lt)
		_light.visible = lt < 1.0

	# 1. Step central Fireball_Core
	var any_fireball := false
	for i in _b_count:
		var a := _b_age[i] + clamped_dt
		_b_age[i] = a
		if a >= _b_life[i]:
			continue
		any_fireball = true
		var v := _b_vel[i]
		v *= exp(-3.5 * clamped_dt)
		v.y += 1.2 * clamped_dt
		_b_pos[i] = _b_pos[i] + v * clamped_dt
		_b_vel[i] = v
		_b_roll[i] = _b_roll[i] + _b_roll_vel[i] * clamped_dt

	# 2. Step MMod FlameTrailsNew ballistic spike tracers & paint dense orange->grey ribbons
	var any_tracer := false
	for i in _t_count:
		var a := _t_age[i] + clamped_dt
		_t_age[i] = a
		if a >= _t_life[i]:
			continue
		any_tracer = true
		var v := _t_vel[i]
		v.y -= 19.5 * clamped_dt
		v *= exp(-1.15 * clamped_dt)
		_t_pos[i] = _t_pos[i] + v * clamped_dt
		_t_vel[i] = v

		# Emit dense ribbon (~42 puffs/sec) along the ballistic arc
		var t_norm := clampf(a / maxf(_t_life[i], 0.01), 0.0, 1.0)
		_t_emit_accum[i] = _t_emit_accum[i] + 42.0 * clamped_dt
		var spawns := mini(int(_t_emit_accum[i]), 3)
		_t_emit_accum[i] = _t_emit_accum[i] - float(spawns)
		for _s in spawns:
			# Early arc = hotter fiery orange spikes; late arc = cooler trailing smoke wisps
			var warm := clampf(1.0 - t_norm * 0.75, 0.20, 1.0)
			var start_sz := lerpf(0.32, 0.16, t_norm) * _scale_factor
			var end_sz := lerpf(1.05, 0.52, t_norm) * _scale_factor
			_spawn_smoke(
				_t_pos[i] + Vector3(_rng.randf_range(-0.05, 0.05), _rng.randf_range(-0.05, 0.05), _rng.randf_range(-0.05, 0.05)),
				v * 0.08 + Vector3(_rng.randf_range(-0.25, 0.25), _rng.randf_range(-0.15, 0.25), _rng.randf_range(-0.25, 0.25)),
				_rng.randf_range(0.75, 1.20),
				start_sz,
				end_sz,
				0.25,
				2.8,
				warm,
				_rng.randf_range(0.45, 0.68),
				_rng.randf_range(-PI, PI),
				_rng.randf_range(-0.6, 0.6),
				_rng.randf_range(0.01, 0.99)
			)

	# 3. Delayed MMod AfterSmoke emitter (smoldering black wisps after main blast clears)
	var after_smoke_active := _elapsed >= AFTER_SMOKE_DELAY and _elapsed < (AFTER_SMOKE_DELAY + AFTER_SMOKE_DURATION)
	if after_smoke_active:
		_after_smoke_accum += AFTER_SMOKE_RATE * clamped_dt
		var aspawns := mini(int(_after_smoke_accum), 2)
		_after_smoke_accum -= float(aspawns)
		for _k in aspawns:
			var jitter := Vector3(_rng.randf_range(-0.45, 0.45), 0.12, _rng.randf_range(-0.45, 0.45)) * _scale_factor
			_spawn_smoke(
				jitter,
				Vector3(_rng.randf_range(-0.25, 0.25), _rng.randf_range(0.65, 1.15), _rng.randf_range(-0.25, 0.25)),
				_rng.randf_range(2.6, 3.4),
				_rng.randf_range(0.55, 0.85) * _scale_factor,
				_rng.randf_range(2.0, 3.1) * _scale_factor,
				0.35,
				0.65,
				0.0, # pure dark smoldering smoke
				_rng.randf_range(0.28, 0.46),
				_rng.randf_range(-PI, PI),
				_rng.randf_range(-0.22, 0.22),
				_rng.randf_range(0.01, 0.35)
			)

	# Step unified smoke pool (swap-remove dead puffs)
	var si := _s_count - 1
	while si >= 0:
		var a := _s_age[si] + clamped_dt
		if a >= _s_life[si]:
			_remove_smoke_at(si)
			si -= 1
			continue
		_s_age[si] = a
		var v := _s_vel[si]
		v *= exp(-_s_drag[si] * clamped_dt)
		v.y += _s_buoy[si] * clamped_dt
		_s_pos[si] = _s_pos[si] + v * clamped_dt
		_s_vel[si] = v
		_s_roll[si] = _s_roll[si] + _s_roll_vel[si] * clamped_dt
		si -= 1

	# 4. Step SparkShower
	for i in _e_count:
		var a := _e_age[i] + clamped_dt
		_e_age[i] = a
		if a >= _e_life[i]:
			continue
		var v := _e_vel[i]
		v.y -= 13.0 * clamped_dt
		v *= exp(-1.6 * clamped_dt)
		_e_pos[i] = _e_pos[i] + v * clamped_dt
		_e_vel[i] = v

	# 5. Step Pebbles
	for i in _d_count:
		var a := _d_age[i] + clamped_dt
		_d_age[i] = a
		if a >= _d_life[i]:
			continue
		var v := _d_vel[i]
		v.y -= 16.5 * clamped_dt
		v *= exp(-0.75 * clamped_dt)
		_d_pos[i] = _d_pos[i] + v * clamped_dt
		_d_vel[i] = v
		_d_rot[i] = _d_rot[i] + _d_rot_vel[i] * clamped_dt

	_upload_all()

	var waiting_after_smoke := _elapsed < (AFTER_SMOKE_DELAY + AFTER_SMOKE_DURATION)
	if (not any_fireball and not any_tracer and not waiting_after_smoke and _s_count == 0 and _elapsed >= SHOCKWAVE_DURATION) or _elapsed >= MAX_DURATION:
		queue_free()


func _upload_all() -> void:
	# 1. Central Fireball_Core
	if _fireball_mm != null and _fireball_mm_node != null:
		var bw := 0
		for i in _b_count:
			var a := _b_age[i]
			var lt := _b_life[i]
			if a >= lt:
				continue
			var age_norm := clampf(a / maxf(lt, 0.001), 0.0, 1.0)
			var sz := lerpf(_b_size_start[i], _b_size_end[i], ease(age_norm, 0.32))
			_fireball_mm.set_instance_transform(bw, Transform3D(Basis.from_scale(Vector3(sz, sz, 1.0)), _b_pos[i]))
			_fireball_mm.set_instance_custom_data(bw, Color(age_norm, _b_heat[i], _b_roll[i], _b_seed[i]))
			bw += 1
		_fireball_mm.visible_instance_count = bw
		_fireball_mm_node.visible = bw > 0
		if _fireball_mm_node.visible:
			var pad := maxf(blast_radius * 2.5, 6.0)
			_fireball_mm_node.custom_aabb = AABB(Vector3(-pad, -pad, -pad), Vector3.ONE * pad * 2.0)

	# 2. Unified Smoke Pool
	if _smoke_mm != null and _smoke_mm_node != null:
		var sw := mini(_s_count, _smoke_mm.instance_count)
		for i in sw:
			var age_norm := clampf(_s_age[i] / maxf(_s_life[i], 0.001), 0.0, 1.0)
			var sz := lerpf(_s_size_start[i], _s_size_end[i], ease(age_norm, 0.45))
			_smoke_mm.set_instance_transform(i, Transform3D(Basis.from_scale(Vector3(sz, sz, 1.0)), _s_pos[i]))
			var packed_w := floorf(clampf(_s_alpha[i] * 10.0, 1.0, 8.0)) + clampf(_s_seed[i], 0.01, 0.99)
			_smoke_mm.set_instance_custom_data(i, Color(age_norm, _s_warm[i], _s_roll[i], packed_w))
		_smoke_mm.visible_instance_count = sw
		_smoke_mm_node.visible = sw > 0
		if _smoke_mm_node.visible:
			var spad := maxf(blast_radius * 4.5, 14.0)
			_smoke_mm_node.custom_aabb = AABB(Vector3(-spad, -spad, -spad), Vector3.ONE * spad * 2.0)

	# 3. SparkShower + glowing leading tips of active ballistic spike tracers
	if _ember_mm != null and _ember_mm_node != null:
		var ew := 0
		var ecap := _ember_mm.instance_count
		for i in _e_count:
			if ew >= ecap:
				break
			var a := _e_age[i]
			var lt := _e_life[i]
			if a >= lt:
				continue
			var age_norm := clampf(a / maxf(lt, 0.001), 0.0, 1.0)
			_ember_mm.set_instance_transform(ew, Transform3D(Basis.from_scale(Vector3(0.0625, _e_h[i], 1.0)), _e_pos[i]))
			_ember_mm.set_instance_custom_data(ew, Color(age_norm, 0.0, 0.0, 2.0 + _e_seed[i]))
			ew += 1
		for i in _t_count:
			if ew >= ecap:
				break
			var a := _t_age[i]
			var lt := _t_life[i]
			if a >= lt:
				continue
			var age_norm := clampf(a / maxf(lt, 0.001), 0.0, 1.0)
			_ember_mm.set_instance_transform(ew, Transform3D(Basis.from_scale(Vector3(0.125, 0.125, 1.0)), _t_pos[i]))
			_ember_mm.set_instance_custom_data(ew, Color(age_norm * 0.65, 0.0, 0.0, 2.0 + float(i) * 0.17 + 0.05))
			ew += 1
		_ember_mm.visible_instance_count = ew
		_ember_mm_node.visible = ew > 0
		if _ember_mm_node.visible:
			var epad := maxf(blast_radius * 4.5, 14.0)
			_ember_mm_node.custom_aabb = AABB(Vector3(-epad, -epad, -epad), Vector3.ONE * epad * 2.0)

	# 4. Dark Pebbles
	if _debris_mm != null and _debris_mm_node != null:
		var dw := 0
		for i in _d_count:
			var a := _d_age[i]
			var lt := _d_life[i]
			if a >= lt:
				continue
			var age_norm := clampf(a / maxf(lt, 0.001), 0.0, 1.0)
			var sz := _d_size[i] * (1.0 - smoothstep(0.75, 1.0, age_norm))
			if sz <= 0.01:
				continue
			var b := Basis.from_euler(_d_rot[i]).scaled(Vector3.ONE * sz)
			_debris_mm.set_instance_transform(dw, Transform3D(b, _d_pos[i]))
			dw += 1
		_debris_mm.visible_instance_count = dw
		_debris_mm_node.visible = dw > 0
		if _debris_mm_node.visible:
			var dpad := maxf(blast_radius * 4.0, 12.0)
			_debris_mm_node.custom_aabb = AABB(Vector3(-dpad, -dpad, -dpad), Vector3.ONE * dpad * 2.0)


## Synthesizes and caches a punchy low-pass explosion boom WAV.
static func get_boom_stream() -> AudioStreamWAV:
	if _boom_stream != null:
		return _boom_stream

	var sample_rate := 22050
	var length_sec := 0.85
	var count := int(sample_rate * length_sec)
	var data := PackedByteArray()
	data.resize(count * 2)

	var rng := RandomNumberGenerator.new()
	rng.seed = 4201337
	var lp := 0.0
	var phase := 0.0

	for i in count:
		var t := float(i) / float(sample_rate)
		var env := exp(-t * 4.6)
		var thump_env := exp(-t * 14.0)
		var freq := lerpf(115.0, 28.0, clampf(t * 3.5, 0.0, 1.0))
		phase += TAU * freq / float(sample_rate)
		var sub := sin(phase) * thump_env * 0.85

		var white := rng.randf_range(-1.0, 1.0)
		var alpha := lerpf(0.32, 0.04, clampf(t * 2.2, 0.0, 1.0))
		lp = lp + alpha * (white - lp)
		var sample := clampf((sub + lp * env * 1.35) * 0.85, -1.0, 1.0)
		var pcm := int(round(sample * 32767.0))
		data[i * 2] = pcm & 0xFF
		data[i * 2 + 1] = (pcm >> 8) & 0xFF

	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = sample_rate
	wav.stereo = false
	wav.data = data
	_boom_stream = wav
	return _boom_stream


## Synthesizes and caches a short looping fuse hiss WAV.
static func get_fuse_stream() -> AudioStreamWAV:
	if _fuse_stream != null:
		return _fuse_stream

	var sample_rate := 16000
	var length_sec := 0.5
	var count := int(sample_rate * length_sec)
	var data := PackedByteArray()
	data.resize(count * 2)

	var rng := RandomNumberGenerator.new()
	rng.seed = 9001
	var prev := 0.0

	for i in count:
		var white := rng.randf_range(-1.0, 1.0)
		var hp := white - prev * 0.65
		prev = white
		var crackle := 1.8 if rng.randf() < 0.015 else 1.0
		var sample := clampf(hp * 0.28 * crackle, -1.0, 1.0)
		var pcm := int(round(sample * 32767.0))
		data[i * 2] = pcm & 0xFF
		data[i * 2 + 1] = (pcm >> 8) & 0xFF

	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = sample_rate
	wav.stereo = false
	wav.loop_mode = AudioStreamWAV.LOOP_FORWARD
	wav.loop_begin = 0
	wav.loop_end = count
	wav.data = data
	_fuse_stream = wav
	return _fuse_stream

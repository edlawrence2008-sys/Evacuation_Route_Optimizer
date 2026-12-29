@tool
extends CharacterBody3D

# Step-up sweeps and the typed trace result are adapted from GoldGdt by
# ratmarrow (MIT, https://github.com/ratmarrow/GoldGdt), which in turn credits
# Q_Move by Btan2 and Godot-Math-Lib by sinewave. Stair corner support and the
# post-slide snap-down follow SimpleFPSController by MajikayoGames (CC0). See
# docs/PLAYER_MOVEMENT.md for what was taken and how it is tuned here.

const ACOUSTIC_BUS_POOL = preload("res://addons/acoustic_raytracer/acoustic_bus_pool.gd")

# --- Node References ---
@onready var head = $head
@onready var camera = $head/CameraSmooth/Camera3D
@onready var camera_smooth = $head/CameraSmooth
@onready var collision_shape = $CollisionShape3D
@onready var sfx_step = $step
@onready var sfx_slide_loop = $slide
@onready var sfx_slide_start = $SlideStart
@onready var sfx_jump = $Jump
@onready var sfx_wall_jump = $WallJump
@onready var sfx_wall_run_start = $WallRunStart
@onready var sfx_wall_slide_loop = $WallRunStart
@onready var sfx_land = $GenericLandImpact

# --- Health Settings ---
@export_group("Health")
@onready var health_component: HealthComponent = $HealthComponent

# --- Audio ---
@export_group("Audio")
## Footstep clips picked at random while walking or sprinting. Add more entries
## here to widen the variation without touching the movement code.
@export var step_sounds: Array[AudioStream] = [
	preload("res://sounds/entities/player/step.mp3"),
	preload("res://sounds/entities/player/step_1.mp3"),
	preload("res://sounds/entities/player/step_2.mp3"),
	preload("res://sounds/entities/player/step_3.mp3"),
]
## Total footstep voices built at startup. Two per clip gives each clip time to
## ring out before its voice is reused, so steps never get skipped.
@export_range(2, 16) var step_voice_count: int = 8
## Round-robin voices built at startup so a step is never skipped while the
## previous clip is still ringing out.
var _step_voices: Array[AudioStreamPlayer3D] = []
var _next_step_voice: int = 0
var _step_base_volume_db: float = 0.0
## Optional user-supplied per-material footstep clips loaded from
## `res://sounds/footsteps/<group>/`.
var _material_step_clips: Dictionary = {}
var _material_step_indices: Dictionary = {}

## Per-material pitch and volume tuning applied to default footstep clips when
## dedicated material clips are not present in `res://sounds/footsteps/<group>/`.
const MATERIAL_STEP_PROFILES := {
	&"concrete": { "pitch_min": 0.94, "pitch_max": 1.06, "vol_db": 0.0 },
	&"tile":     { "pitch_min": 1.10, "pitch_max": 1.24, "vol_db": 1.0 },
	&"metal":    { "pitch_min": 1.18, "pitch_max": 1.34, "vol_db": 2.0 },
	&"glass":    { "pitch_min": 1.25, "pitch_max": 1.42, "vol_db": 0.5 },
	&"wood":     { "pitch_min": 0.84, "pitch_max": 0.96, "vol_db": -0.5 },
	&"carpet":   { "pitch_min": 0.68, "pitch_max": 0.78, "vol_db": -6.0 },
	&"grass":    { "pitch_min": 0.72, "pitch_max": 0.84, "vol_db": -4.5 },
	&"dirt":     { "pitch_min": 0.76, "pitch_max": 0.88, "vol_db": -3.0 },
	&"water":    { "pitch_min": 0.62, "pitch_max": 0.76, "vol_db": -2.0 },
}

# --- Camera Settings ---
@export_group("Camera")
## Degrees of camera roll at full sideways input. Positive rolls into the
## strafe direction; the settings menu overrides this through
## PerformanceSettings.
@export var view_roll: float = 1.0
var _view_roll_current: float = 0.0

# --- Movement Settings ---
## All movement, camera and crouch values live in one resource, so a test map,
## a settings preset or a movement experiment can swap the whole profile without
## editing this script. See resources/movement_parameters.gd.
@export var parameters: MovementParameters = MovementParameters.new()

@export_group("Spawn View")
## When true, yaw/pitch below are applied on ready and previewed in the editor.
@export var apply_start_view: bool = false
## Yaw in degrees applied to the body.
@export var start_view_yaw: float = 0.0
## Pitch in degrees applied to the camera.
@export_range(-89.0, 89.0) var start_view_pitch: float = 0.0

# --- Ledge State ---
var is_on_ledge = false
var ledge_y_position = 0.0
var mantle_timer = 0.0 

# --- Slide State ---
var is_sliding = false
var slide_vector = Vector3.ZERO

# --- Wall Run State ---
var can_wall_jump = true
var last_wall_normal = Vector3.ZERO
var current_wall_side = "none"
var wall_stamina: float = 0.0
var penalty_timer = 0.0

# --- Visual State ---
var camera_x_rotation = 0.0
## Set while a held tool (physics-gun rotation) owns the mouse. Player look is
## suppressed but movement stays live.
var camera_look_locked: bool = false
var camera_tween : Tween
var damage_tween : Tween

# --- Bunny Hop State ---
var bhop_chain: int = 0

# --- Zoom State ---
var is_zooming = false

# --- Noclip State ---
var cam_aligned_wish_dir: Vector3 = Vector3.ZERO
var noclip_speed_mult: float = 1.0
var noclip: bool = false

# --- Step State ---
## Last step-up delta, exposed to the movement debug overlay.
var _last_step_delta: Vector3 = Vector3.ZERO
## True when the last tick was snapped down onto a step, so descending stairs
## can chain snaps without a one-frame airborne state between treads.
var _snapped_down_last_frame: bool = false

# --- Debug State ---
var _movement_input: Vector2 = Vector2.ZERO
var _wish_dir: Vector3 = Vector3.ZERO
var _debug_overlay: MovementDebugOverlay

# Internal state
var gravity = ProjectSettings.get_setting("physics/3d/default_gravity")
## Derived from gravity in _ready so the apex stays at parameters.jump_height
## if gravity is retuned.
var jump_velocity: float = 0.0
var was_on_floor = true
var is_wall_running = false
var wall_normal = Vector3.ZERO
var _jumped_this_frame: bool = false
var t_bob = 0.0
var last_bob_y = 0.0

# --- State Variables ---
const CUBE_GRAVITY = preload("res://addons/cubic_worlds/CubeGravity.gd")
var is_dead: bool = false
var movement_enabled: bool = true
var cube_gravity_enabled: bool = false
var cube_gravity_config: Dictionary = {}
var _cube_gravity_strength: float = 1.0
var _cube_in_space: bool = false


func configure_cube_gravity(config: Dictionary) -> void:
	var enabled: bool = bool(config.get("enabled", false))
	cube_gravity_enabled = enabled
	cube_gravity_config = config.duplicate(true) if enabled else {}
	_cube_gravity_strength = float(config.get("gravity_scale", 1.0)) if enabled else 1.0
	_cube_in_space = false
	if not enabled:
		up_direction = Vector3.UP
		if is_inside_tree():
			global_transform.basis = CUBE_GRAVITY.align_basis_up(
				global_transform.basis, Vector3.UP, 1.0
			)


func _update_cube_gravity(delta: float) -> void:
	var sample: Dictionary = CUBE_GRAVITY.sample(global_position, cube_gravity_config)
	_cube_gravity_strength = float(sample.get("strength", 1.0))
	_cube_in_space = bool(sample.get("in_space", false))
	var tilt_enabled: bool = bool(cube_gravity_config.get("edge_camera_tilt", true))
	var target_up: Vector3 = (
		sample["up"]
		if (tilt_enabled or not is_on_floor())
		else sample["face_up"]
	)
	var rate: float = 10.0 if tilt_enabled else 16.0
	global_transform.basis = CUBE_GRAVITY.align_basis_up(
		global_transform.basis,
		target_up,
		clampf(delta * rate, 0.0, 1.0)
	)
	up_direction = global_transform.basis.y.normalized()

func _ready():
	if parameters == null:
		parameters = MovementParameters.new()
	if not Engine.is_editor_hint():
		_setup_wind_streaks_overlay()

	# Editor preview: apply only the spawn view; none of the runtime setup runs.
	if Engine.is_editor_hint():
		_apply_start_view()
		return

	jump_velocity = sqrt(2.0 * gravity * parameters.jump_height)
	wall_stamina = parameters.max_wall_stamina

	# Voxel slopes and stairs should not change horizontal speed, and highlighting
	# this here keeps the setting with the controller rather than the scene.
	floor_constant_speed = true

	Input.set_mouse_mode(Input.MOUSE_MODE_CAPTURED)
	# GoldGdt disables accumulated input so look deltas arrive per event instead
	# of being batched into one oversized motion.
	Input.set_use_accumulated_input(false)
	add_to_group("player")

	if health_component:
		health_component.health_depleted.connect(_on_player_death)
		health_component.damaged.connect(_on_player_damaged)

	_apply_start_view()
	_setup_movement_debug()
	_setup_step_voices()
	_setup_acoustic_buses()


func _setup_acoustic_buses() -> void:
	var reverb_bus: StringName = ACOUSTIC_BUS_POOL.get_reverb_bus()
	for voice in _step_voices:
		if is_instance_valid(voice):
			voice.bus = reverb_bus
	for sfx in [sfx_slide_loop, sfx_slide_start, sfx_jump, sfx_wall_jump, sfx_wall_run_start, sfx_land]:
		if is_instance_valid(sfx):
			sfx.bus = reverb_bus


func _process(delta: float) -> void:
	if Engine.is_editor_hint() and apply_start_view:
		_apply_start_view()
		return
	_update_seismic_camera_shake(delta)


func _update_seismic_camera_shake(delta: float) -> void:
	if camera_smooth == null or not is_inside_tree():
		return
	var tree := get_tree()
	if tree == null:
		return
	var quake := tree.get_first_node_in_group("earthquake_system")
	if quake == null or not is_instance_valid(quake) or not quake.has_method("is_shaking") or not bool(quake.call("is_shaking")):
		if camera_smooth.position.length_squared() > 0.00001:
			camera_smooth.position = camera_smooth.position.lerp(Vector3.ZERO, minf(delta * 12.0, 1.0))
		if absf(camera_smooth.rotation.z) > 0.0001:
			camera_smooth.rotation.z = lerpf(camera_smooth.rotation.z, 0.0, minf(delta * 12.0, 1.0))
		return

	var accel: Vector3 = quake.call("get_ground_acceleration")
	var intensity_g: float = float(quake.call("get_intensity_at", global_position))
	var scale_pos := clampf(intensity_g * 0.22, 0.0, 0.16)
	var target_offset := Vector3(
		clampf(accel.x * 0.025, -scale_pos, scale_pos),
		clampf(accel.y * 0.02, -scale_pos * 0.7, scale_pos * 0.7),
		clampf(accel.z * 0.025, -scale_pos, scale_pos)
	)
	var target_roll := clampf(accel.x * 0.006, -0.045, 0.045)
	camera_smooth.position = camera_smooth.position.lerp(target_offset, minf(delta * 18.0, 1.0))
	camera_smooth.rotation.z = lerpf(camera_smooth.rotation.z, target_roll, minf(delta * 18.0, 1.0))


## Applies the optional spawn orientation, also used by the editor preview.
func _apply_start_view() -> void:
	if not apply_start_view:
		return

	rotation.y = deg_to_rad(start_view_yaw)
	camera_x_rotation = clampf(
		deg_to_rad(start_view_pitch),
		deg_to_rad(-89.0),
		deg_to_rad(89.0)
	)

	if camera != null:
		camera.rotation.x = camera_x_rotation


func _setup_movement_debug() -> void:
	_debug_overlay = MovementDebugOverlay.new()
	var start_open := parameters.show_movement_debug and OS.is_debug_build()
	_debug_overlay.setup(self, start_open)
	add_child(_debug_overlay)


## Builds the footstep voice pool from the scene's `step` player, so each clip
## can ring out independently instead of blocking the next step.
func _setup_step_voices() -> void:
	_step_voices.clear()
	_next_step_voice = 0
	if sfx_step != null:
		_step_base_volume_db = sfx_step.volume_db
	_load_material_step_clips()

	if step_sounds.is_empty():
		_step_voices.append(sfx_step)
		return

	var voice_count := maxi(step_voice_count, step_sounds.size())

	for i in range(voice_count):
		var voice: AudioStreamPlayer3D

		if i == 0:
			voice = sfx_step
		else:
			voice = sfx_step.duplicate() as AudioStreamPlayer3D
			voice.name = "step_%d" % (i + 1)
			add_child(voice)

		# Interleave the clips so consecutive steps use different sounds and a
		# voice is only reused after the whole set has cycled.
		voice.stream = step_sounds[i % step_sounds.size()]
		_step_voices.append(voice)


func _load_material_step_clips() -> void:
	_material_step_clips.clear()
	_material_step_indices.clear()
	for group_name: StringName in MATERIAL_STEP_PROFILES:
		var dir_path := "res://sounds/footsteps/%s" % String(group_name)
		var dir := DirAccess.open(dir_path)
		if dir == null:
			continue
		var clips: Array[AudioStream] = []
		dir.list_dir_begin()
		var fname := dir.get_next()
		while not fname.is_empty():
			if not dir.current_is_dir():
				var lower := fname.to_lower()
				if lower.ends_with(".ogg") or lower.ends_with(".wav") or lower.ends_with(".mp3"):
					var stream := ResourceLoader.load(dir_path + "/" + fname) as AudioStream
					if stream != null:
						clips.append(stream)
			fname = dir.get_next()
		dir.list_dir_end()
		if not clips.is_empty():
			_material_step_clips[group_name] = clips
			_material_step_indices[group_name] = 0


## Release active audio playbacks so shutdown does not report leaked MP3
## streams (Godot keeps a playback reference while a sound is playing).
func _exit_tree() -> void:
	for child in get_children():
		if child is AudioStreamPlayer3D:
			child.stop()
			child.stream = null

func _input(event):
	if Engine.is_editor_hint() or is_dead:
		return

	if event is InputEventMouseMotion and Input.get_mouse_mode() == Input.MOUSE_MODE_CAPTURED:
		if camera_look_locked:
			return
		# Normalising by the root's final transform keeps look speed the same
		# across window sizes and content-scale settings (GoldGdt does this).
		var mouse_motion: Vector2 = event.xformed_by(
			get_tree().root.get_final_transform()
		).relative
		var current_sensitivity = parameters.sensitivity * (0.5 if is_zooming else 1.0)
		# Yaw turns around the body's local up axis so side-to-side look works
		# identically on all 6 faces of a cubic world (including side & bottom faces).
		rotate_object_local(Vector3.UP, -mouse_motion.x * current_sensitivity)
		camera_x_rotation -= mouse_motion.y * current_sensitivity
		camera_x_rotation = clamp(camera_x_rotation, deg_to_rad(-89), deg_to_rad(89))

	if (
		_can_adjust_noclip_speed()
		and event is InputEventMouseButton
		and event.pressed
	):
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			noclip_speed_mult = clampf(
				noclip_speed_mult + parameters.noclip_speed_step,
				parameters.noclip_min_speed_mult,
				parameters.noclip_max_speed_mult
			)
			get_viewport().set_input_as_handled()
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			noclip_speed_mult = clampf(
				noclip_speed_mult - parameters.noclip_speed_step,
				parameters.noclip_min_speed_mult,
				parameters.noclip_max_speed_mult
			)
			get_viewport().set_input_as_handled()

func _physics_process(delta):
	if Engine.is_editor_hint():
		return

	RenderingServer.global_shader_parameter_set(&"player_world_pos", global_position)
	_update_npc_grass_pushers()

	if is_dead:
		_update_view_roll(0.0, delta)
		if not is_on_floor():
			velocity.y -= gravity * delta
		velocity.x = lerp(velocity.x, 0.0, delta * 4.0)
		velocity.z = lerp(velocity.z, 0.0, delta * 4.0)
		move_and_slide()
		return
	# Freeze the player when the inventory or console owns the cursor.
	if not movement_enabled:
		_update_view_roll(0.0, delta)
		move_and_slide()
		return

	_jumped_this_frame = false

	if cube_gravity_enabled:
		_update_cube_gravity(delta)

	var input_dir = Input.get_vector("left", "right", "up", "down")
	var direction = (global_transform.basis * Vector3(input_dir.x, 0, input_dir.y)).normalized()
	cam_aligned_wish_dir = (camera.global_transform.basis * Vector3(input_dir.x, 0, input_dir.y)).normalized()
	_movement_input = input_dir
	_wish_dir = direction
	_update_view_roll(input_dir.x, delta)

	handle_noclip(delta)
	if noclip: return

	if cube_gravity_enabled and _cube_in_space:
		var thrust_up: float = 0.0
		if Input.is_action_pressed("jump"):
			thrust_up += 1.0
		if Input.is_action_pressed("crouch"):
			thrust_up -= 1.0
		var space_speed: float = parameters.sprint_speed * 1.4
		var desired_vel: Vector3 = (
			cam_aligned_wish_dir * space_speed
			+ up_direction * thrust_up * space_speed
		)
		var drag: float = 4.5 if desired_vel.length_squared() > 0.01 else 1.5
		velocity = velocity.lerp(desired_vel, clampf(delta * drag, 0.0, 1.0))
		move_and_slide()
		_handle_visuals(delta)
		return

	_update_stamina(delta)

	var is_standard_up: bool = (not cube_gravity_enabled) or up_direction.dot(Vector3.UP) > 0.99
	if is_standard_up:
		handle_wall_run_logic(delta, direction)
		handle_slide_logic(delta, direction)
		handle_ledge_logic()
	else:
		is_wall_running = false
		is_on_ledge = false
		if is_sliding:
			_exit_slide()
	handle_zoom_logic()

	# Landing is handled before a fresh jump press so holding jump through a
	# landing chains straight into the next hop without a ground-friction frame.
	if is_on_floor() and not was_on_floor:
		_handle_landing()

	if Input.is_action_just_pressed("jump"):
		_handle_jump()
	elif Input.is_action_pressed("jump") and _is_in_water():
		velocity.y = move_toward(velocity.y, 4.2, 16.0 * delta)

	was_on_floor = is_on_floor()

	_apply_movement_velocity(delta, direction, input_dir)

	var target_h = parameters.crouch_height if Input.is_action_pressed("crouch") else parameters.standing_height

	# Do not grow the capsule into a ceiling: stay crouched until there is
	# standing room above the current capsule top.
	if target_h > collision_shape.shape.height and _is_ceiling_blocked(target_h):
		target_h = collision_shape.shape.height

	collision_shape.shape.height = lerp(collision_shape.shape.height, target_h, delta * 10.0)

	if not is_on_floor() and not is_wall_running and not is_on_ledge:
		if cube_gravity_enabled:
			velocity -= up_direction * (gravity * _cube_gravity_strength * delta)
		else:
			velocity.y -= gravity * delta
		
	if mantle_timer > 0:
		mantle_timer -= delta

	# Step-up replaces this tick's move when the capsule can stand on the next
	# half-block; skipping move_and_slide avoids moving twice in one frame.
	if is_standard_up and _try_step_up(delta):
		velocity.y = 0.0
		_snapped_down_last_frame = false
	else:
		move_and_slide()
		if is_standard_up:
			_try_step_down()

	# Jolt jitters on slopes if stop-on-slope stays on while wall-strafing, so
	# only stop when there is no horizontal movement left to preserve.
	var horiz_vel: Vector3 = (
		velocity - up_direction * velocity.dot(up_direction)
		if cube_gravity_enabled
		else Vector3(velocity.x, 0.0, velocity.z)
	)
	floor_stop_on_slope = horiz_vel.length_squared() < 0.000001

	_handle_visuals(delta)

# --- Noclip ---
## Mouse-wheel speed changes belong to active gameplay noclip only. Menus and
## the console release the mouse cursor, so they never adjust the fly speed.
func _can_adjust_noclip_speed() -> bool:
	return (
		parameters.debug_mode
		and noclip
		and movement_enabled
		and not is_dead
		and Input.get_mouse_mode() == Input.MOUSE_MODE_CAPTURED
	)


func handle_noclip(delta: float):
	if not parameters.debug_mode: return

	if Input.is_action_just_pressed("ui_noclip"):
		noclip = !noclip
		_cancel_mantle()
		collision_shape.disabled = noclip
		velocity = Vector3.ZERO

	if noclip:
		var noclip_speed: float = parameters.noclip_base_speed * noclip_speed_mult
		var vertical_input: float = 0.0
		if Input.is_action_pressed("jump"):
			vertical_input += 1.0
		if Input.is_action_pressed("crouch"):
			vertical_input -= 1.0
		# Vertical flight uses the same scroll-adjusted speed as horizontal
		# flight, so jump/crouch feel identical to forward movement.
		velocity = (
			cam_aligned_wish_dir * noclip_speed
			+ Vector3.UP * vertical_input * noclip_speed
		)
		global_position += velocity * delta
		velocity = Vector3.ZERO
		_handle_visuals(delta)

# --- Health Callbacks ---
func _on_player_damaged(_amount: float):
	if is_dead: return
	
	_play_sfx(sfx_land, 0.7, 0.9)
	if camera_tween: camera_tween.kill()

	var tilt_dir = 1 if randf() > 0.5 else -1

	camera_tween = create_tween().set_parallel(true)
	camera_tween.tween_property(camera, "position:y", -0.1, 0.1)
	camera_tween.tween_property(camera, "rotation:z", deg_to_rad(5) * tilt_dir, 0.1)
	camera_tween.chain().tween_property(camera, "position:y", 0.0, 0.3)
	camera_tween.chain().tween_property(camera, "rotation:z", 0.0, 0.3)

func _on_player_death():
	is_dead = true
	_cancel_mantle()
	sfx_slide_loop.stop()
	if camera_tween: camera_tween.kill()
	if damage_tween: damage_tween.kill()

	velocity.y = 0.0

	var death_tween = create_tween().set_parallel(true)
	death_tween.set_trans(Tween.TRANS_BOUNCE).set_ease(Tween.EASE_OUT)
	death_tween.tween_property(camera, "rotation:z", deg_to_rad(75), 0.8)
	death_tween.tween_property(camera, "position:y", -0.5, 0.8)
	death_tween.tween_property(camera, "position:x", 0.4, 0.8)

func _update_stamina(delta):
	if penalty_timer > 0:
		penalty_timer -= delta
		wall_stamina = move_toward(wall_stamina, parameters.max_wall_stamina, parameters.penalty_regen_rate * delta)
	else:
		wall_stamina = move_toward(wall_stamina, parameters.max_wall_stamina, parameters.stamina_regen_rate * delta)
	
	if is_on_floor() or is_on_ledge:
		can_wall_jump = true
		last_wall_normal = Vector3.ZERO
		wall_stamina = parameters.max_wall_stamina
		penalty_timer = 0.0

func _handle_landing():
	# Auto-hop: holding jump on touchdown launches again immediately and keeps
	# the horizontal speed the player arrived with (plus a small hop bonus).
	if Input.is_action_pressed("jump"):
		bhop_chain += 1
		var horizontal := Vector3(velocity.x, 0.0, velocity.z)
		var speed := minf(horizontal.length() * parameters.bhop_hop_gain, parameters.bhop_max_speed)
		if speed > 0.01:
			horizontal = horizontal.normalized() * speed
			velocity.x = horizontal.x
			velocity.z = horizontal.z
		_handle_jump()
		if _jumped_this_frame:
			return

	bhop_chain = 0
	_on_land()


func _handle_jump():
	if _jumped_this_frame:
		return
	if is_on_floor():
		if is_sliding: _exit_slide()
		# A jump from the ground starts momentum preservation, so a slide jump
		# carries its speed and a held jump can chain on landing.
		bhop_chain = maxi(bhop_chain, 1)
		_on_jump()
	elif is_on_ledge:
		_on_ledge_jump()
	elif is_wall_running and can_wall_jump and wall_stamina >= parameters.new_wall_jump_cost:
		_on_wall_jump()
	elif _is_in_water():
		if is_sliding: _exit_slide()
		_on_jump()


func _is_in_water() -> bool:
	var tree := get_tree()
	if tree == null:
		return false
	var water := tree.get_first_node_in_group("water_world")
	if water == null or not water.has_method("sample_water"):
		return false
	var sample: Variant = water.call("sample_water", global_position + Vector3.UP * 0.25)
	return sample is Dictionary and not (sample as Dictionary).is_empty()

func set_movement_enabled(enabled: bool) -> void:
	movement_enabled = enabled
	if not enabled:
		_cancel_mantle()
		velocity = Vector3.ZERO
		bhop_chain = 0
		if is_sliding:
			_exit_slide()
		if is_wall_running:
			is_wall_running = false
			_tilt_camera("none")
			sfx_wall_run_start.stop()

func _apply_movement_velocity(delta, direction, input_dir):
	if _jumped_this_frame:
		return

	if cube_gravity_enabled and up_direction.dot(Vector3.UP) < 0.99:
		var target_speed: float = parameters.walk_speed
		if Input.is_action_pressed("sprint"):
			target_speed = parameters.sprint_speed
		elif Input.is_action_pressed("crouch"):
			target_speed = parameters.crouch_speed

		var v_up: float = velocity.dot(up_direction)
		var v_horiz: Vector3 = velocity - up_direction * v_up
		if direction.length_squared() > 0.0001:
			var tangent_dir: Vector3 = (direction - up_direction * direction.dot(up_direction)).normalized()
			v_horiz = v_horiz.lerp(tangent_dir * target_speed, clampf(parameters.acceleration * delta, 0.0, 1.0))
		else:
			v_horiz = v_horiz.lerp(Vector3.ZERO, clampf(parameters.friction * delta, 0.0, 1.0))
		velocity = v_horiz + up_direction * v_up
		return

	if is_sliding:
		var slide_speed: float = maxf(
			parameters.slide_speed,
			Vector3(velocity.x, 0.0, velocity.z).length()
		)
		velocity.x = lerp(velocity.x, slide_vector.x * slide_speed, delta * parameters.slide_friction)
		velocity.z = lerp(velocity.z, slide_vector.z * slide_speed, delta * parameters.slide_friction)
		if velocity.length() < parameters.walk_speed: _exit_slide()
	elif is_on_ledge:
		velocity = Vector3.ZERO
		if input_dir.y > 0: _exit_ledge()
	elif bhop_chain > 0 and not is_on_floor() and not is_wall_running:
		_apply_bhop_air_movement(delta, direction)
	else:
		var target_speed = parameters.walk_speed

		if is_wall_running:
			# A wall run guarantees at least sprint speed, but never caps a
			# faster slide/bhop momentum.
			target_speed = maxf(
				parameters.sprint_speed,
				Vector3(velocity.x, 0.0, velocity.z).length()
			)
		elif Input.is_action_pressed("sprint"):
			target_speed = parameters.sprint_speed
		elif Input.is_action_pressed("crouch"):
			target_speed = parameters.crouch_speed
			
		if direction:
			velocity.x = lerp(velocity.x, direction.x * target_speed, parameters.acceleration * delta)
			velocity.z = lerp(velocity.z, direction.z * target_speed, parameters.acceleration * delta)
		else:
			velocity.x = lerp(velocity.x, 0.0, parameters.friction * delta)
			velocity.z = lerp(velocity.z, 0.0, parameters.friction * delta)


## Air control while a bunny-hop chain is active: keep the horizontal speed and
## turn the momentum toward the input instead of lerping straight to walk speed.
func _apply_bhop_air_movement(delta: float, direction: Vector3) -> void:
	var horizontal := Vector3(velocity.x, 0.0, velocity.z)
	var speed := minf(horizontal.length(), parameters.bhop_max_speed)

	if speed < 0.01:
		if direction != Vector3.ZERO:
			velocity.x = direction.x * parameters.walk_speed
			velocity.z = direction.z * parameters.walk_speed
		return

	if direction == Vector3.ZERO:
		velocity.x = horizontal.x
		velocity.z = horizontal.z
		return

	var current_dir := horizontal / horizontal.length()
	var turn := clampf(parameters.bhop_air_turn_rate * delta, 0.0, 1.0)
	var new_dir := current_dir.slerp(direction.normalized(), turn)
	velocity.x = new_dir.x * speed
	velocity.z = new_dir.z * speed


## Attempts one half-block step when the intended move is blocked. Returns true
## when the body moved, in which case the caller skips move_and_slide for this
## tick because the sweep already consumed the motion.
func _try_step_up(_delta: float) -> bool:
	_last_step_delta = Vector3.ZERO

	if not is_on_floor() or velocity.y > 0.1:
		return false

	var horizontal := Vector3(velocity.x, 0.0, velocity.z)
	var motion := horizontal * get_physics_process_delta_time()

	# Only try a step when the intended move actually hits a wall or riser.
	# Probing on open ground would make the long step probe lurch forward.
	var collision := move_and_collide(motion, true, 0.001)

	if collision == null:
		return false

	var collision_normal := collision.get_normal()

	# A floor/slope contact is not a step; move_and_slide handles it normally.
	if collision_normal.y > parameters.step_min_normal_y:
		return false

	# The previous move_and_slide already cancelled velocity into the obstacle,
	# so the tick's motion is often only a few centimetres. Probe along the
	# input direction and far enough for the capsule's rounded bottom to clear
	# the step face (at least a capsule radius, not one tick of speed).
	var probe_dir := horizontal.normalized()

	if _wish_dir.length_squared() > 0.0 and _wish_dir.dot(collision_normal) < 0.0:
		probe_dir = _wish_dir

	if probe_dir.length_squared() < 0.0001:
		return false

	var probe_distance := maxf(motion.length(), parameters.step_probe_distance)
	var step := StepAssist.step_delta(
		self,
		collision_shape.shape,
		collision_shape.global_position,
		probe_dir * probe_distance,
		parameters.step_height,
		parameters.step_min_normal_y
	)

	if step == Vector3.ZERO:
		return false

	global_position += step
	_last_step_delta = step
	return true


## Snaps the body down when it walks off a stair edge, so descending a 0.5 m
## staircase is not a short fall on every tread. Inspired by
## SimpleFPSController's `_snap_down_to_stairs_check` (CC0).
func _try_step_down() -> bool:
	var was_snapped := _snapped_down_last_frame
	_snapped_down_last_frame = false

	if is_on_floor() or velocity.y > 0.1:
		return false

	if not (was_on_floor or was_snapped):
		return false

	if is_wall_running or is_on_ledge:
		return false

	var collision := move_and_collide(
		Vector3.DOWN * (parameters.step_height + 0.05),
		true,
		0.001
	)

	if collision == null:
		return false

	if collision.get_normal().y < parameters.step_min_normal_y:
		return false

	var travel: Vector3 = collision.get_travel()

	if travel.length_squared() < 0.000001:
		return false

	global_position += travel
	velocity.y = 0.0
	apply_floor_snap()
	_snapped_down_last_frame = true
	return true


## True when growing the crouched capsule to `target_height` would run into
## geometry above the current capsule top (a low ceiling or one-block gap).
func _is_ceiling_blocked(target_height: float) -> bool:
	var current_height: float = collision_shape.shape.height
	var extra: float = target_height - current_height

	if extra <= 0.0:
		return false

	var radius: float = 0.25
	if collision_shape.shape is CapsuleShape3D:
		radius = (collision_shape.shape as CapsuleShape3D).radius

	# Only the volume the taller capsule would gain above the current head is
	# tested, so the floor and the body's current shape never self-collide.
	var headroom := BoxShape3D.new()
	var width: float = maxf(radius * 2.0 - 0.04, 0.05)
	headroom.size = Vector3(width, extra, width)

	var centre := global_position + Vector3.UP * (
		current_height * 0.5 + extra * 0.5 + 0.01
	)

	return Trace.overlap(
		get_world_3d(),
		headroom,
		centre,
		collision_mask,
		[get_rid()]
	)


func handle_zoom_logic():
	if Input.is_action_pressed("zoom"):
		if not is_zooming:
			_toggle_zoom(true)
	else:
		if is_zooming:
			_toggle_zoom(false)

func _toggle_zoom(active: bool):
	is_zooming = active
	var target_fov = parameters.zoom_fov if active else parameters.default_fov
	
	var zoom_tween = create_tween()
	zoom_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	zoom_tween.tween_property(camera, "fov", target_fov, parameters.zoom_speed)

func handle_slide_logic(_delta, direction):
	var crouch_input = Input.is_action_pressed("crouch")
	if crouch_input and is_on_floor() and velocity.length() > parameters.walk_speed:
		if not is_sliding: _enter_slide(direction)
	if not crouch_input and is_sliding:
		_exit_slide()

func _enter_slide(dir):
	is_sliding = true
	slide_vector = dir if dir != Vector3.ZERO else -head.global_transform.basis.z
	if camera_tween: camera_tween.kill()
	camera_tween = create_tween()
	camera_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	camera_tween.tween_property(camera, "rotation:z", deg_to_rad(parameters.slide_tilt), 0.3)
	_play_sfx(sfx_slide_start)
	sfx_slide_loop.play()

func _exit_slide():
	is_sliding = false
	if camera_tween: camera_tween.kill()
	camera_tween = create_tween().set_parallel(true)
	camera_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	camera_tween.tween_property(camera, "fov", parameters.default_fov, 0.3)
	camera_tween.tween_property(camera, "rotation:z", 0.0, 0.4)
	sfx_slide_loop.stop()

func handle_wall_run_logic(delta, direction):
	var left_ray := _check_wall(head.global_transform.basis.x * -1)
	var right_ray := _check_wall(head.global_transform.basis.x)
	var hit_data: Trace = left_ray if left_ray.hit else right_ray
	var is_valid_wall := hit_data.hit and absf(hit_data.normal.y) < 0.3

	if not is_on_floor() and is_valid_wall and direction.dot(-head.global_transform.basis.z) > 0:
		wall_normal = hit_data.normal
		if wall_normal.dot(last_wall_normal) < 0.9: can_wall_jump = true
		is_wall_running = true
		var new_side = "left" if left_ray.hit else "right"
		if current_wall_side != new_side:
			current_wall_side = new_side
			_tilt_camera(current_wall_side)
		velocity.y -= parameters.wall_run_gravity * delta
		velocity.y = clamp(velocity.y, -parameters.wall_run_gravity, parameters.max_wall_upward_velocity)
		if not sfx_wall_run_start.playing:
			_play_sfx(sfx_land)
			sfx_wall_run_start.play()
	else:
		if is_wall_running:
			is_wall_running = false
			_tilt_camera("none")
			current_wall_side = "none"
			if sfx_wall_run_start:
				sfx_wall_run_start.stop()
			if sfx_wall_slide_loop:
				sfx_wall_slide_loop.stop()

func _check_wall(dir: Vector3) -> Trace:
	return Trace.ray(
		get_world_3d(),
		global_position,
		global_position + dir * parameters.wall_stick_distance,
		[get_rid()],
		collision_mask
	)

# --- Visual Effects ---
func _on_jump():
	_jumped_this_frame = true
	if cube_gravity_enabled:
		var v_horiz: Vector3 = velocity - up_direction * velocity.dot(up_direction)
		velocity = v_horiz + up_direction * jump_velocity
	else:
		velocity.y = jump_velocity
	if camera_tween: camera_tween.kill()
	camera_tween = create_tween().set_parallel(true)
	camera_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	camera_tween.tween_property(camera, "rotation:z", 0.0, 0.3)
	camera_tween.tween_property(camera, "fov", 85.0, 0.1)
	camera_tween.tween_property(camera, "position:y", 0.05, 0.1)
	camera_tween.chain().set_parallel(true)
	camera_tween.tween_property(camera, "fov", parameters.default_fov, 0.3)
	camera_tween.tween_property(camera, "position:y", 0.0, 0.2)
	_play_sfx(sfx_jump)

func _on_land():
	if camera_tween: camera_tween.kill()
	camera_tween = create_tween().set_parallel(true)
	camera_tween.set_trans(Tween.TRANS_QUINT).set_ease(Tween.EASE_OUT)
	camera_tween.tween_property(camera, "rotation:z", 0.0, 0.2)
	camera_tween.tween_property(camera, "position:y", parameters.land_bounce_amount, 0.1)
	camera_tween.chain().tween_property(camera, "position:y", 0.0, 0.2)
	_play_sfx(sfx_land)

func _on_wall_jump():
	bhop_chain = 0
	velocity = (wall_normal * parameters.wall_jump_horizontal_force) + (Vector3.UP * parameters.wall_jump_vertical_force)
	penalty_timer = parameters.regen_penalty_time
	wall_stamina -= parameters.same_wall_jump_cost if wall_normal.dot(last_wall_normal) > 0.8 else parameters.new_wall_jump_cost
	last_wall_normal = wall_normal
	can_wall_jump = false 
	is_wall_running = false
	var kick_tilt = deg_to_rad(8.0) if current_wall_side == "left" else deg_to_rad(-8.0)
	current_wall_side = "none"
	if camera_tween: camera_tween.kill()
	camera_tween = create_tween().set_parallel(true)
	camera_tween.tween_property(camera, "rotation:z", kick_tilt, 0.1)
	camera_tween.chain().tween_property(camera, "rotation:z", 0.0, 0.4)
	_play_sfx(sfx_wall_jump)

func _tilt_camera(side):
	if is_sliding: return 
	var target_tilt = 0.0
	match side:
		"left": target_tilt = deg_to_rad(-parameters.wall_run_tilt)
		"right": target_tilt = deg_to_rad(parameters.wall_run_tilt)
		"none": target_tilt = 0.0
	if camera_tween: camera_tween.kill()
	camera_tween = create_tween()
	camera_tween.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	camera_tween.tween_property(camera, "rotation:z", target_tilt, 0.25)

## Applies the strafe-based view roll to the camera rig. Kept on the smooth
## pivot so slide/wall-run/death camera tweens can still use the camera's own
## z rotation without fighting this offset.
func _update_view_roll(strafe: float, delta: float) -> void:
	var target := -deg_to_rad(view_roll) * clampf(strafe, -1.0, 1.0)
	_view_roll_current = lerpf(
		_view_roll_current,
		target,
		clampf(delta * 8.0, 0.0, 1.0)
	)
	if camera_smooth != null:
		camera_smooth.rotation.z = _view_roll_current


func _handle_visuals(delta):
	camera_x_rotation = clamp(camera_x_rotation, deg_to_rad(-89), deg_to_rad(89))

	var is_damage_animating = damage_tween and damage_tween.is_running()

	if not is_damage_animating:
		camera.rotation.x = camera_x_rotation
	else:
		camera.rotation.x = lerp(camera.rotation.x, camera_x_rotation, delta * 20.0)

	var is_animating = is_damage_animating or (camera_tween and camera_tween.is_running())

	if is_on_floor() and velocity.length() > 1.0 and not is_sliding:
		t_bob += delta * velocity.length()
		
		var bob_x = cos(t_bob * parameters.bob_freq / 2) * parameters.bob_amp
		var bob_y = sin(t_bob * parameters.bob_freq) * parameters.bob_amp

		if not is_animating:
			camera.transform.origin.x = bob_x
			camera.transform.origin.y = bob_y
		
		if bob_y < last_bob_y and bob_y < -parameters.bob_amp * 0.9: 
			_play_step()
		
		last_bob_y = bob_y
	else:
		t_bob = 0.0
		if not is_animating:
			camera.transform.origin = camera.transform.origin.lerp(Vector3.ZERO, delta * 5.0)
		last_bob_y = 0.0

func handle_ledge_logic():
	if is_on_floor() or is_on_ledge or mantle_timer > 0: return
	var wall_dir = -head.global_transform.basis.z * parameters.ledge_detection_distance
	var wall_hit := _check_ray(global_position, global_position + wall_dir)
	if wall_hit.hit:
		var check_pos = global_position + (wall_dir * 1.2) + Vector3(0, parameters.ledge_check_height, 0)
		var floor_hit := _check_ray(check_pos, check_pos + Vector3.DOWN * (parameters.ledge_check_height * 2.0))
		# Only a truly exposed top counts as a ledge: if a block sits above it,
		# the standing capsule cannot fit and the surface is a wall instead.
		if (
			floor_hit.hit
			and floor_hit.normal.y > 0.5
			and _ledge_has_standing_clearance(floor_hit.end_pos)
		):
			ledge_y_position = floor_hit.end_pos.y
			is_on_ledge = true
			is_wall_running = false


## Checks that the full standing capsule fits above `ledge_top`.
func _ledge_has_standing_clearance(ledge_top: Vector3) -> bool:
	var capsule := CapsuleShape3D.new()
	capsule.radius = parameters.ledge_capsule_radius
	capsule.height = parameters.standing_height

	return not Trace.overlap(
		get_world_3d(),
		capsule,
		ledge_top + Vector3.UP * (
			parameters.standing_height * 0.5 + parameters.ledge_clearance_margin
		),
		collision_mask,
		[get_rid()]
	)

func _on_ledge_jump():
	bhop_chain = 0
	var height_to_climb = ledge_y_position - global_position.y
	var vertical_needed = sqrt(2 * gravity * (height_to_climb + 1.5))
	velocity = (Vector3.UP * vertical_needed) + (-head.global_transform.basis.z * 4.0)
	mantle_timer = 0.3
	is_on_ledge = false
	
	if camera_tween: camera_tween.kill()
	camera_tween = create_tween()
	
	var start_rot = camera_x_rotation
	var peak_rot = clamp(start_rot - deg_to_rad(15), deg_to_rad(-89), deg_to_rad(89))
	
	camera_tween.tween_property(self, "camera_x_rotation", peak_rot, 0.15)
	camera_tween.chain().tween_property(self, "camera_x_rotation", start_rot, 0.2)
	
	_play_sfx(sfx_wall_jump)

func _exit_ledge():
	is_on_ledge = false


## Drops any in-progress mantle. Noclip, the inventory/console, and death all
## interrupt movement while `mantle_timer` is still ticking; leaving it set
## would re-enter the mantle path (and its upward velocity) later.
func _cancel_mantle() -> void:
	is_on_ledge = false
	mantle_timer = 0.0

func _check_ray(from: Vector3, to: Vector3) -> Trace:
	return Trace.ray(get_world_3d(), from, to, [get_rid()], collision_mask)


## Snapshot consumed by scripts/movement_debug_overlay.gd (F9 toggles it).
func get_movement_debug_info() -> Dictionary:
	var horizontal := Vector2(velocity.x, velocity.z).length()

	return {
		"fps": Engine.get_frames_per_second(),
		"tick_rate": Engine.physics_ticks_per_second,
		"delta": get_physics_process_delta_time(),
		"input": _movement_input,
		"wish_dir": _wish_dir,
		"speed": horizontal,
		"velocity": velocity,
		"on_floor": is_on_floor(),
		"sliding": is_sliding,
		"wall_running": is_wall_running,
		"on_ledge": is_on_ledge,
		"height": collision_shape.shape.height,
		"crouch_input": Input.is_action_pressed("crouch"),
		"bhop_chain": bhop_chain,
		"step": _last_step_delta,
		"position": global_position,
	}

func _play_sfx(stream_node: AudioStreamPlayer3D, pitch_min: float = 0.85, pitch_max: float = 1.15):
	if stream_node:
		stream_node.pitch_scale = randf_range(pitch_min, pitch_max)
		stream_node.play()


## Plays the next footstep voice adapted to the block material underfoot.
## Uses dedicated clips from `res://sounds/footsteps/<group>/` if present, or
## applies per-material pitch/volume shaping to the default footstep pool.
func _play_step() -> void:
	var sound_group: StringName = _sample_ground_sound_group()
	var profile: Dictionary = MATERIAL_STEP_PROFILES.get(
		sound_group,
		MATERIAL_STEP_PROFILES[&"concrete"]
	)

	if _step_voices.is_empty():
		if sfx_step != null:
			sfx_step.volume_db = _step_base_volume_db + float(profile["vol_db"])
		_play_sfx(sfx_step, float(profile["pitch_min"]), float(profile["pitch_max"]))
		return

	var voice := _step_voices[_next_step_voice]
	var voice_idx := _next_step_voice
	_next_step_voice = (_next_step_voice + 1) % _step_voices.size()

	if _material_step_clips.has(sound_group):
		var clips: Array = _material_step_clips[sound_group]
		var idx: int = int(_material_step_indices.get(sound_group, 0))
		voice.stream = clips[idx % clips.size()]
		_material_step_indices[sound_group] = (idx + 1) % clips.size()
		voice.volume_db = _step_base_volume_db
		_play_sfx(voice, 0.94, 1.06)
	else:
		if not step_sounds.is_empty():
			voice.stream = step_sounds[voice_idx % step_sounds.size()]
		voice.volume_db = _step_base_volume_db + float(profile["vol_db"])
		_play_sfx(voice, float(profile["pitch_min"]), float(profile["pitch_max"]))


func _sample_ground_sound_group() -> StringName:
	var tree := get_tree()
	if tree == null:
		return &"concrete"
	var listener := tree.get_first_node_in_group("acoustic_listener")
	if listener != null and "voxel_sampler" in listener:
		var sampler: Variant = listener.get("voxel_sampler")
		if sampler != null and sampler.has_method("sample_ground_sound_group"):
			return sampler.call("sample_ground_sound_group", global_position, up_direction)
	return &"concrete"


func _update_npc_grass_pushers() -> void:
	var tree := get_tree()
	if tree == null:
		return
	var npcs := tree.get_nodes_in_group(&"npcs")
	if npcs.is_empty():
		npcs = tree.get_nodes_in_group(&"npc")
	var best_pos: Array[Vector3] = [
		Vector3(0.0, -9999.0, 0.0),
		Vector3(0.0, -9999.0, 0.0),
		Vector3(0.0, -9999.0, 0.0),
		Vector3(0.0, -9999.0, 0.0),
	]
	var best_d2: Array[float] = [900.0, 900.0, 900.0, 900.0] # max 30m
	var ppos: Vector3 = global_position
	for n in npcs:
		var n3 := n as Node3D
		if n3 == null or not n3.is_visible_in_tree():
			continue
		var d2: float = ppos.distance_squared_to(n3.global_position)
		if d2 >= best_d2[3]:
			continue
		var idx: int = 3
		while idx > 0 and d2 < best_d2[idx - 1]:
			best_d2[idx] = best_d2[idx - 1]
			best_pos[idx] = best_pos[idx - 1]
			idx -= 1
		best_d2[idx] = d2
		best_pos[idx] = n3.global_position
	RenderingServer.global_shader_parameter_set(&"npc_push_pos_0", best_pos[0])
	RenderingServer.global_shader_parameter_set(&"npc_push_pos_1", best_pos[1])
	RenderingServer.global_shader_parameter_set(&"npc_push_pos_2", best_pos[2])
	RenderingServer.global_shader_parameter_set(&"npc_push_pos_3", best_pos[3])
	_update_wind_ribbons_anchor()


var _wind_ribbons: MultiMeshInstance3D = null


func _setup_wind_streaks_overlay() -> void:
	var shader := load("res://shaders/wind_streaks.gdshader") as Shader
	if shader == null:
		return
	var mat := ShaderMaterial.new()
	mat.shader = shader
	mat.render_priority = RenderOrder.WORLD_TRANSPARENT

	# Segmented 3D thin ribbon strip (28 segments along X for smooth loop curls)
	var pm := PlaneMesh.new()
	pm.size = Vector2(1.0, 0.11)
	pm.subdivide_width = 28
	pm.orientation = PlaneMesh.FACE_Z

	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = pm
	const RIBBON_COUNT: int = 48
	mm.instance_count = RIBBON_COUNT

	var wdir := Vector2(1.0, 0.35).normalized()
	var yaw: float = atan2(-wdir.y, wdir.x)
	var base_basis := Basis(Vector3.UP, yaw)
	var rng := RandomNumberGenerator.new()
	rng.seed = 4219

	for i in RIBBON_COUNT:
		var pos := Vector3(
			rng.randf_range(-28.0, 28.0),
			rng.randf_range(0.6, 10.0),
			rng.randf_range(-28.0, 28.0)
		)
		var tilt := Basis(Vector3.RIGHT, rng.randf_range(-0.35, 0.35))
		mm.set_instance_transform(i, Transform3D(base_basis * tilt, pos))
		mm.set_instance_custom_data(i, Color(rng.randf(), rng.randf(), 0.0, 1.0))

	var mi := MultiMeshInstance3D.new()
	mi.name = &"WindGustRibbons"
	mi.top_level = true
	mi.multimesh = mm
	mi.material_override = mat
	mi.custom_aabb = AABB(Vector3(-32.0, -2.0, -32.0), Vector3(64.0, 16.0, 64.0))
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(mi)
	_wind_ribbons = mi


func _update_wind_ribbons_anchor() -> void:
	# Wrapping is now handled seamlessly per-ribbon in wind_streaks.gdshader.
	pass

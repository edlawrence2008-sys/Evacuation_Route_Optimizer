extends CharacterBody3D
class_name ProceduralRagdollNPC

## AI controller for the true active-ragdoll NPC.
##
## The CharacterBody3D is only a scene anchor and a ray target for tools: it is
## never moved with move_and_slide and its capsule is disabled. The NPC's real
## position comes from the physical pelvis, which the ActiveRagdollMotor drives.
## This script only supplies intent (wander target, desired speed/yaw) and the
## procedural IK targets that the motor turns into body motion.

@export_group("Wander")
@export var wander_radius: float = 10.0
@export var walk_speed: float = 1.6
@export var run_speed: float = 4.0
@export_range(0.0, 1.0) var run_chance: float = 0.25
@export var turn_speed: float = 4.0
@export var idle_time_min: float = 1.0
@export var idle_time_max: float = 3.5
@export var arrival_distance: float = 0.6
@export var stuck_time_before_repath: float = 0.9

@export_group("IK")
@export var enable_ik: bool = true
## The ProceduralWalk-style planted-foot gait is implemented below, but this
## rig's two-bone leg IK consistently crouches the body. 0 uses the animation's
## Walk cycle; raise to 1 to try the procedural gait.
@export var leg_ik_influence: float = 0.0
@export var head_look_influence: float = 0.5
@export var head_look_at_player: bool = true
@export var player_group: StringName = &"player"

## Distance-triggered planted-foot gait (ProceduralWalk-style): a foot is
## planted in world space until it drifts this far from where the body needs
## it, then it swings to a raycast point ahead in the travel direction.
@export var foot_step_trigger: float = 0.26
@export var foot_step_duration: float = 0.34
@export var foot_step_height: float = 0.14
@export var foot_step_cooldown: float = 0.05
@export var foot_lead_time: float = 0.24
@export var max_foot_lead: float = 0.45
@export var hip_bob_amount: float = 0.045

## Ground-aware foot IK. Feet plant on whatever world/sub-level surface is
## actually below each foothold.
@export_flags_3d_physics var foot_ground_mask: int = 17
@export var foot_ground_offset: float = 0.09
@export var foot_ray_height: float = 1.2
@export var foot_ray_length: float = 3.0

## Kept for compatibility with the old player scene's stored properties.
@export var dash_action: StringName = &"ui_dash"
@export var fly_action: StringName = &"ui_fly"

@onready var anim_player: AnimationPlayer = $AnimationMan/AnimationPlayer
@onready var animated_skeleton: Skeleton3D = $AnimationMan/Rig/Skeleton3D
@onready var motor: PhysicalBoneSimulator3D = (
	$PhysicsMan/Rig/Skeleton3D/PhysicalBoneSimulator3D
)
@onready var camera: Camera3D = $head/Camera3D

var _home: Vector3
var _target: Vector3
var _home_set: bool = false
var _yaw_initialized: bool = false
var _pause_left: float = 0.0
var _running: bool = false
var _speed: float = 0.0
var _intent_speed: float = 0.0
var _stuck_time: float = 0.0
var _behavior: StringName = &"balance"
var _desired_yaw: float = 0.0
var _rng := RandomNumberGenerator.new()

var _ik_ready: bool = false
var _ik_started: bool = false
var _time: float = 0.0
var _foot_markers: Array[Node3D] = []
var _foot_poles: Array[Node3D] = []
var _foot_bone_names: Array[String] = []
var _foot_local: Array[Vector3] = []
var _foot_planted: Array[Vector3] = []
var _foot_swing_from: Array[Vector3] = []
var _foot_swing_to: Array[Vector3] = []
var _foot_step_t: Array[float] = []
var _foot_stepping: Array[bool] = []
var _active_foot: int = -1
var _step_cooldown: float = 0.0
var _head_marker: Node3D
var _head_local: Vector3
var _player: Node3D
var _player_lookup_left: float = 0.0
# Physics-gun / kinesis grab state (the motor does the pulling).
var _kinesis_held: bool = false


func _ready() -> void:
	_rng.randomize()
	_pause_left = _rng.randf_range(0.2, 1.0)

	# This is an NPC: never take over the player's mouse or camera.
	if camera != null:
		camera.current = false
		camera.process_mode = Node.PROCESS_MODE_DISABLED

	# The capsule is only a tool target while the ragdoll is on its spawn
	# point. Once it walks away the physical bones are the real collider.
	var shape := get_node_or_null("CollisionShape3D") as CollisionShape3D
	if shape != null:
		shape.disabled = true
	collision_layer = 0
	collision_mask = 0

	if anim_player != null and anim_player.has_animation(&"Idle"):
		anim_player.play(&"Idle")

	_setup_ik.call_deferred()


func _physics_process(delta: float) -> void:
	if not is_instance_valid(motor):
		return

	if not _yaw_initialized:
		_yaw_initialized = true
		_desired_yaw = _basis_yaw(global_transform.basis)
		motor.set("desired_yaw", _desired_yaw)
		motor.set("move_velocity", Vector3.ZERO)

	if _kinesis_held:
		return

	# The motor snaps the bodies onto the spawn pose on its first tick.
	if not bool(motor.call("is_snapped")):
		return

	_behavior = motor.call("get_behavior_name")

	# Falling / lying down: no locomotion, let the brace clip and the motor's
	# limp muscles own the body until it is ready to get up.
	if _behavior == &"fall" or _behavior == &"relax":
		motor.set("move_velocity", Vector3.ZERO)
		_intent_speed = 0.0
		_speed = (motor.call("get_actual_velocity") as Vector3).length()
		_update_animation()
		return

	# Getting up: hold still and put the feet back under the body.
	if _behavior == &"getup":
		motor.set("move_velocity", Vector3.ZERO)
		_intent_speed = 0.0
		_speed = (motor.call("get_actual_velocity") as Vector3).length()
		_update_animation()
		if _ik_ready:
			_update_ik(delta)
		return

	if not _home_set:
		_home_set = true
		_home = motor.call("get_actual_position")
		_target = _home

	_time += delta

	var pos: Vector3 = motor.call("get_actual_position")
	var actual_yaw: float = motor.call("get_actual_yaw")

	var desired_speed := 0.0
	if _pause_left > 0.0:
		_pause_left -= delta
		if _pause_left <= 0.0:
			_choose_target()
	else:
		var to_target := _target - pos
		to_target.y = 0.0
		var distance := to_target.length()

		if distance <= arrival_distance:
			_start_pause()
		else:
			var dir := to_target / distance
			var target_yaw := atan2(dir.x, dir.z)
			_desired_yaw = lerp_angle(
				_desired_yaw,
				target_yaw,
				clampf(turn_speed * delta, 0.0, 1.0)
			)
			var forward := _yaw_forward(actual_yaw)
			var alignment := maxf(forward.dot(dir), 0.2)
			desired_speed = (run_speed if _running else walk_speed) * alignment

	_speed = (motor.call("get_actual_velocity") as Vector3).length()

	if (
		desired_speed > 0.1
		and _speed < 0.12
		and bool(motor.call("is_grounded"))
	):
		_stuck_time += delta
		if _stuck_time >= stuck_time_before_repath:
			_stuck_time = 0.0
			_choose_target()
	else:
		_stuck_time = 0.0

	# Let the body settle for a moment after standing up before walking again.
	if _behavior == &"balance" and float(motor.call("get_state_time")) < 0.4:
		desired_speed = 0.0

	_intent_speed = desired_speed
	motor.set("desired_yaw", _desired_yaw)
	motor.set("move_velocity", _yaw_forward(actual_yaw) * desired_speed)

	# A stumble is a recovery step. Keep the AI's own velocity intent (usually
	# zero) so the motor still sees the push as external, but make the feet
	# step until the body is caught.
	if _behavior == &"stumble":
		var external: Vector3 = motor.call("get_external_velocity")
		_intent_speed = maxf(
			desired_speed,
			minf(external.length(), 1.2)
		)

	_update_animation()
	if _ik_ready:
		_update_ik(delta)


func _start_pause() -> void:
	_pause_left = _rng.randf_range(idle_time_min, idle_time_max)
	_running = false


func _choose_target() -> void:
	var angle := _rng.randf() * TAU
	var radius := _rng.randf_range(wander_radius * 0.25, wander_radius)
	_target = _home + Vector3(cos(angle) * radius, 0.0, sin(angle) * radius)
	_running = _rng.randf() < run_chance
	_stuck_time = 0.0


func _update_animation() -> void:
	if anim_player == null:
		return
	match _behavior:
		&"fall":
			_play_anim(&"Jump")
			return
		&"relax":
			_play_anim(&"Jump")
			return
		&"stumble":
			_play_anim(&"Jump_Start")
			return
		&"getup":
			_play_anim(&"Idle")
			return
	# Start the walk clip as soon as the AI intends to move, not only when the
	# physical body has already reached speed, so the gait and arms match.
	var anim_speed := maxf(_speed, _intent_speed * 0.8)
	if anim_speed > walk_speed * 1.25:
		_play_anim(&"Sprint")
	elif anim_speed > 0.25:
		_play_anim(&"Walk")
	else:
		_play_anim(&"Idle")


func _play_anim(anim: StringName) -> void:
	if anim_player == null:
		return
	if not anim_player.has_animation(anim):
		return
	if anim_player.current_animation != anim:
		anim_player.play(anim)


# ---------------------------------------------------------------------------
# Procedural IK. Markers live on the ghost skeleton, so they follow the pose
# source; only the feet are re-planted in world space each tick.
# ---------------------------------------------------------------------------

func _setup_ik() -> void:
	if not enable_ik or not is_instance_valid(animated_skeleton):
		return

	var legs := [
		["DEF-thigh.L", "DEF-shin.L", "DEF-foot.L"],
		["DEF-thigh.R", "DEF-shin.R", "DEF-foot.R"],
	]

	for side in 2:
		var leg: Array = legs[side]
		var foot := _make_marker("FootTarget" + ("L" if side == 0 else "R"), leg[2])
		if foot != null:
			_foot_markers.append(foot)
			_foot_local.append(foot.position)
			_foot_planted.append(foot.global_position)
			_foot_swing_from.append(foot.global_position)
			_foot_swing_to.append(foot.global_position)
			_foot_step_t.append(0.0)
			_foot_stepping.append(false)
			_foot_bone_names.append(leg[2])
			var pole := _make_marker(
				"FootPole" + ("L" if side == 0 else "R"),
				leg[2],
				Vector3(0.0, 0.0, 1.0)
			)
			_foot_poles.append(pole)
			_add_two_bone_ik(
				"Leg" + ("L" if side == 0 else "R"),
				leg[0], leg[1], leg[2], foot, pole, leg_ik_influence
			)

	_head_marker = _make_marker("HeadTarget", "DEF-head")
	if _head_marker != null:
		_head_local = _head_marker.position
	var head_idx := animated_skeleton.find_bone("DEF-head")
	if head_idx >= 0:
		var look := LookAtModifier3D.new()
		look.name = "IK_HeadLook"
		look.bone_name = "DEF-head"
		look.bone = head_idx
		look.target_node = NodePath(
			"../" + str(animated_skeleton.get_path_to(_head_marker))
		)
		look.influence = head_look_influence
		animated_skeleton.add_child(look)

	_ik_ready = true


## Marker parented to the ghost skeleton at a bone's rest position. Local
## space is the skeleton, so it follows the pose source automatically.
func _make_marker(
	node_name: String,
	bone_name: String,
	extra_offset: Vector3 = Vector3.ZERO
) -> Node3D:
	var bone_idx := animated_skeleton.find_bone(bone_name)
	if bone_idx < 0:
		push_warning("ProceduralRagdollNPC: missing bone " + bone_name)
		return null

	var pose := animated_skeleton.get_bone_global_rest(bone_idx)
	var marker := Node3D.new()
	marker.name = node_name
	animated_skeleton.add_child(marker)
	marker.position = pose.origin + extra_offset
	return marker


func _add_two_bone_ik(
	label: String,
	root_bone: String,
	middle_bone: String,
	end_bone: String,
	target: Node3D,
	pole: Node3D,
	influence: float
) -> void:
	var root_idx := animated_skeleton.find_bone(root_bone)
	var middle_idx := animated_skeleton.find_bone(middle_bone)
	var end_idx := animated_skeleton.find_bone(end_bone)
	if root_idx < 0 or middle_idx < 0 or end_idx < 0:
		push_warning("ProceduralRagdollNPC: missing IK bone for " + label)
		return

	var ik := TwoBoneIK3D.new()
	ik.name = "IK_" + label
	ik.setting_count = 1

	ik.set_root_bone_name(0, root_bone)
	ik.set_root_bone(0, root_idx)
	ik.set_middle_bone_name(0, middle_bone)
	ik.set_middle_bone(0, middle_idx)
	ik.set_end_bone_name(0, end_bone)
	ik.set_end_bone(0, end_idx)
	ik.set_pole_direction(0, 0)
	ik.set_target_node(
		0,
		NodePath("../" + str(animated_skeleton.get_path_to(target)))
	)
	ik.set_pole_node(
		0,
		NodePath("../" + str(animated_skeleton.get_path_to(pole)))
	)
	ik.influence = influence

	animated_skeleton.add_child(ik)


func _update_ik(delta: float) -> void:
	if _foot_markers.is_empty():
		return

	if not _ik_started:
		_ik_started = true
		# The rig's rest pose has the feet in front of the body; use the
		# evaluated Idle stance as the foot base so the IK does not crouch.
		var ghost0 := animated_skeleton.global_transform
		for index in _foot_markers.size():
			var foot_id := animated_skeleton.find_bone(_foot_bone_names[index])
			if foot_id >= 0:
				var foot_pose := animated_skeleton.get_bone_global_pose(foot_id)
				_foot_local[index] = foot_pose.origin
				_foot_markers[index].position = foot_pose.origin
				if index < _foot_poles.size():
					_foot_poles[index].position = (
						foot_pose.origin + Vector3(0.0, 0.0, 1.0)
					)
			var planted := _grounded_point(ghost0 * _foot_local[index])
			_foot_planted[index] = planted
			_foot_swing_from[index] = planted
			_foot_swing_to[index] = planted
			_foot_step_t[index] = 0.0
			_foot_stepping[index] = false

	if leg_ik_influence > 0.0:
		var grounded: bool = bool(motor.call("is_grounded"))
		var ghost := animated_skeleton.global_transform
		var velocity: Vector3 = motor.call("get_actual_velocity")
		velocity.y = 0.0
		var speed := velocity.length()
		var move_dir := (
			velocity.normalized() if speed > 0.08 else _yaw_forward(_desired_yaw)
		)
		var lead := clampf(speed * foot_lead_time, 0.0, max_foot_lead)
		if _step_cooldown > 0.0:
			_step_cooldown -= delta

		for index in _foot_markers.size():
			var base: Vector3 = ghost * _foot_local[index]
			var pointer := base + move_dir * lead
			var desired := _grounded_point(pointer)

			if _foot_stepping[index]:
				_foot_step_t[index] += delta / maxf(foot_step_duration, 0.05)
				var t := clampf(_foot_step_t[index], 0.0, 1.0)
				var target := _foot_swing_from[index].lerp(
					_foot_swing_to[index], t
				)
				target.y = lerpf(
					_foot_swing_from[index].y,
					_foot_swing_to[index].y,
					t
				)
				target.y += sin(t * PI) * foot_step_height
				_foot_markers[index].global_position = target
				if t >= 1.0:
					_foot_stepping[index] = false
					_foot_planted[index] = _foot_swing_to[index]
					_active_foot = -1
					_step_cooldown = foot_step_cooldown
				continue

			# Planted foot: follow the surface, and step when the body has
			# moved far enough that it is no longer a useful support.
			var planted := _foot_planted[index]
			var ground := _ground_at(planted)
			if is_finite(ground):
				planted.y = ground + foot_ground_offset
			_foot_planted[index] = planted
			_foot_markers[index].global_position = planted

			if (
				grounded
				and (_intent_speed > 0.1 or speed > 0.08)
				and _active_foot < 0
				and _step_cooldown <= 0.0
				and planted.distance_to(desired) > foot_step_trigger
			):
				_foot_swing_from[index] = planted
				_foot_swing_to[index] = desired
				_foot_step_t[index] = 0.0
				_foot_stepping[index] = true
				_active_foot = index

		# Dip the hips as the stance widens, so weight shifts are visible.
		var spread := 0.0
		if _foot_markers.size() >= 2:
			spread = _foot_markers[0].global_position.distance_to(
				_foot_markers[1].global_position
			)
		motor.set("hip_bob", -clampf(spread / 0.9, 0.0, 1.0) * hip_bob_amount)
	else:
		motor.set("hip_bob", 0.0)

	if _head_marker != null:
		if _player_lookup_left <= 0.0:
			_player_lookup_left = 1.0
			_player = get_tree().get_first_node_in_group(player_group) as Node3D
		_player_lookup_left -= delta

		var looked := false
		if head_look_at_player and is_instance_valid(_player):
			var target_pos := _player.global_position + Vector3.UP * 1.5
			if target_pos.distance_to((motor.call("get_actual_position") as Vector3) + Vector3.UP * 1.5) > 0.8:
				_head_marker.global_position = target_pos
				looked = true
		if not looked:
			_head_marker.position = (
				_head_local
				+ Vector3(sin(_time * 0.6) * 0.5, 0.0, 1.5)
			)


func _grounded_point(point: Vector3) -> Vector3:
	var ground := _ground_at(point)
	if is_finite(ground):
		point.y = ground + foot_ground_offset
	return point


func _ground_at(point: Vector3) -> float:
	var from := point + Vector3.UP * foot_ray_height
	var to := from - Vector3.UP * foot_ray_length
	var query := PhysicsRayQueryParameters3D.create(from, to, foot_ground_mask)
	var hit := get_world_3d().direct_space_state.intersect_ray(query)
	if hit.is_empty():
		return INF
	if Vector3(hit.normal).y < 0.35:
		return INF
	return (hit.position as Vector3).y


func _yaw_forward(yaw: float) -> Vector3:
	return Vector3(sin(yaw), 0.0, cos(yaw))


func _basis_yaw(basis: Basis) -> float:
	var f := basis.z
	return atan2(f.x, f.z)


# ---------------------------------------------------------------------------
# Physics gun / kinesis interface.
# ---------------------------------------------------------------------------

func kinesis_grab(point: Vector3, ignore_collision: bool = true) -> void:
	if _kinesis_held:
		return
	_kinesis_held = true
	motor.call("ragdoll_grab", point, ignore_collision)


func kinesis_hold(target: Vector3, delta: float) -> void:
	if not _kinesis_held:
		return
	motor.call("ragdoll_hold", target, delta)


func kinesis_release(exit_velocity: Vector3) -> void:
	if not _kinesis_held:
		return
	_kinesis_held = false
	motor.call("ragdoll_release", exit_velocity)


func kinesis_anchor_point() -> Vector3:
	return motor.call("ragdoll_held_point") as Vector3

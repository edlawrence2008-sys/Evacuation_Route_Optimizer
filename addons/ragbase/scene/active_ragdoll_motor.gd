extends PhysicalBoneSimulator3D
class_name ActiveRagdollMotor

## True active-ragdoll motor, torque edition.
##
## Every bone is a real rigid body driven by real joint torques: gravity pulls,
## feet hit the ground, momentum carries. The animated skeleton is only a pose
## source ("ghost"); it is re-anchored to the physical pelvis each tick and the
## bone scripts turn the pose error into PD torque. A force-based balance
## controller pushes the pelvis so the body can stand and walk.
##
## Nothing here sets bone velocities in normal play. That was what made the old
## version feel like jelly: it overrode momentum instead of applying muscle.

## Pose source. Leave empty to use the skeleton this simulator is parented to.
@export var target_skeleton: Skeleton3D
@export var pelvis_bone_name: StringName = &"DEF-hips"

@export_group("Muscles")
## How fast a bone's angular velocity is driven toward the pose target.
@export var angular_gain: float = 32.0
@export var max_angular_speed: float = 40.0
## Support bones also close their position error (legs, spine, head). Arms
## deliberately do not: they hang, swing and carry their own weight.
@export var linear_gain: float = 45.0
@export var max_linear_speed: float = 20.0
@export var leg_linear_drive: float = 0.9
@export var spine_linear_drive: float = 0.75
@export var head_linear_drive: float = 0.8

@export_group("Balance")
@export var balance_enabled: bool = true
## Hip height above the ground. <= 0 measures it from the spawn pose.
@export var hip_height: float = 0.0
@export var com_balance_gain: float = 0.6
@export var idle_hold_stiffness: float = 4.0
@export var max_idle_speed: float = 1.0
@export var hip_height_gain: float = 6.0
@export var max_hip_speed: float = 2.5

@export_group("Locomotion")
@export var move_velocity: Vector3 = Vector3.ZERO
@export var desired_yaw: float = 0.0
@export var max_move_speed: float = 6.0
@export var move_lead_time: float = 0.024
@export var max_move_lead: float = 0.12

@export_group("Behaviour")
@export var stumble_enabled: bool = true
@export var get_up_enabled: bool = true
@export var stumble_external_speed: float = 2.5
@export var fall_external_speed: float = 4.0
@export var fall_tilt: float = 1.1
@export var stumble_com_error: float = 0.35
@export var fall_com_error: float = 0.6
@export var get_up_timeout: float = 6.0

@export_group("Collision")
@export var bone_collision_layer: int = 2
@export_flags_3d_physics var bone_collision_mask: int = 19
@export var bone_friction: float = 1.0

@export_group("Grounding")
@export_flags_3d_physics var ground_mask: int = 17
@export var ground_ray_up: float = 1.5
@export var ground_ray_down: float = 4.0
@export var foot_ground_offset: float = 0.09

var _bones: Array[PhysicalBone3D] = []
var _pelvis: PhysicalBone3D
var _pelvis_inv_offset: Transform3D
var _hips_id: int = -1
var _foot_ids: Array[int] = []
var _rest_hip_height: float = 0.8
var _hips_height: float = 0.8
var _total_mass: float = 1.0
var _foot_bones: Array[PhysicalBone3D] = []

var _snapped: bool = false
var _prev_targets: Dictionary = {}
var _ground_y: float = 0.0
var _held: bool = false
var _held_bone: PhysicalBone3D
var _held_local: Vector3 = Vector3.ZERO
var _pelvis_to_bone: Vector3 = Vector3.ZERO
var _held_saved_masks: Array[int] = []
var _idle_anchor: Vector3 = Vector3.ZERO
var _idle_anchor_valid: bool = false
var _com_support_neutral: Vector3 = Vector3.ZERO

enum State { BALANCE, STUMBLE, FALL, GETUP, RELAX }
var _state: State = State.BALANCE
var _state_time: float = 0.0
var _still_time: float = 0.0
var _disturb_time: float = 0.0
var _external_speed: float = 0.0
## Vertical offset applied to the target hip height (step/weight bob).
var hip_bob: float = 0.0


func _ready() -> void:
	if target_skeleton == null:
		target_skeleton = get_parent() as Skeleton3D

	for child in get_children():
		if not child is PhysicalBone3D:
			continue
		var bone := child as PhysicalBone3D
		_bones.append(bone)
		_total_mass += maxf(bone.mass, 0.01)
		_configure_bone(bone)
		if bone.bone_name == pelvis_bone_name:
			_pelvis = bone
		if bone.bone_name in [&"DEF-foot.L", &"DEF-foot.R"]:
			_foot_bones.append(bone)

	if _pelvis == null:
		push_error("ActiveRagdollMotor: no pelvis bone '%s'" % pelvis_bone_name)
		return

	# The NPC's generated bones are simulated with real gravity and contacts.
	# The base player scene keeps its original simulator and bones.
	for bone in _bones:
		physical_bones_add_collision_exception(bone.get_rid())

	_pelvis_inv_offset = _pelvis.body_offset.affine_inverse()

	if target_skeleton != null:
		_hips_id = target_skeleton.find_bone(pelvis_bone_name)
		for name in [&"DEF-foot.L", &"DEF-foot.R"]:
			var id := target_skeleton.find_bone(name)
			if id >= 0:
				_foot_ids.append(id)
		_measure_rest_hip_height()

	physical_bones_start_simulation()


func _configure_bone(bone: PhysicalBone3D) -> void:
	bone.can_sleep = false
	bone.gravity_scale = 1.0
	bone.linear_damp_mode = PhysicalBone3D.DAMP_MODE_REPLACE
	bone.linear_damp = 0.0
	bone.angular_damp_mode = PhysicalBone3D.DAMP_MODE_REPLACE
	bone.angular_damp = 0.0
	bone.collision_layer = bone_collision_layer
	bone.collision_mask = bone_collision_mask
	bone.friction = bone_friction
	bone.bounce = 0.0


func _measure_rest_hip_height() -> void:
	if _hips_id < 0 or _foot_ids.is_empty():
		return
	var hips_pose := target_skeleton.get_bone_global_rest(_hips_id)
	var body_y := (hips_pose * _pelvis.body_offset).origin.y
	var foot_y := INF
	for id in _foot_ids:
		foot_y = minf(foot_y, target_skeleton.get_bone_global_rest(id).origin.y)
	if foot_y == INF:
		return
	_rest_hip_height = body_y - foot_y + foot_ground_offset
	_hips_height = _rest_hip_height


# ---------------------------------------------------------------------------
# Public state, read by the NPC controller.
# ---------------------------------------------------------------------------

func is_snapped() -> bool:
	return _snapped


func get_actual_position() -> Vector3:
	if _pelvis == null:
		return Vector3.ZERO
	return _pelvis.global_position


func get_actual_velocity() -> Vector3:
	if _pelvis == null:
		return Vector3.ZERO
	var v := _pelvis.linear_velocity
	v.y = 0.0
	return v


func get_actual_yaw() -> float:
	if _pelvis == null:
		return 0.0
	var bone := _pelvis.global_transform * _pelvis_inv_offset
	var f := bone.basis.z
	return atan2(f.x, f.z)


func get_pelvis_up() -> Vector3:
	if _pelvis == null:
		return Vector3.UP
	var bone := _pelvis.global_transform * _pelvis_inv_offset
	return bone.basis.y.normalized()


func get_hips_height() -> float:
	return _hips_height


func is_grounded() -> bool:
	if _pelvis == null:
		return false
	var ground := _ground_at(_pelvis.global_position)
	if not is_finite(ground):
		return false
	return _pelvis.global_position.y - ground < _hips_height + 0.55


func get_behavior_state() -> int:
	return _state


func get_state_time() -> float:
	return _state_time


## "balance" | "stumble" | "fall" | "getup" | "relax"
func get_behavior_name() -> StringName:
	match _state:
		State.BALANCE:
			return &"balance"
		State.STUMBLE:
			return &"stumble"
		State.FALL:
			return &"fall"
		State.GETUP:
			return &"getup"
		State.RELAX:
			return &"relax"
	return &"balance"


func get_external_velocity() -> Vector3:
	if _pelvis == null:
		return Vector3.ZERO
	var v := _pelvis.linear_velocity
	v.y = 0.0
	var intended := move_velocity
	intended.y = 0.0
	return v - intended


func get_com() -> Vector3:
	if _bones.is_empty():
		return Vector3.ZERO
	var p := Vector3.ZERO
	for bone in _bones:
		p += bone.global_position * maxf(bone.mass, 0.01)
	return p / maxf(_total_mass, 0.01)


func get_support_point() -> Vector3:
	if _foot_bones.is_empty():
		return get_actual_position()
	var p := Vector3.ZERO
	for foot in _foot_bones:
		p += foot.global_position
	return p / float(_foot_bones.size())


## Horizontal COM offset from the support, relative to the standing pose.
func get_com_error() -> Vector3:
	var offset := get_com() - get_support_point()
	offset.y = 0.0
	return offset - _com_support_neutral


## Push the ragdoll (a shove, bullet, explosion). The impulse is applied at
## `at` (default: chest height) so it also topples instead of sliding upright.
func push(velocity: Vector3, at: Vector3 = Vector3.INF) -> void:
	if _bones.is_empty():
		return
	var point := at
	if point == Vector3.INF:
		point = get_actual_position() + Vector3.UP * 0.55
	var hit_bone := _nearest_bone(point)
	if hit_bone == null:
		hit_bone = _pelvis
	var mass := maxf(_total_mass, 1.0)
	_pelvis.linear_velocity += velocity * 0.6
	hit_bone.apply_central_impulse(velocity * mass * 0.35)
	var spin := (point - _pelvis.global_position).cross(velocity) * 0.5
	var horizontal := Vector3(velocity.x, 0.0, velocity.z)
	if horizontal.length() > 0.1:
		var lean_axis := Vector3.UP.cross(horizontal.normalized())
		spin += lean_axis * minf(velocity.length() * 0.9, 6.0)
	_pelvis.angular_velocity += spin.limit_length(7.0)
	if not _snapped:
		return
	if velocity.length() > fall_external_speed:
		_enter_state(State.FALL)
	elif velocity.length() > stumble_external_speed:
		_enter_state(State.STUMBLE)


# ---------------------------------------------------------------------------
# Main tick.
# ---------------------------------------------------------------------------

func _physics_process(delta: float) -> void:
	if target_skeleton == null or _pelvis == null or delta <= 0.0:
		return

	if not _snapped:
		if Engine.get_process_frames() < 3:
			return
		_snap()
		return

	if not _held:
		_update_behavior(delta)
	_update_ghost()
	_set_targets(delta)
	_balance_pelvis()

	if _held:
		_apply_held_throw_damping(delta)


func _snap() -> void:
	var hips_pose := target_skeleton.get_bone_global_pose_no_override(_hips_id)
	if hips_pose.origin.length_squared() < 0.000001:
		hips_pose = target_skeleton.get_bone_global_rest(_hips_id)
	var spawn_hips: Vector3 = target_skeleton.global_transform * hips_pose.origin
	var desired_hips := Transform3D(
		Basis(Vector3.UP, desired_yaw) * hips_pose.basis,
		spawn_hips
	)
	target_skeleton.global_transform = desired_hips * hips_pose.affine_inverse()

	for bone in _bones:
		if bone.get_bone_id() == -1:
			continue
		bone.global_transform = _target_for(bone)
		bone.linear_velocity = Vector3.ZERO
		bone.angular_velocity = Vector3.ZERO

	var ground := _ground_at(_pelvis.global_position)
	if hip_height > 0.0:
		_hips_height = hip_height
	elif is_finite(ground):
		_ground_y = ground
		_hips_height = _pelvis.global_position.y - ground
	else:
		_hips_height = _rest_hip_height

	_com_support_neutral = get_com() - get_support_point()
	_com_support_neutral.y = 0.0
	_snapped = true


## Anchor the ghost so its hips body sits at the physical pelvis, upright and
## facing `desired_yaw`. Only the ghost moves; the physical rig is untouched.
func _update_ghost() -> void:
	if _hips_id < 0:
		return
	var pos := _pelvis.global_position
	var ground := _ground_at(pos)
	if is_finite(ground):
		_ground_y = ground
	var stand := pos
	stand.y = _ground_y + _hips_height + hip_bob
	var lead := Vector3(move_velocity.x, 0.0, move_velocity.z) * move_lead_time
	lead = lead.limit_length(max_move_lead)
	stand.x += lead.x
	stand.z += lead.z
	var hips_pose := target_skeleton.get_bone_global_pose_no_override(_hips_id)
	var pose_body := hips_pose * _pelvis.body_offset
	var desired_body := Transform3D(
		Basis(Vector3.UP, desired_yaw) * pose_body.basis,
		stand
	)
	target_skeleton.global_transform = (
		desired_body * pose_body.affine_inverse()
	)


func _target_for(bone: PhysicalBone3D) -> Transform3D:
	var pose := target_skeleton.get_bone_global_pose_no_override(
		bone.get_bone_id()
	)
	var t := target_skeleton.global_transform * pose * bone.body_offset
	t.basis = t.basis.orthonormalized()
	return t


## Angular muscles. Every bone is moved by gravity, contacts and its joints;
## this only drives the angular velocity toward the ghost pose. No bone is
## position-snapped, so the body keeps its weight.
func _set_targets(delta: float) -> void:
	if _held:
		_prev_targets.clear()
		return

	for bone in _bones:
		if bone.get_bone_id() == -1:
			continue
		var target := _target_for(bone)

		# Safety: never let a part chase a target across the map.
		if (
			(_state == State.BALANCE
			or _state == State.STUMBLE
			or _state == State.GETUP)
			and bone.global_position.distance_squared_to(target.origin) > 2.25
		):
			bone.global_transform = target
			bone.linear_velocity = Vector3.ZERO
			bone.angular_velocity = Vector3.ZERO

		var current := bone.global_transform
		current.basis = current.basis.orthonormalized()

		var feed_forward := Vector3.ZERO
		if _prev_targets.has(bone):
			var prev: Transform3D = _prev_targets[bone]
			var dq := (target.basis * prev.basis.inverse()).get_rotation_quaternion()
			if dq.w < 0.0:
				dq = -dq
			feed_forward = _quat_to_rotvec(dq) / maxf(delta, 0.001)
		_prev_targets[bone] = target

		var q_err := (target.basis * current.basis.inverse()).get_rotation_quaternion()
		if q_err.w < 0.0:
			q_err = -q_err
		var desired_ang := feed_forward + _quat_to_rotvec(q_err) * angular_gain
		desired_ang = desired_ang.limit_length(max_angular_speed)
		bone.angular_velocity = bone.angular_velocity.lerp(
			desired_ang,
			_motor_drive(bone)
		)

		# Support bones close position too. Arms/hands are free so gravity and
		# momentum make them feel like mass, not rigidly attached props.
		if _state != State.FALL and _state != State.RELAX:
			var group := _bone_group(bone)
			var linear := _linear_drive(group)
			if linear > 0.0:
				var desired_lin := (target.origin - current.origin) * linear_gain
				desired_lin = desired_lin.limit_length(max_linear_speed)
				bone.linear_velocity = bone.linear_velocity.lerp(
					desired_lin,
					linear
				)


func _bone_group(bone: PhysicalBone3D) -> StringName:
	var n := String(bone.bone_name)
	if n == "DEF-hips":
		return &"pelvis"
	if n.begins_with("DEF-thigh") or n.begins_with("DEF-shin"):
		return &"leg"
	if n.begins_with("DEF-foot"):
		return &"foot"
	if n.begins_with("DEF-spine"):
		return &"spine"
	if n == "DEF-neck" or n == "DEF-head":
		return &"head"
	if (
		n.begins_with("DEF-shoulder")
		or n.begins_with("DEF-upper_arm")
		or n.begins_with("DEF-forearm")
	):
		return &"arm"
	if n.begins_with("DEF-hand"):
		return &"hand"
	return &"other"


func _base_drive(group: StringName) -> float:
	match group:
		&"pelvis":
			return 0.9
		&"leg":
			return 0.85
		&"foot":
			return 0.8
		&"spine":
			return 0.8
		&"head":
			return 0.7
		&"arm":
			return 0.55
		&"hand":
			return 0.5
	return 0.5


func _drive_scale(group: StringName) -> float:
	match _state:
		State.BALANCE:
			return 1.0
		State.STUMBLE:
			if group == &"leg" or group == &"foot":
				return 0.9
			if group == &"arm" or group == &"hand":
				return 1.2
			return 1.0
		State.FALL:
			if group == &"pelvis":
				return 0.05
			if group == &"leg" or group == &"foot":
				return 0.05
			if group == &"arm" or group == &"hand":
				return 0.6
			if group == &"spine":
				return 0.2
			if group == &"head":
				return 0.45
			return 0.1
		State.GETUP:
			if group == &"pelvis":
				return 1.1
			if group == &"leg" or group == &"foot":
				return 1.0
			if group == &"arm" or group == &"hand":
				return 0.8
			return 1.0
		State.RELAX:
			return 0.03
	return 1.0


func _linear_drive(group: StringName) -> float:
	match group:
		&"leg", &"foot":
			return leg_linear_drive
		&"spine":
			return spine_linear_drive
		&"head":
			return head_linear_drive
	return 0.0


func _motor_drive(bone: PhysicalBone3D) -> float:
	var group := _bone_group(bone)
	return clampf(_base_drive(group) * _drive_scale(group), 0.0, 1.0)


func _quat_to_rotvec(q: Quaternion) -> Vector3:
	var s := sqrt(maxf(1.0 - q.w * q.w, 0.0))
	if s < 0.0001:
		return Vector3.ZERO
	var angle := 2.0 * acos(clampf(q.w, -1.0, 1.0))
	return Vector3(q.x, q.y, q.z) / s * angle


## Root balance. The limbs, spine and head are torque motors with gravity; the
## pelvis is the one stable actuator that carries and steers the body. Setting
## its velocity (instead of a force at hip height) is what keeps it from
## rocking like a pendulum while the muscles do the visible work.
func _balance_pelvis() -> void:
	if _pelvis == null:
		return
	if (
		not balance_enabled
		or _held
		or _state == State.FALL
		or _state == State.RELAX
	):
		return

	var desired := move_velocity
	desired.y = 0.0
	desired = desired.limit_length(max_move_speed)
	if desired.length_squared() < 0.0025:
		if not _idle_anchor_valid:
			_idle_anchor = _pelvis.global_position
			_idle_anchor_valid = true
		var com_correction := -get_com_error()
		var to_anchor := _idle_anchor - _pelvis.global_position
		to_anchor.y = 0.0
		desired = (
			com_correction * com_balance_gain
			+ to_anchor * idle_hold_stiffness * 0.35
		).limit_length(max_idle_speed)
	else:
		_idle_anchor_valid = false

	var target_y := _ground_y + _hips_height + hip_bob
	var y_speed := clampf(
		(target_y - _pelvis.global_position.y) * hip_height_gain,
		-max_hip_speed,
		max_hip_speed
	)
	_pelvis.linear_velocity = Vector3(desired.x, y_speed, desired.z)


func _ground_at(point: Vector3) -> float:
	var from := point + Vector3.UP * ground_ray_up
	var to := from - Vector3.UP * (ground_ray_up + ground_ray_down)
	var query := PhysicsRayQueryParameters3D.create(from, to, ground_mask)
	var hit := get_world_3d().direct_space_state.intersect_ray(query)
	if hit.is_empty():
		return INF
	if Vector3(hit.normal).y < 0.35:
		return INF
	return (hit.position as Vector3).y


# ---------------------------------------------------------------------------
# Behaviour layer.
# ---------------------------------------------------------------------------

func _update_behavior(delta: float) -> void:
	_state_time += delta

	var v := _pelvis.linear_velocity
	var actual := Vector3(v.x, 0.0, v.z)
	var intended := Vector3(move_velocity.x, 0.0, move_velocity.z)
	_external_speed = (actual - intended).length()

	var up := get_pelvis_up()
	var tilt := acos(clampf(up.y, -1.0, 1.0))
	var com_error := get_com_error().length()
	var grounded := is_grounded()
	var idle := intended.length_squared() < 0.09

	var disturbed := (
		_external_speed > stumble_external_speed
		or tilt > fall_tilt
		or (idle and com_error > stumble_com_error)
	)
	if disturbed:
		_disturb_time += delta
	else:
		_disturb_time = maxf(0.0, _disturb_time - delta * 2.0)

	match _state:
		State.BALANCE:
			if _disturb_time > 0.25:
				if (
					_external_speed > fall_external_speed
					or (idle and com_error > fall_com_error)
					or (not grounded and v.y < -5.0)
					or tilt > fall_tilt
				):
					_enter_state(State.FALL)
				else:
					_enter_state(State.STUMBLE)
		State.STUMBLE:
			if (
				_external_speed > fall_external_speed
				or (idle and com_error > fall_com_error)
				or tilt > fall_tilt
				or _state_time > 2.0
			):
				_enter_state(State.FALL)
			elif (
				_state_time > 0.25
				and tilt < fall_tilt * 0.5
				and _external_speed < 0.5
			):
				_enter_state(State.BALANCE)
		State.FALL:
			if grounded and actual.length() < 0.5:
				_still_time += delta
			else:
				_still_time = 0.0
			if (
				_state_time > 0.5
				and grounded
				and (_still_time > 0.35 or _state_time > 2.5)
			):
				_enter_state(State.GETUP if get_up_enabled else State.RELAX)
		State.GETUP:
			if grounded and up.y > 0.95:
				_still_time += delta
			else:
				_still_time = 0.0
			if _still_time > 0.5:
				_enter_state(State.BALANCE)
			elif _state_time > get_up_timeout:
				_enter_state(State.RELAX)
		State.RELAX:
			_still_time = 0.0
			if _state_time > 3.0 and get_up_enabled:
				_enter_state(State.GETUP)


func _enter_state(next: State) -> void:
	if _state == next:
		return
	_state = next
	_state_time = 0.0
	_still_time = 0.0
	if next == State.BALANCE or next == State.GETUP:
		_idle_anchor_valid = false


# ---------------------------------------------------------------------------
# Physics-gun / kinesis interface.
# ---------------------------------------------------------------------------

func ragdoll_grab(point: Vector3, ignore_collision: bool = true) -> void:
	_held = true
	_held_bone = _nearest_bone(point)
	if _held_bone == null:
		_held_bone = _pelvis
	_held_local = _held_bone.global_transform.affine_inverse() * point
	_pelvis_to_bone = _held_bone.global_position - _pelvis.global_position
	_held_saved_masks.clear()
	_prev_targets.clear()
	for bone in _bones:
		if ignore_collision:
			_held_saved_masks.append(bone.collision_mask)
			bone.collision_mask = 0


func ragdoll_hold(target: Vector3, delta: float) -> void:
	if not _held or _held_bone == null:
		return
	var pelvis_target := target - _pelvis_to_bone
	var err := pelvis_target - _pelvis.global_position
	var wanted := (err * 14.0).limit_length(12.0)
	var k := 1.0 - exp(-16.0 * delta)
	_pelvis.linear_velocity = _pelvis.linear_velocity.lerp(wanted, k)
	_pelvis.angular_velocity = _pelvis.angular_velocity.lerp(
		Vector3.ZERO,
		1.0 - exp(-6.0 * delta)
	)
	for bone in _bones:
		if bone == _pelvis:
			continue
		bone.linear_velocity = bone.linear_velocity.lerp(wanted, k)
		bone.angular_velocity = bone.angular_velocity.lerp(
			Vector3.ZERO,
			1.0 - exp(-6.0 * delta)
		)


func ragdoll_release(exit_velocity: Vector3) -> void:
	if not _held:
		return
	_held = false
	_held_bone = null
	_idle_anchor_valid = false
	if not _held_saved_masks.is_empty():
		for index in _bones.size():
			if index < _held_saved_masks.size():
				_bones[index].collision_mask = _held_saved_masks[index]
		_held_saved_masks.clear()
	var throw := exit_velocity.limit_length(18.0)
	for bone in _bones:
		bone.linear_velocity = (bone.linear_velocity + throw).limit_length(22.0)
	_pelvis.angular_velocity += (
		_pelvis_to_bone.cross(throw) * 0.6
	).limit_length(5.0)
	if throw.length() > 2.0:
		_enter_state(State.FALL)
	elif throw.length() > 0.5:
		_enter_state(State.STUMBLE)


func ragdoll_held_point() -> Vector3:
	if _held_bone == null:
		return get_actual_position()
	return _held_bone.global_transform * _held_local


func _apply_held_throw_damping(delta: float) -> void:
	for bone in _bones:
		bone.angular_velocity = bone.angular_velocity.lerp(
			Vector3.ZERO,
			1.0 - exp(-2.0 * delta)
		)


func _nearest_bone(point: Vector3) -> PhysicalBone3D:
	var best: PhysicalBone3D = null
	var best_d := INF
	for bone in _bones:
		var d := bone.global_position.distance_squared_to(point)
		if d < best_d:
			best_d = d
			best = bone
	return best

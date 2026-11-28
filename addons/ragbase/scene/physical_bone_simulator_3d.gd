extends PhysicalBoneSimulator3D

@export var target_skeleton: Skeleton3D

@export_group("Linear")
@export var linear_gain: float = 45.0      # 1/s: how fast position error is closed
@export var max_linear_speed: float = 20.0

@export_group("Angular")
@export var angular_gain: float = 45.0     # 1/s: how fast rotation error is closed
@export var max_angular_speed: float = 40.0

@export_group("Blend")
@export_range(0.0, 1.0) var strength: float = 0.65  # 1 = fully animation driven, 0 = limp ragdoll
@export var cancel_gravity: bool = true
## Pin the pelvis to the animated hips. This is the anchor that gives the
## ragdoll balance; the spine, arms and legs remain physical and are driven by
## the servo around it.
@export var pin_pelvis: bool = true
## Which layers the physical bones collide with. Default 0: the active ragdoll
## is visual and the CharacterBody capsule handles world collision. Colliding
## the bones with the world/self makes feet fight the floor and the limbs
## collapse or twitch. Set to 1 (or your world mask) if you want the ragdoll
## itself to collide with geometry.
@export_flags_3d_physics var world_collision_mask: int = 1

var physics_bones: Array[PhysicalBone3D] = []
var prev_targets: Dictionary = {}  # PhysicalBone3D -> Transform3D
var _snapped_to_target: bool = false

func _ready() -> void:
	for c in get_children():
		if c is PhysicalBone3D:
			var bone := c as PhysicalBone3D
			physics_bones.append(bone)
			# A zero-gravity physical bone will sleep as soon as it settles.
			# Sleeping bones ignore the velocity servo and collapse visually.
			bone.can_sleep = false
			if cancel_gravity:
				bone.gravity_scale = 0.0
			# Keep physical bones out of character/player/ray queries. Their
			# mask still matches the world, so they can rest on geometry.
			bone.collision_layer = 0
			bone.collision_mask = world_collision_mask
			bone.linear_damp_mode = 1 # replace world damping
			bone.linear_damp = 0.0
			bone.angular_damp_mode = 1
			bone.angular_damp = 0.0
	physical_bones_start_simulation()

func _get_target_transform(b: PhysicalBone3D) -> Transform3D:
	var bone_id := b.get_bone_id()
	# Use the pose that includes SkeletonModifier3D output (IK); the plain
	# get_bone_global_pose() accessor does not include the IK-modified pose.
	var t := target_skeleton.global_transform * target_skeleton.get_bone_global_pose_no_override(bone_id)
	t = t * b.body_offset          # <-- physics body is offset from the bone
	t.basis = t.basis.orthonormalized()
	return t

func _physics_process(delta: float) -> void:
	if not target_skeleton or delta <= 0.0:
		return

	# Start from the animated pose instead of the saved scene pose. Without
	# this the first seconds depend on whatever pose was left in the .tscn and
	# the ragdoll can settle into a collapsed state.
	if not _snapped_to_target:
		_snapped_to_target = true
		for b in physics_bones:
			if b.get_bone_id() == -1:
				continue
			b.global_transform = _get_target_transform(b)
			b.linear_velocity = Vector3.ZERO
			b.angular_velocity = Vector3.ZERO
		return

	for b in physics_bones:
		if b.get_bone_id() == -1:
			continue

		var target := _get_target_transform(b)
		var current := b.global_transform
		current.basis = current.basis.orthonormalized()

		# The pelvis is the anchor. Teleporting just this one body keeps the
		# character upright and balanced while the rest of the chain is still
		# solved by Jolt and the servo.
		if pin_pelvis and b.bone_name == &"DEF-hips":
			b.global_transform = target
			b.linear_velocity = Vector3.ZERO
			b.angular_velocity = Vector3.ZERO
			continue

		# --- feedforward: how fast is the animated target itself moving? ---
		var ff_lin := Vector3.ZERO
		var ff_ang := Vector3.ZERO
		if prev_targets.has(b):
			var prev: Transform3D = prev_targets[b]
			ff_lin = (target.origin - prev.origin) / delta
			var dq := (target.basis * prev.basis.inverse()).get_rotation_quaternion()
			if dq.w < 0.0:
				dq = -dq
			ff_ang = _quat_to_rotvec(dq) / delta
		prev_targets[b] = target

		# --- linear: feedforward + proportional correction ---
		var pos_error := target.origin - current.origin
		var desired_lin := ff_lin + pos_error * linear_gain
		desired_lin = desired_lin.limit_length(max_linear_speed)

		# --- angular: feedforward + proportional correction (shortest path) ---
		var q_err := (target.basis * current.basis.inverse()).get_rotation_quaternion()
		if q_err.w < 0.0:
			q_err = -q_err
		var desired_ang := ff_ang + _quat_to_rotvec(q_err) * angular_gain
		desired_ang = desired_ang.limit_length(max_angular_speed)

		# --- blend toward desired velocities ---
		b.linear_velocity = b.linear_velocity.lerp(desired_lin, strength)
		b.angular_velocity = b.angular_velocity.lerp(desired_ang, strength)

func _quat_to_rotvec(q: Quaternion) -> Vector3:
	var s := sqrt(max(1.0 - q.w * q.w, 0.0))
	if s < 0.0001:
		return Vector3.ZERO
	var angle := 2.0 * acos(clampf(q.w, -1.0, 1.0))
	return Vector3(q.x, q.y, q.z) / s * angle

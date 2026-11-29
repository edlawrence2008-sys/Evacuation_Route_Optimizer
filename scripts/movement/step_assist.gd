class_name StepAssist extends RefCounted

## One-tick step-up for capsule/box characters on voxel geometry.
##
## The two-sweep method is adapted from GoldGdt by ratmarrow (MIT):
##   addons/GoldGdt/src/GoldGdt_Body.gd, `_move_step()`.
## Lift the hull by `step_height`, sweep it along the intended motion, then
## sweep down. The body may only move up if the down sweep lands on a surface
## that is higher than the start and no taller than `step_height`. A contact
## normal below `min_normal_y` is treated as a step corner; a short support ray
## 0.1 m ahead may still accept it and snap the body flat onto the tread
## (modelled on SimpleFPSController's `_snap_up_stairs_check`, CC0).
##
## The generated stairs and slabs have a half-metre (0.5 m) front face, so a
## `step_height` slightly above that lets them be walked instead of requiring a
## jump. A full one-metre block stays unclimbable.

## Returns the delta to add to the body's global position, or Vector3.ZERO when
## there is no valid step. `shape_origin` is the collision shape's world centre
## (the body origin plus any crouch offset), and `motion` is the horizontal
## movement the controller wants to test - normally one tick of velocity, or a
## longer minimum probe when that move is blocked by a riser.
static func step_delta(
	body: CharacterBody3D,
	shape: Shape3D,
	shape_origin: Vector3,
	motion: Vector3,
	step_height: float,
	min_normal_y: float = 0.7
) -> Vector3:
	var flat_motion := Vector3(motion.x, 0.0, motion.z)

	if body == null or shape == null:
		return Vector3.ZERO
	if flat_motion.length_squared() < 0.000001 or step_height <= 0.0:
		return Vector3.ZERO

	var world := body.get_world_3d()

	if world == null:
		return Vector3.ZERO

	var exclude: Array[RID] = [body.get_rid()]
	var up := Vector3.UP * step_height

	# 1st sweep: is there room for the raised hull to move forward?
	var up_trace := Trace.sweep(
		world,
		shape,
		shape_origin + up,
		flat_motion,
		exclude,
		body.collision_mask
	)

	if up_trace.fraction <= 0.001:
		return Vector3.ZERO

	# 2nd sweep: drop back down and see where the raised hull rests.
	var down_trace := Trace.sweep(
		world,
		shape,
		up_trace.end_pos,
		Vector3.DOWN * (step_height + 0.1),
		exclude,
		body.collision_mask
	)

	if not down_trace.hit:
		return Vector3.ZERO

	var landing_center := down_trace.end_pos
	var landing_normal := down_trace.normal

	# A capsule can catch the step's top corner on its rounded bottom, which
	# reports a diagonal normal. Accept that contact only when a short ray just
	# ahead finds a walkable tread, then snap flat onto the tread instead of
	# leaving the body balanced on the corner. Modelled on SimpleFPSController's
	# `_snap_up_stairs_check` support ray (CC0).
	if landing_normal.y < min_normal_y:
		var support := _support_ahead(
			world,
			down_trace.contact_point,
			flat_motion.normalized(),
			step_height,
			min_normal_y,
			exclude,
			body.collision_mask
		)

		if not support.hit:
			return Vector3.ZERO

		var half_height := _shape_half_height(shape)
		var step_rise := support.end_pos.y - (shape_origin.y - half_height)

		if step_rise <= 0.02 or step_rise > step_height + 0.001:
			return Vector3.ZERO

		landing_center = Vector3(
			support.end_pos.x,
			support.end_pos.y + half_height,
			support.end_pos.z
		)

	var rise := landing_center.y - shape_origin.y

	# 0.02 m ignores floating-point noise on flat ground; the upper bound keeps
	# the helper from climbing a full block when a sweep overshoots.
	if rise <= 0.02 or rise > step_height + 0.001:
		return Vector3.ZERO

	return landing_center - shape_origin


## Downward ray just ahead of a corner contact, looking for the flat tread.
static func _support_ahead(
	world: World3D,
	contact_point: Vector3,
	forward: Vector3,
	step_height: float,
	min_normal_y: float,
	exclude: Array[RID],
	mask: int
) -> Trace:
	var start := contact_point + Vector3.UP * (step_height + 0.06) + forward * 0.01
	var support := Trace.ray(
		world,
		start,
		start + Vector3.DOWN * (step_height + 0.2),
		exclude,
		mask
	)

	if not support.hit or support.normal.y < min_normal_y:
		return Trace.new()

	return support


static func _shape_half_height(shape: Shape3D) -> float:
	if shape is CapsuleShape3D:
		return (shape as CapsuleShape3D).height * 0.5
	if shape is BoxShape3D:
		return (shape as BoxShape3D).size.y * 0.5
	return 0.0

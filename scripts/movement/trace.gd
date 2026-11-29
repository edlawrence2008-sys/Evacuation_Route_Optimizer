class_name Trace extends RefCounted

## Typed result of a ray or shape sweep, modelled on GoldGdt's `Trace` class.
##
## The controller and `StepAssist` share this so a hit is one object with
## `hit`, `end_pos`, `fraction` and `normal` instead of a raw dictionary (rays)
## or a bare float array (shape sweeps). `surface_flags` is reserved for
## material-aware footsteps once the voxel palette is mapped to surfaces; it is
## currently always zero because Godot physics does not expose it directly.

var hit: bool = false
var end_pos: Vector3 = Vector3.ZERO
var fraction: float = 1.0
var normal: Vector3 = Vector3.UP
var collider: Object = null
## World-space contact point for sweeps (ray hits use `end_pos`).
var contact_point: Vector3 = Vector3.ZERO
var surface_flags: int = 0


## Casts a ray and returns a Trace (never null). `exclude` is an array of RIDs.
static func ray(
	world: World3D,
	from: Vector3,
	to: Vector3,
	exclude: Array[RID] = [],
	mask: int = 0xFFFFFFFF
) -> Trace:
	var result := Trace.new()
	result.end_pos = to

	if world == null:
		return result

	var query := PhysicsRayQueryParameters3D.create(from, to, mask, exclude)
	var hit_data := world.direct_space_state.intersect_ray(query)

	if hit_data.is_empty():
		return result

	result.hit = true
	result.end_pos = hit_data.get("position", to)
	result.normal = hit_data.get("normal", Vector3.UP)
	result.collider = hit_data.get("collider")
	result.contact_point = result.end_pos

	var motion_length := (to - from).length()

	if motion_length > 0.000001:
		result.fraction = clampf(
			(result.end_pos - from).length() / motion_length,
			0.0,
			1.0
		)

	return result


## Sweeps `shape` along `motion` from `origin`. When the sweep hits, `end_pos`
## is where the shape first rests and `normal` is the contact normal at that
## pose. A sweep that starts overlapping returns fraction 0 and is a hit.
static func sweep(
	world: World3D,
	shape: Shape3D,
	origin: Vector3,
	motion: Vector3,
	exclude: Array[RID] = [],
	mask: int = 0xFFFFFFFF
) -> Trace:
	var result := Trace.new()
	result.end_pos = origin + motion

	if world == null or shape == null:
		return result

	var params := PhysicsShapeQueryParameters3D.new()
	params.shape = shape
	params.transform = Transform3D(Basis(), origin)
	params.motion = motion
	params.collision_mask = mask
	params.collide_with_bodies = true
	params.collide_with_areas = false
	params.exclude = exclude

	var cast := world.direct_space_state.cast_motion(params)
	var safe := float(cast[0]) if cast.size() > 0 else 1.0
	var unsafe := float(cast[1]) if cast.size() > 1 else safe

	result.fraction = safe
	result.end_pos = origin + motion * safe

	if safe >= 1.0:
		return result

	result.hit = true

	# `cast_motion` stops the safe pose a collision margin before contact.
	# Query the resting normal at the unsafe pose (a hair into the surface) so
	# `get_rest_info` has an actual contact to report, but return the safe pose.
	var rest_params := PhysicsShapeQueryParameters3D.new()
	rest_params.shape = shape
	rest_params.transform = Transform3D(Basis(), origin + motion * maxf(safe, unsafe))
	rest_params.collision_mask = mask
	rest_params.collide_with_bodies = true
	rest_params.collide_with_areas = false
	rest_params.exclude = exclude

	var rest := world.direct_space_state.get_rest_info(rest_params)

	if rest.is_empty():
		# Refuse to guess: callers that need a floor (step-up) check normal.y,
		# so a zero normal safely rejects the move.
		result.normal = Vector3.ZERO
		return result

	result.normal = rest.get("normal", Vector3.UP)
	result.collider = rest.get("collider")
	result.contact_point = rest.get("point", result.end_pos)
	return result


## True when `shape` at `origin` overlaps anything on `mask`.
static func overlap(
	world: World3D,
	shape: Shape3D,
	origin: Vector3,
	mask: int = 0xFFFFFFFF,
	exclude: Array[RID] = []
) -> bool:
	if world == null or shape == null:
		return false

	var params := PhysicsShapeQueryParameters3D.new()
	params.shape = shape
	params.transform = Transform3D(Basis(), origin)
	params.collision_mask = mask
	params.collide_with_bodies = true
	params.collide_with_areas = false
	params.exclude = exclude

	return not world.direct_space_state.intersect_shape(params, 1).is_empty()

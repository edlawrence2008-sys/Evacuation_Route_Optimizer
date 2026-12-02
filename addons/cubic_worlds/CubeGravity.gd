class_name CubeGravity
extends RefCounted

## Smooth 6-direction gravity field for Cubic Worlds (Cubism-style).
##
## Over the interior of any of the 6 cube faces, `up` is the exact cardinal face
## normal. Within `turn_radius` of an edge or corner, `up` smoothly arcs 90 deg
## around the rounded edge so walking or jumping over an edge flows seamlessly
## onto the adjacent face. Above `space_altitude`, gravity fades to zero-G space.

static func sample(pos: Vector3, config: Dictionary) -> Dictionary:
	var center: Vector3 = config.get("center", Vector3.ZERO)
	var half_size: float = maxf(8.0, float(config.get("half_size", 48.0)))
	var edge_rounding: float = maxf(0.0, float(config.get("edge_rounding", 2.0)))
	var turn_radius: float = maxf(6.0, edge_rounding + 4.0)
	var space_altitude: float = maxf(16.0, float(config.get("space_altitude", 48.0)))
	var gravity_scale: float = maxf(0.0, float(config.get("gravity_scale", 1.0)))

	var rel: Vector3 = pos - center
	var inner: float = maxf(1.0, half_size - turn_radius)
	var clamped := Vector3(
		clampf(rel.x, -inner, inner),
		clampf(rel.y, -inner, inner),
		clampf(rel.z, -inner, inner)
	)
	var out: Vector3 = rel - clamped

	var smooth_up: Vector3
	if out.length_squared() > 0.0001:
		smooth_up = out.normalized()
	else:
		smooth_up = dominant_face_normal(rel)

	var face_up: Vector3 = dominant_face_normal(rel)
	var chebyshev: float = maxf(maxf(absf(rel.x), absf(rel.y)), absf(rel.z))
	var altitude: float = chebyshev - half_size

	var falloff_start: float = space_altitude * 0.55
	var strength: float = 1.0
	if altitude >= space_altitude:
		strength = 0.0
	elif altitude > falloff_start:
		var t: float = (altitude - falloff_start) / maxf(1.0, space_altitude - falloff_start)
		strength = clampf(1.0 - t * t * (3.0 - 2.0 * t), 0.0, 1.0)

	return {
		"up": smooth_up,
		"face_up": face_up,
		"strength": strength * gravity_scale,
		"raw_strength": strength,
		"altitude": altitude,
		"in_space": strength <= 0.05,
	}


static func dominant_face_normal(rel: Vector3) -> Vector3:
	var ax: float = absf(rel.x)
	var ay: float = absf(rel.y)
	var az: float = absf(rel.z)
	if ay >= ax and ay >= az:
		return Vector3.UP if rel.y >= 0.0 else Vector3.DOWN
	if ax >= ay and ax >= az:
		return Vector3.RIGHT if rel.x >= 0.0 else Vector3.LEFT
	return Vector3.BACK if rel.z >= 0.0 else Vector3.FORWARD


## Minimal-twist basis alignment: rotates `basis` so `basis.y` aligns with
## `target_up` without spinning the player's forward look direction.
static func align_basis_up(basis: Basis, target_up: Vector3, weight: float) -> Basis:
	var cur_up: Vector3 = basis.y.normalized()
	var tgt: Vector3 = target_up.normalized()
	var dot_val: float = clampf(cur_up.dot(tgt), -1.0, 1.0)
	if dot_val > 0.99999:
		return basis.orthonormalized()

	var rot_quat: Quaternion
	if dot_val < -0.9999:
		var axis: Vector3 = basis.x.normalized()
		if axis.length_squared() < 0.01:
			axis = Vector3.RIGHT
		rot_quat = Quaternion(axis, PI)
	else:
		rot_quat = Quaternion(cur_up, tgt)

	var step_quat: Quaternion = Quaternion.IDENTITY.slerp(rot_quat, clampf(weight, 0.0, 1.0))
	return (Basis(step_quat) * basis).orthonormalized()

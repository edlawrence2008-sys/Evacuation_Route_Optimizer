class_name VFireBall
extends RefCounted

## Dripping / falling flaming projectile (mirroring lua/entities/vfire_ball/shared.lua).
##
## Dropped from ceiling or overhanging VFireNodes, falls under gravity with light air
## drag while emitting trailing flames, and on voxel impact either sticks (2/3 chance,
## spawning/feeding a VFireNode) or bounces once with damped velocity.

const GRAVITY: float = 14.5
const AIR_DRAG: float = 0.85
const DEFAULT_STICK_PROBABILITY: float = 0.67
const MAX_LIFETIME: float = 3.5

var local_pos: Vector3 = Vector3.ZERO
var vel: Vector3 = Vector3.ZERO
var life: float = 2.0
var feed_carry: float = 3.0
var stick_probability: float = DEFAULT_STICK_PROBABILITY
var age: float = 0.0
var alive: bool = true
var stuck: bool = false
var _emit_accum: float = 0.0


## Advances the fireball by `dt`. Returns a Dictionary on stick impact:
## { "hit": true, "pos": Vector3, "normal": Vector3, "cell": Vector3i }
## or {} if still airborne / expired.
func step(dt: float, host: VoxelCellHost, rng: RandomNumberGenerator) -> Dictionary:
	if not alive:
		return {}
	age += dt
	life -= dt * 1.2
	if age >= MAX_LIFETIME or life <= 0.0:
		alive = false
		return {}

	vel.y -= GRAVITY * dt
	vel *= maxf(0.0, 1.0 - AIR_DRAG * dt)
	var next_pos := local_pos + vel * dt

	if host != null and host.is_valid():
		var next_cell := host.world_to_cell(next_pos) if not host.is_sublevel() else VFireNode._local_to_cell(next_pos, host)
		if host.has_cell(next_cell):
			var prev_cell := host.world_to_cell(local_pos) if not host.is_sublevel() else VFireNode._local_to_cell(local_pos, host)
			var hit_normal := _estimate_hit_normal(prev_cell, next_cell, vel)
			var hit_pos := local_pos
			if rng.randf() <= stick_probability:
				stuck = true
				alive = false
				return {
					"hit": true,
					"pos": hit_pos,
					"normal": hit_normal,
					"cell": next_cell,
				}
			# Bounce with damped velocity
			vel = vel.bounce(hit_normal) * 0.35
			local_pos = hit_pos + hit_normal * 0.06
			return {}

	local_pos = next_pos
	return {}


static func _estimate_hit_normal(prev_cell: Vector3i, next_cell: Vector3i, velocity: Vector3) -> Vector3:
	var diff := prev_cell - next_cell
	if diff != Vector3i.ZERO:
		if abs(diff.y) >= abs(diff.x) and abs(diff.y) >= abs(diff.z):
			return Vector3(0.0, signf(float(diff.y)), 0.0)
		if abs(diff.x) >= abs(diff.z):
			return Vector3(signf(float(diff.x)), 0.0, 0.0)
		return Vector3(0.0, 0.0, signf(float(diff.z)))
	if velocity.length_squared() > 0.0001:
		return -velocity.normalized()
	return Vector3.UP

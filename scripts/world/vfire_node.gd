class_name VFireNode
extends RefCounted

## Surface-attached dynamic fire entity modeled after vFire (lua/entities/vfire/shared.lua).
##
## Tracks continuous `life`, `feed`, and 7 exponential growth states (1=Tiny .. 7=Inferno),
## validates surface backing via `improve_placement`, eats/absorbs nearby smaller fires,
## spreads upward via convection and outward with angular momentum, and drips VFireBalls
## from overhangs/ceilings.

const MAX_STATE: int = 7
const LIFE_BASE: float = 2.295
const MAX_LIFE: float = 335.0 # approx 2.295^7

## Exponential life thresholds for states 1..7 (matching vFire's lifeBase^state).
const STATE_LIFE_THRESHOLDS: Array[float] = [
	2.295,
	5.267,
	12.088,
	27.742,
	63.667,
	146.116,
	335.0,
]

## World-scale base radius (metres) per state (1..7), tuned for 1m voxels.
const BASE_RADII: Array[float] = [
	0.22,
	0.40,
	0.65,
	1.00,
	1.45,
	2.10,
	2.90,
]

## Flame tongue target height (metres) per state (1..7).
const FLAME_HEIGHTS: Array[float] = [
	0.45,
	0.80,
	1.25,
	1.85,
	2.55,
	3.40,
	4.40,
]

## Continuous particle emission rates (particles/sec) per state (1..7).
const BASE_EMIT_RATES: Array[float] = [8.0, 12.0, 18.0, 24.0, 30.0, 34.0, 38.0]
const FLAME_EMIT_RATES: Array[float] = [5.0, 8.0, 12.0, 16.0, 20.0, 24.0, 28.0]
const EMBER_EMIT_RATES: Array[float] = [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0]

var id: int = 0
var local_pos: Vector3 = Vector3.ZERO
var normal: Vector3 = Vector3.UP
var anchor_cell: Vector3i = Vector3i.ZERO

var life: float = 1.0
var feed: float = 0.0
var state: int = 1
var state_up: int = 1
var state_down: int = MAX_STATE

var spread_angle: float = -1.0
var prioritized_until: float = 0.0
var cluster: VFireCluster = null
var alive: bool = true
var cant_drop: bool = false
var scorch_placed: bool = false
var age: float = 0.0
var seed_val: float = 0.0

## Fractional emission accumulators for the stateful particle pool.
var emit_accum_base: float = 0.0
var emit_accum_flame: float = 0.0
var emit_accum_ember: float = 0.0


static func life_to_state(life_val: float) -> int:
	for i in MAX_STATE:
		if life_val <= STATE_LIFE_THRESHOLDS[i]:
			return i + 1
	return MAX_STATE


static func state_to_life(s: int) -> float:
	return STATE_LIFE_THRESHOLDS[clampi(s - 1, 0, MAX_STATE - 1)]


static func base_radius_for_state(s: int) -> float:
	return BASE_RADII[clampi(s - 1, 0, MAX_STATE - 1)]


static func flame_height_for_state(s: int) -> float:
	return FLAME_HEIGHTS[clampi(s - 1, 0, MAX_STATE - 1)]


func base_radius() -> float:
	return base_radius_for_state(state)


func flame_height() -> float:
	return flame_height_for_state(state)


func is_prioritized(now: float) -> bool:
	return now < prioritized_until


func prioritize(now: float, duration: float = 4.0) -> void:
	prioritized_until = maxf(prioritized_until, now + duration)


func change_life(new_life: float) -> void:
	life = minf(new_life, state_to_life(state_down))


func give_life(other: VFireNode, amount: float) -> void:
	var take := minf(amount, life)
	other.change_life(other.life + take)
	change_life(life - take)


func give_feed(other: VFireNode, amount: float) -> void:
	var take := minf(amount, feed)
	other.feed += take
	feed -= take


## Larger fire eats a smaller neighbor, inheriting its life & feed.
## The eaten fire stops emitting while its existing particles rise and fade cleanly.
func eat(other: VFireNode) -> void:
	if not other.alive or other == self:
		return
	other.give_life(self, other.life)
	other.give_feed(self, other.feed)
	other.alive = false


## Builds an orthonormal tangent basis (right, bitangent) perpendicular to `normal`.
func surface_tangents() -> Array[Vector3]:
	var n := normal.normalized()
	if n.length_squared() < 0.01:
		n = Vector3.UP
	var ref := Vector3.FORWARD if absf(n.y) > 0.85 else Vector3.UP
	var right := ref.cross(n).normalized()
	var up := n.cross(right).normalized()
	return [right, up]


## Validates whether solid voxel surface exists around `local_pos` to support
## `target_state` (mirroring vFire's ENT:ImprovePlacement).
## Returns { "ok": bool, "pos": Vector3 }.
func improve_placement(target_state: int, host: VoxelCellHost) -> Dictionary:
	if host == null or not host.is_valid():
		return {"ok": false, "pos": local_pos}

	var tangents := surface_tangents()
	var right: Vector3 = tangents[0]
	var up: Vector3 = tangents[1]
	var n := normal.normalized()
	var probe_off := base_radius_for_state(target_state) * 0.65

	var dirs: Array[Vector3] = [up, -up, right, -right]
	var hits: Array[bool] = [false, false, false, false]
	var hit_pts: Array[Vector3] = [Vector3.ZERO, Vector3.ZERO, Vector3.ZERO, Vector3.ZERO]

	for i in 4:
		var sample_pos := local_pos + dirs[i] * probe_off
		var cell := host.world_to_cell(sample_pos - n * 0.35) if not host.is_sublevel() else _local_to_cell(sample_pos - n * 0.35, host)
		var front_cell := host.world_to_cell(sample_pos + n * 0.25) if not host.is_sublevel() else _local_to_cell(sample_pos + n * 0.25, host)
		if host.has_cell(cell) and not host.has_cell(front_cell):
			hits[i] = true
			hit_pts[i] = sample_pos

	# Need at least one valid probe on each axis (matching vFire's opposite-side check)
	if (not hits[0] and not hits[1]) or (not hits[2] and not hits[3]):
		return {"ok": false, "pos": local_pos}

	var sum_vec := Vector3.ZERO
	var count := 0
	for i in 4:
		if hits[i]:
			sum_vec += hit_pts[i]
			count += 1

	if count == 0:
		return {"ok": false, "pos": local_pos}

	var new_pos := sum_vec / float(count)
	# Project back onto original surface plane so we never drift off the face
	var plane_delta := (new_pos - local_pos).dot(n)
	new_pos -= n * plane_delta

	# Re-verify all 4 sides around the adjusted center
	for i in 4:
		var sample_pos := new_pos + dirs[i] * probe_off
		var cell := host.world_to_cell(sample_pos - n * 0.35) if not host.is_sublevel() else _local_to_cell(sample_pos - n * 0.35, host)
		var front_cell := host.world_to_cell(sample_pos + n * 0.25) if not host.is_sublevel() else _local_to_cell(sample_pos + n * 0.25, host)
		if not host.has_cell(cell) or host.has_cell(front_cell):
			return {"ok": false, "pos": local_pos}

	return {"ok": true, "pos": new_pos}


static func _local_to_cell(lpos: Vector3, host: VoxelCellHost) -> Vector3i:
	var cs := host.cell_size()
	return Vector3i(
		floori(lpos.x / maxf(cs.x, 0.01)),
		floori(lpos.y / maxf(cs.y, 0.01)),
		floori(lpos.z / maxf(cs.z, 0.01))
	)

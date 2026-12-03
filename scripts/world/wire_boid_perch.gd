class_name WireBoidPerch
extends Node3D

## Allows FalseBoidFlock birds to perch along a HangingWire's sagging Verlet curve.
## Implements the FalseBoidPerch interface (`capacity`, `available_slots`,
## `claim_slot`, `release_slot`, `slot_position`) and registers in
## `&"false_boid_perches"`.

var capacity: int = 4
var _occupied: Array[bool] = []


func _ready() -> void:
	add_to_group(&"false_boid_perches")
	_resize_slots()


func set_capacity(count: int) -> void:
	capacity = clampi(count, 1, 10)
	_resize_slots()


func _resize_slots() -> void:
	var wanted: int = maxi(capacity, 1)
	if _occupied.size() != wanted:
		_occupied.resize(wanted)
		_occupied.fill(false)


func available_slots() -> int:
	var free_count: int = 0
	for occ: bool in _occupied:
		if not occ:
			free_count += 1
	return free_count


func claim_slot() -> int:
	_resize_slots()
	for idx: int in range(_occupied.size()):
		if not _occupied[idx]:
			_occupied[idx] = true
			return idx
	return -1


func release_slot(index: int) -> void:
	if index < 0 or index >= _occupied.size():
		return
	_occupied[index] = false


func slot_position(index: int) -> Vector3:
	var parent := get_parent()
	if parent == null or not parent.has_method("get_points"):
		return global_position
	var pts: PackedVector3Array = parent.call("get_points")
	if pts.size() < 2:
		return global_position

	var t: float = clampf(((float(index) + 0.5) / float(maxi(capacity, 1))) * 0.72 + 0.14, 0.05, 0.95)
	var f_idx: float = t * float(pts.size() - 1)
	var i0: int = clampi(int(floor(f_idx)), 0, pts.size() - 2)
	var frac: float = f_idx - float(i0)
	return pts[i0].lerp(pts[i0 + 1], frac) + Vector3(0.0, 0.04, 0.0)

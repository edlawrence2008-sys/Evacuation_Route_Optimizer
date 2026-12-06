class_name WaterFlattenerComponent
extends UseComponent

## Holdable water flattener.
## On first press, remembers the Y height of the first water block (or surface)
## it touches. While held and swept across the terrain, it smooths any water
## it comes across to that locked height — creating water in dips and trimming
## water above. Releasing resets the locked height for the next stroke.

@export var description: String = (
	"Hold primary fire to lock the first water height touched, then sweep to "
	+ "flatten, create, or trim water to that exact level. Secondary fire resets."
)
@export_range(0.5, 24.0, 0.25) var radius: float = 5.0
@export_range(2.0, 64.0, 1.0) var reach: float = 28.0
## If no use()/hold() call arrives within this window (ms), assume the button was released.
@export var release_reset_ms: int = 450

var _locked_y: float = NAN
var _last_use_ms: int = 0


func use(actor: Node, origin: Vector3, direction: Vector3) -> void:
	if not can_use(actor):
		return
	begin_cooldown()
	_apply_flatten(actor, origin, direction)


func hold(actor: Node, origin: Vector3, direction: Vector3, _delta: float = 0.0) -> void:
	if not can_use(actor):
		return
	begin_cooldown()
	_apply_flatten(actor, origin, direction)


func release(_actor: Node) -> void:
	_locked_y = NAN


func alt_use(actor: Node, _origin: Vector3, _direction: Vector3) -> void:
	if not can_use(actor):
		return
	begin_cooldown()
	_locked_y = NAN


func _apply_flatten(actor: Node, origin: Vector3, direction: Vector3) -> void:
	var now_ms := Time.get_ticks_msec()
	if is_nan(_locked_y) or (now_ms - _last_use_ms) > release_reset_ms:
		_locked_y = NAN
	_last_use_ms = now_ms

	var water := get_tree().get_first_node_in_group("water_world")
	if water == null:
		return

	var point := _aim_point(actor, origin, direction, water)
	if is_nan(_locked_y):
		var surf_y := -INF
		if water.has_method("get_water_surface"):
			surf_y = float(water.call("get_water_surface", point))
		_locked_y = surf_y if surf_y > -1e10 else point.y

	if water.has_method("flatten_water_at"):
		water.call("flatten_water_at", Vector3(point.x, _locked_y, point.z), radius)


func _aim_point(actor: Node, origin: Vector3, direction: Vector3, water: Node) -> Vector3:
	var dir := direction.normalized()
	var max_dist := reach
	var solid_pos := origin + dir * reach
	if actor is Node3D:
		var world := (actor as Node3D).get_world_3d()
		if world != null:
			var query := PhysicsRayQueryParameters3D.create(origin, solid_pos)
			query.collide_with_bodies = true
			query.collide_with_areas = false
			if actor is CollisionObject3D:
				query.exclude = [(actor as CollisionObject3D).get_rid()]
			var hit: Dictionary = world.direct_space_state.intersect_ray(query)
			if not hit.is_empty():
				var pos: Vector3 = hit.position
				var nrm: Vector3 = hit.get("normal", Vector3.UP)
				solid_pos = pos + nrm * 0.05
				max_dist = origin.distance_to(pos)

	# Ray-march for water surface before solid hit (since WaterWorld has no physics colliders)
	if water != null and water.has_method("sample_water"):
		var t := 0.5
		while t < max_dist:
			var p := origin + dir * t
			var sample: Variant = water.call("sample_water", p)
			if sample is Dictionary and not (sample as Dictionary).is_empty():
				var sy := float((sample as Dictionary).get("surface_y", p.y))
				return Vector3(p.x, sy, p.z)
			t += 0.5
	return solid_pos

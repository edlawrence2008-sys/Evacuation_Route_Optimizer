class_name WaterFloodFillComponent
extends UseComponent

## Held basin flood-fill tool.
## Primary fire flood-fills an enclosed lake/basin to the clicked Y level in
## one click. Secondary fire removes water in a radius.

@export var description: String = (
	"Flood-fills an enclosed basin to the clicked height in one click. "
	+ "Secondary fire removes water."
)
@export_range(4.0, 64.0, 2.0) var basin_max_radius: float = 32.0
@export_range(128, 16384, 128) var basin_max_cells: int = 4096
@export_range(0.5, 24.0, 0.25) var remove_radius: float = 4.0
@export_range(0.05, 4.0, 0.05) var remove_height: float = 0.45
@export_range(2.0, 64.0, 1.0) var reach: float = 28.0
@export var splash_on_use: bool = true


func use(actor: Node, origin: Vector3, direction: Vector3) -> void:
	if not can_use(actor):
		return
	begin_cooldown()
	var point := _aim_point(actor, origin, direction)
	var water := get_tree().get_first_node_in_group("water_world")
	if water == null:
		return
	if water.has_method("flood_fill_lake_at"):
		water.call("flood_fill_lake_at", point, basin_max_radius, basin_max_cells)
	if splash_on_use and water.has_method("add_impulse"):
		water.call("add_impulse", point, 1.0, 0.30)


func alt_use(actor: Node, origin: Vector3, direction: Vector3) -> void:
	if not can_use(actor):
		return
	begin_cooldown()
	var point := _aim_point(actor, origin, direction)
	var water := get_tree().get_first_node_in_group("water_world")
	if water == null:
		return
	water.call("remove_water_height", point, remove_radius, remove_height)


func _aim_point(actor: Node, origin: Vector3, direction: Vector3) -> Vector3:
	var end := origin + direction.normalized() * reach
	if actor is Node3D:
		var world := (actor as Node3D).get_world_3d()
		if world != null:
			var query := PhysicsRayQueryParameters3D.create(origin, end)
			query.collide_with_bodies = true
			query.collide_with_areas = false
			if actor is CollisionObject3D:
				query.exclude = [(actor as CollisionObject3D).get_rid()]
			var hit: Dictionary = world.direct_space_state.intersect_ray(query)
			if not hit.is_empty():
				var pos: Vector3 = hit.position
				var nrm: Vector3 = hit.get("normal", Vector3.UP)
				return pos + nrm * 0.05
	return end

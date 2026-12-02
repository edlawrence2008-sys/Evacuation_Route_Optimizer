class_name HangingWireComponent
extends UseComponent

## Held hanging-wire spool. Connects two 3D points (walls, ceilings, painted
## wire texels, or devices) with a physics-simulated rope rendered as a
## 1-texel pixel spline on a plane.
## Left-click sets endpoint A then endpoint B; right-click cancels or removes
## the nearest hanging wire; Q cycles slack (tight / medium / loose).

const SLACK_PRESETS: PackedFloat32Array = [1.03, 1.12, 1.28]

@export var description: String = (
	"Strings a hanging pixel-spline cable between two points. Left-click A then B "
	+ "to connect, right-click to cancel or cut a cable, Q to cycle slack."
)
@export_range(2.0, 64.0, 1.0) var reach: float = 28.0

var _has_anchor_a: bool = false
var _anchor_a: Vector3 = Vector3.ZERO
var _meta_a: Dictionary = {}
var _slack_index: int = 1


func use(actor: Node, origin: Vector3, direction: Vector3) -> void:
	if not can_use(actor):
		return
	var wn := _wire_network(actor)
	if wn == null:
		return

	var hit: Dictionary = _aim_anchor(actor, wn, origin, direction)
	if hit.is_empty():
		return

	begin_cooldown()
	var pos: Vector3 = hit["pos"]
	var meta: Dictionary = hit["meta"]

	if not _has_anchor_a:
		_has_anchor_a = true
		_anchor_a = pos
		_meta_a = meta
		return

	if _anchor_a.distance_to(pos) >= 0.15:
		wn.call("add_hanging_wire", _anchor_a, pos, _current_slack(), _meta_a, meta)

	_has_anchor_a = false
	_meta_a = {}
	wn.call("hide_preview")


func alt_use(actor: Node, origin: Vector3, direction: Vector3) -> void:
	var wn := _wire_network(actor)
	if wn == null:
		return
	if _has_anchor_a:
		_has_anchor_a = false
		_meta_a = {}
		wn.call("hide_preview")
		return
	if not can_use(actor):
		return
	begin_cooldown()
	wn.call("remove_nearest_hanging_wire", origin, direction, 0.75)


func tool_preview(actor: Node, origin: Vector3, direction: Vector3) -> void:
	var wn := _wire_network(actor)
	if wn == null:
		return
	var hit: Dictionary = _aim_anchor(actor, wn, origin, direction)
	if _has_anchor_a:
		var end_pos: Vector3 = hit["pos"] if not hit.is_empty() else (origin + direction.normalized() * 6.0)
		wn.call("show_hanging_preview", _anchor_a, end_pos, _current_slack())
	elif not hit.is_empty() and bool((hit["meta"] as Dictionary).get("valid", false)):
		var m: Dictionary = hit["meta"]
		wn.call("show_texel_preview", m["cell"], int(m["face"]), int(m["u"]), int(m["v"]), 0)
	else:
		wn.call("hide_preview")


func tool_preview_hidden() -> void:
	_has_anchor_a = false
	_meta_a = {}
	var wn := _wire_network(null)
	if wn != null:
		wn.call("hide_preview")


func rotate_held(_actor: Node, _step_degrees: float) -> bool:
	_slack_index = (_slack_index + 1) % SLACK_PRESETS.size()
	return true


func _current_slack() -> float:
	return SLACK_PRESETS[_slack_index]


func _aim_anchor(actor: Node, wn: Node, origin: Vector3, direction: Vector3) -> Dictionary:
	# First try snapping to a voxel texel on NavGridMap.
	var surf: Dictionary = wn.call("raycast_surface", actor, origin, direction, reach)
	if bool(surf.get("valid", false)):
		return {
			"pos": surf["world_pos"],
			"meta": surf,
		}

	# Fallback: allow anchoring onto placeable devices/poles (Area3D or PhysicsBody3D).
	if actor is Node3D:
		var world: World3D = (actor as Node3D).get_world_3d()
		if world != null:
			var end: Vector3 = origin + direction.normalized() * reach
			var query := PhysicsRayQueryParameters3D.create(origin, end)
			query.collide_with_bodies = true
			query.collide_with_areas = true
			if actor is CollisionObject3D:
				query.exclude = [(actor as CollisionObject3D).get_rid()]
			var hit: Dictionary = world.direct_space_state.intersect_ray(query)
			if not hit.is_empty():
				return {
					"pos": hit["position"],
					"meta": {"valid": false},
				}

	return {}


func _wire_network(actor: Node) -> Node:
	var tree: SceneTree = actor.get_tree() if (actor != null and actor.is_inside_tree()) else (Engine.get_main_loop() as SceneTree)
	if tree == null or tree.root == null:
		return null
	return tree.root.get_node_or_null("WireNetwork")
